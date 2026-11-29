param([bool]$OnUnix = ($IsLinux -or $IsMacOS))

# powershell_module_pins.psd1 sits next to the real profile.ps1; the profile itself is
# usually a symlink in ~/.config/powershell, so follow it before looking for the file.
function Get-ModulePinFile {
  param([string]$ProfilePath)
  $item = Get-Item -LiteralPath $ProfilePath
  $real = $item.ResolveLinkTarget($true)
  $dir = if ($real) { $real.DirectoryName } else { $item.DirectoryName }
  return Join-Path $dir 'powershell_module_pins.psd1'
}

function Import-PinnedModule {
  param([string]$PinFile, [bool]$OnUnix = ($IsLinux -or $IsMacOS))
  if (-not $PinFile) { $PinFile = Get-ModulePinFile -ProfilePath $PSCommandPath }

  $wanted = @(
    "posh-awsp",
    "posh-git",
    "PSFzf",
    "Terminal-Icons"
  )
  if ($OnUnix) { $wanted = @("Microsoft.PowerShell.UnixTabCompletion") + $wanted }

  $data = Import-PowerShellDataFile -LiteralPath $PinFile
  $pins = @{}
  foreach ($group in @('Common', 'Unix')) {
    foreach ($name in $data[$group].Keys) { $pins[$name] = $data[$group][$name] }
  }

  # One scan of the module path for every wanted module: each -ListAvailable call walks it.
  $available = @(Get-Module -ListAvailable -Name $wanted)

  foreach ($Mod in $wanted) {
    $version = $pins[$Mod]
    # Never import an unpinned module among those this profile imports, or fall back to
    # whatever version is installed.
    if (-not $version) {
      Write-Warning "Module '$Mod' has no pin in $PinFile; not imported"
      continue
    }
    if ($available | Where-Object { $_.Name -eq $Mod -and $_.Version -eq [version]$version }) {
      Import-Module -Name $Mod -RequiredVersion $version
    }
    else {
      Write-Warning "Module '$Mod' $version is not installed; run install_powershell_modules.ps1"
    }
  }
}

# oh-my-posh --init --shell pwsh --config ~/.config/powershell/bruce.omp.json | Invoke-Expression

# $env:POSH_GIT_ENABLED = $true

function BackOne {
  Set-Location ..
}
function BackTwo {
  Set-Location ../..
}
function ShowIcons {
  Get-ChildItem -Path . -Force
}

New-Alias -Force -Name '..' -Value 'BackOne'
New-Alias -Force -Name '...' -Value 'BackTwo'
New-Alias -Force -Name 'll' -Value 'ShowIcons'
New-Alias -Force -Name 'vim' -Value 'nvim'

if ($OnUnix) {
  if (Get-Command "starship") {
    Invoke-Expression (&starship init powershell)
  }
  else {
    Write-Output "starship not installed"
  }
}
else {
  if (Get-Command "starship.exe") {
    Invoke-Expression (&starship.exe init powershell)
  }
  else {
    Write-Output "starship.exe not installed"
  }
}

# for zoxide
if ($OnUnix) {
  if (Get-Command "zoxide") {
    Invoke-Expression (& {
      $hook = if ($PSVersionTable.PSVersion.Major -lt 6) { 'prompt' } else { 'pwd' }
      (zoxide init --hook $hook powershell | Out-String)
    })
  }
  else {
    Write-Output "zoxide not installed"
  }
}
else {
  if (Get-Command "zoxide.exe") {
    Invoke-Expression (& {
      $hook = if ($PSVersionTable.PSVersion.Major -lt 6) { 'prompt' } else { 'pwd' }
      (zoxide.exe init --hook $hook powershell | Out-String)
    })
  }
  else {
    Write-Output "zoxide.exe not installed"
  }
}

Import-PinnedModule -OnUnix $OnUnix

Set-PSReadLineKeyHandler -Key UpArrow -Function HistorySearchBackward
# Set-PSReadLineKeyHandler -Key Tab -Function MenuComplete
Set-PSReadLineOption -HistorySearchCursorMovesToEnd:$true

# replace 'Ctrl+t' and 'Ctrl+r' with your preferred bindings:
Set-PsFzfOption -PSReadlineChordProvider 'Ctrl+t' -PSReadlineChordReverseHistory 'Ctrl+r'
Set-PsFzfOption -TabExpansion
Set-PSReadLineKeyHandler -Key Tab -ScriptBlock { Invoke-FzfTabCompletion }

Remove-Variable -Name OnUnix -ErrorAction SilentlyContinue
