# Versions live in powershell_module_pins.psd1 (shared with the updater and profile.ps1).
function Get-ModulePin {
  param([bool]$Unix)

  $data = Import-PowerShellDataFile -LiteralPath (Join-Path $PSScriptRoot 'powershell_module_pins.psd1')
  $pins = [ordered]@{}
  foreach ($name in ($data.Common.Keys | Sort-Object)) { $pins[$name] = $data.Common[$name] }
  if ($Unix) {
    foreach ($name in ($data.Unix.Keys | Sort-Object)) { $pins[$name] = $data.Unix[$name] }
  }
  return $pins
}

function Install-PinnedModule {
  $pins = Get-ModulePin -Unix ([bool]($IsLinux -or $IsMacOS))
  # One failed module must not strand the rest: collect the names and throw once at the end.
  $failed = [System.Collections.Generic.List[string]]::new()

  foreach ($name in $pins.Keys) {
    $version = $pins[$name]
    $installed = Get-Module -ListAvailable -Name $name |
      Where-Object { $_.Version -eq [version]$version }
    if ($installed) {
      Write-Output "Module '$name' $version is already installed"
      continue
    }
    Write-Output "Installing '$name' $version"
    # -Force only skips the untrusted-repository prompt for this one pinned install.
    # This script never changes PSGallery trust. A host that ran the version before
    # 2026-11-26 still has PSGallery Trusted until someone runs, by hand:
    #   Set-PSRepository -Name PSGallery -InstallationPolicy Untrusted
    # -AcceptLicense accepts, on the operator's behalf, the licences of: Az and Az.Blueprint
    # (aka.ms/azps-license), Microsoft.Graph (Microsoft Developer Services Agreement,
    # aka.ms/devservicesagreement) and Microsoft.PowerShell.UnixTabCompletion (MIT).
    # Without it an unattended install of those fails. Windows PowerShell 5.1's inbox
    # PowerShellGet 1.0.0.1 has no -AcceptLicense, so it is passed only where supported.
    $installArgs = @{
      Name            = $name
      RequiredVersion = $version
      Repository      = 'PSGallery'
      Scope           = 'CurrentUser'
      Force           = $true
    }
    if ((Get-Command Install-Module).Parameters.ContainsKey('AcceptLicense')) {
      $installArgs['AcceptLicense'] = $true
    }
    try {
      Install-Module @installArgs -ErrorAction Stop
    } catch {
      Write-Warning "Failed to install '$name' ${version}: $($_.Exception.Message)"
      $failed.Add($name)
    }
  }

  if ($failed.Count -gt 0) {
    throw "failed to install module(s): $($failed -join ', ')"
  }
}

# The folder Install-Module -Scope CurrentUser writes to. DOTFILES_PS_MODULES replaces it in tests.
function Get-UserModuleRoot {
  if ($env:DOTFILES_PS_MODULES) {
    Write-Warning "DOTFILES_PS_MODULES is set: old module versions are removed from $env:DOTFILES_PS_MODULES"
    return $env:DOTFILES_PS_MODULES
  }
  if ($IsLinux -or $IsMacOS) {
    return [System.Management.Automation.Platform]::SelectProductNameForDirectory('USER_MODULES')
  }
  Join-Path (Split-Path -Parent $PROFILE.CurrentUserAllHosts) 'Modules'
}

# Module name -> what is installed under it in <Root>, newest version first: one entry for each
# version folder and one, with no Version, for the module folder itself. Only a real folder with
# both the module's own file and PSGetModuleInfo.xml, which Install-Module writes, is Removable; a
# link, a hand-made copy, a half-finished install or a data folder that merely looks like a
# version is not. Throws when a folder cannot be listed.
function Get-InstalledModuleVersion {
  param([string]$Root)

  $listArgs = @{ Directory = $true; Force = $true; ErrorAction = 'Stop' }
  $entries = foreach ($module in (Get-ChildItem -LiteralPath $Root @listArgs)) {
    [PSCustomObject]@{ Module = $module.Name; Version = $null; Path = $module.FullName; Label = $module.Name; Removable = $false }
    foreach ($dir in (Get-ChildItem -LiteralPath $module.FullName @listArgs)) {
      $parsed = $null
      if (-not [version]::TryParse($dir.Name, [ref]$parsed)) { continue }
      $files = @((Get-ChildItem -LiteralPath $dir.FullName -File -Force -ErrorAction Stop).Name)
      $loads = "$($module.Name).psd1", "$($module.Name).psm1", "$($module.Name).dll" | Where-Object { $files -contains $_ }
      [PSCustomObject]@{
        Module = $module.Name; Version = $parsed; Path = $dir.FullName; Label = "$($module.Name) $($dir.Name)"
        Removable = $loads -and $files -contains 'PSGetModuleInfo.xml' -and -not $dir.LinkType -and -not $module.LinkType
      }
    }
  }
  $versions = @{}
  foreach ($group in ($entries | Group-Object -Property Module)) {
    $versions[$group.Name] = @($group.Group | Sort-Object -Property Version -Descending)
  }
  return $versions
}

# One need as Name/Exact/Min/Max. All is set when a bound is not a plain version (a prerelease, a
# wildcard, or the VersionRange that PSResourceGet writes): then any installed version may be it.
function ConvertTo-ModuleNeed {
  param([string]$Name, $Exact, $Min, $Max, $Range)

  $need = @{ Name = $Name; Exact = $Exact; Min = $Min; Max = $Max; All = [bool]$Range }
  foreach ($bound in 'Exact', 'Min', 'Max') {
    $parsed = $null
    if ($need[$bound] -and -not [version]::TryParse([string]$need[$bound], [ref]$parsed)) { $need['All'] = $true }
    $need[$bound] = $parsed
  }
  [PSCustomObject]$need
}

# What one installed module version needs. Reads both files that say so: the manifest, and
# PSGetModuleInfo.xml, the only one where Az lists its exact versions. Throws when a file that
# exists cannot be read.
function Get-ModuleNeed {
  param([string]$Name, [string]$Path)

  # -Force: Install-Module hides PSGetModuleInfo.xml on Windows and macOS.
  $files = Get-ChildItem -LiteralPath $Path -File -Force -ErrorAction Stop
  foreach ($manifest in ($files | Where-Object { $_.Name -eq "$Name.psd1" })) {
    $readArgs = @{ LiteralPath = $manifest.FullName; ErrorAction = 'Stop' }
    # Only newer PowerShell has this switch; without it a manifest of over 500 keys is refused.
    if ((Get-Command Import-PowerShellDataFile).Parameters.ContainsKey('SkipLimitCheck')) {
      $readArgs['SkipLimitCheck'] = $true
    }
    foreach ($need in (Import-PowerShellDataFile @readArgs).RequiredModules) {
      if ($need -is [string]) {
        ConvertTo-ModuleNeed -Name $need
      } elseif ($need) {
        ConvertTo-ModuleNeed -Name $need.ModuleName -Exact $need.RequiredVersion -Min $need.ModuleVersion -Max $need.MaximumVersion
      }
    }
  }
  foreach ($info in ($files | Where-Object { $_.Name -eq 'PSGetModuleInfo.xml' })) {
    foreach ($need in (Import-Clixml -LiteralPath $info.FullName -ErrorAction Stop).Dependencies) {
      if ($need) {
        ConvertTo-ModuleNeed -Name $need.Name -Exact $need.RequiredVersion -Min $need.MinimumVersion -Max $need.MaximumVersion -Range $need.VersionRange
      }
    }
  }
}

# The paths to keep, as the keys of a hashtable: everything that is not Removable; and of the rest,
# for each module, the newest version, the one powershell_module_pins.psd1 names, and the newest
# that satisfies each need of anything kept.
# Throws when the needs of a kept version cannot be read.
function Get-ModuleVersionToKeep {
  param([hashtable]$Installed)

  $data = Import-PowerShellDataFile -LiteralPath (Join-Path $PSScriptRoot 'powershell_module_pins.psd1')
  $keep = @{}
  $queue = [System.Collections.Generic.Queue[object]]::new()
  foreach ($name in $Installed.Keys) {
    $pins = foreach ($group in $data.Values) { if ($group[$name]) { [version]$group[$name] } }
    $Installed[$name] | Where-Object { $_.Removable } | Select-Object -First 1 | ForEach-Object { $queue.Enqueue($_) }
    $Installed[$name] | Where-Object { -not $_.Removable -or $_.Version -in $pins } | ForEach-Object { $queue.Enqueue($_) }
  }
  while ($queue.Count -gt 0) {
    $item = $queue.Dequeue()
    if ($keep.ContainsKey($item.Path)) { continue }
    $keep[$item.Path] = $true
    try {
      $needs = @(Get-ModuleNeed -Name $item.Module -Path $item.Path)
    } catch {
      throw "cannot read what $($item.Label) needs: $($_.Exception.Message)"
    }
    foreach ($need in $needs) {
      $candidates = @($Installed[$need.Name] | Where-Object { $_.Removable })
      if (-not $need.All) {
        $candidates = @($candidates | Where-Object {
          (-not $need.Exact -or $_.Version -eq $need.Exact) -and
          (-not $need.Min -or $_.Version -ge $need.Min) -and
          (-not $need.Max -or $_.Version -le $need.Max)
        } | Select-Object -First 1)
      }
      $candidates | ForEach-Object { $queue.Enqueue($_) }
    }
  }
  return $keep
}

# Install-Module adds a version beside the old ones and nothing removes those: the Studio had 599
# old versions, 13 GB (2026-12-24). Removes from <Root> what Get-ModuleVersionToKeep does not
# name, and nothing at all when it cannot tell.
function Remove-OldModuleVersion {
  [CmdletBinding(SupportsShouldProcess)]
  param([Parameter(Mandatory)][string]$Root)

  if (-not (Test-Path -LiteralPath $Root -PathType Container)) { return }
  try {
    $installed = Get-InstalledModuleVersion -Root $Root
    $keep = Get-ModuleVersionToKeep -Installed $installed
  } catch {
    Write-Warning "No old module version is removed: $($_.Exception.Message)"
    return
  }
  foreach ($item in ($installed.Values | ForEach-Object { $_ } | Sort-Object -Property Label)) {
    if (-not $item.Removable -or $keep.ContainsKey($item.Path) -or -not $PSCmdlet.ShouldProcess($item.Path, 'Remove old module version')) { continue }
    try {
      Remove-Item -LiteralPath $item.Path -Recurse -Force -ErrorAction Stop
      Write-Output "Removed old module version $($item.Label)"
    } catch {
      Write-Warning "Could not remove old module version $($item.Label): $($_.Exception.Message)"
    }
  }
}

# Skip when dot-sourced (tests) so loading the file never installs anything.
if ($MyInvocation.InvocationName -ne '.') {
  try {
    Install-PinnedModule
    exit 0
  } catch {
    Write-Error $_
    exit 1
  }
}
