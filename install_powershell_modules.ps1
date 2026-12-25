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
  if ($env:DOTFILES_PS_MODULES) { return $env:DOTFILES_PS_MODULES }
  if ($IsLinux -or $IsMacOS) {
    return [System.Management.Automation.Platform]::SelectProductNameForDirectory('USER_MODULES')
  }
  Join-Path (Split-Path -Parent $PROFILE.CurrentUserAllHosts) 'Modules'
}

# What one installed module version needs, as Name/Exact/Min/Max. Reads both files that say so:
# the manifest, and PSGetModuleInfo.xml, the only one where Az lists its exact versions. Throws
# when a file that exists cannot be read.
function Get-ModuleNeed {
  param([string]$Name, [string]$Path)

  $manifest = Join-Path $Path "$Name.psd1"
  if (Test-Path -LiteralPath $manifest) {
    $readArgs = @{ LiteralPath = $manifest; ErrorAction = 'Stop' }
    # Only newer PowerShell has this switch; without it a manifest of over 500 keys is refused.
    if ((Get-Command Import-PowerShellDataFile).Parameters.ContainsKey('SkipLimitCheck')) {
      $readArgs['SkipLimitCheck'] = $true
    }
    foreach ($need in (Import-PowerShellDataFile @readArgs).RequiredModules) {
      if ($need -is [string]) {
        [PSCustomObject]@{ Name = $need; Exact = $null; Min = $null; Max = $null }
      } elseif ($need) {
        [PSCustomObject]@{ Name = $need.ModuleName; Exact = $need.RequiredVersion; Min = $need.ModuleVersion; Max = $need.MaximumVersion }
      }
    }
  }
  $info = Join-Path $Path 'PSGetModuleInfo.xml'
  if (Test-Path -LiteralPath $info) {
    foreach ($need in (Import-Clixml -LiteralPath $info -ErrorAction Stop).Dependencies) {
      if ($need) {
        [PSCustomObject]@{ Name = $need.Name; Exact = $need.RequiredVersion; Min = $need.MinimumVersion; Max = $need.MaximumVersion }
      }
    }
  }
}

# Install-Module adds a version beside the old ones and nothing removes those: the Studio had 599
# old versions, 13 GB (2026-12-24). For each module in <Root> keep the newest version, the one
# powershell_module_pins.psd1 names, and the newest that satisfies each need of a kept version;
# remove the rest. When the needs of a kept version cannot be read, remove nothing.
function Remove-OldModuleVersion {
  [CmdletBinding(SupportsShouldProcess)]
  param([Parameter(Mandatory)][string]$Root)

  if (-not (Test-Path -LiteralPath $Root -PathType Container)) { return }
  # Module name -> its versions, newest first. Links and folders not named like a version stay.
  $versions = @{}
  foreach ($module in (Get-ChildItem -LiteralPath $Root -Directory | Where-Object { -not $_.LinkType })) {
    $found = foreach ($dir in (Get-ChildItem -LiteralPath $module.FullName -Directory | Where-Object { -not $_.LinkType })) {
      $parsed = $null
      if ([version]::TryParse($dir.Name, [ref]$parsed)) {
        [PSCustomObject]@{ Module = $module.Name; Version = $parsed; Path = $dir.FullName; Label = "$($module.Name) $($dir.Name)" }
      }
    }
    if ($found) { $versions[$module.Name] = @($found | Sort-Object -Property Version -Descending) }
  }

  $data = Import-PowerShellDataFile -LiteralPath (Join-Path $PSScriptRoot 'powershell_module_pins.psd1')
  $keep = @{}
  $queue = [System.Collections.Generic.Queue[object]]::new()
  foreach ($name in $versions.Keys) {
    $pins = foreach ($group in $data.Values) { if ($group[$name]) { [version]$group[$name] } }
    $versions[$name] | Select-Object -First 1 | ForEach-Object { $queue.Enqueue($_) }
    $versions[$name] | Where-Object { $_.Version -in $pins } | ForEach-Object { $queue.Enqueue($_) }
  }
  while ($queue.Count -gt 0) {
    $item = $queue.Dequeue()
    if ($keep.ContainsKey($item.Path)) { continue }
    $keep[$item.Path] = $true
    try {
      $needs = @(Get-ModuleNeed -Name $item.Module -Path $item.Path)
    } catch {
      Write-Warning "Cannot read what $($item.Label) needs, so no old module version is removed: $($_.Exception.Message)"
      return
    }
    foreach ($need in $needs) {
      $versions[[string]$need.Name] | Where-Object {
        (-not $need.Exact -or $_.Version -eq [version]$need.Exact) -and
        (-not $need.Min -or $_.Version -ge [version]$need.Min) -and
        (-not $need.Max -or $_.Version -le [version]$need.Max)
      } | Select-Object -First 1 | ForEach-Object { $queue.Enqueue($_) }
    }
  }

  foreach ($name in ($versions.Keys | Sort-Object)) {
    foreach ($item in $versions[$name]) {
      if ($keep.ContainsKey($item.Path) -or -not $PSCmdlet.ShouldProcess($item.Path, 'Remove old module version')) { continue }
      try {
        Remove-Item -LiteralPath $item.Path -Recurse -Force -ErrorAction Stop
        Write-Output "Removed old module version $($item.Label)"
      } catch {
        Write-Warning "Could not remove old module version $($item.Label): $($_.Exception.Message)"
      }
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
