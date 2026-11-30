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

# Both tools print their shell integration as script text; Invoke-Expression is the only way to load it.
function Initialize-ShellTool {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingInvokeExpression', '', Justification = 'starship and zoxide emit their shell integration as script text; there is no other way to load it')]
  param([string]$Name, [string[]]$InitArgs, [bool]$OnUnix)
  $exe = if ($OnUnix) { $Name } else { "$Name.exe" }
  if (Get-Command $exe -ErrorAction SilentlyContinue) {
    Invoke-Expression ((& $exe @InitArgs) | Out-String)
  }
  else {
    Write-Output "$exe not installed"
  }
}

Initialize-ShellTool -Name starship -InitArgs init, powershell -OnUnix $OnUnix
Initialize-ShellTool -Name zoxide -InitArgs init, --hook, pwd, powershell -OnUnix $OnUnix

Import-PinnedModule -OnUnix $OnUnix

Set-PSReadLineKeyHandler -Key UpArrow -Function HistorySearchBackward
# Set-PSReadLineKeyHandler -Key Tab -Function MenuComplete
Set-PSReadLineOption -HistorySearchCursorMovesToEnd:$true

# The PSFzf options and the Tab handler only make sense when PSFzf is loaded; without it
# Set-PsFzfOption and Invoke-FzfTabCompletion do not exist.
if (Get-Module -Name PSFzf) {
  # replace 'Ctrl+t' and 'Ctrl+r' with your preferred bindings:
  Set-PsFzfOption -PSReadlineChordProvider 'Ctrl+t' -PSReadlineChordReverseHistory 'Ctrl+r'
  Set-PsFzfOption -TabExpansion
  Set-PSReadLineKeyHandler -Key Tab -ScriptBlock { Invoke-FzfTabCompletion }
}

Remove-Variable -Name OnUnix -ErrorAction SilentlyContinue
