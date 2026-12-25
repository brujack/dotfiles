# Enforce the pinned module versions instead of a bare Update-Module, which would move
# every module past the pins in install_powershell_modules.ps1.
. (Join-Path $PSScriptRoot 'install_powershell_modules.ps1')
try {
  Install-PinnedModule
  # Not reached when an install failed: the old versions may be the only working ones then.
  Remove-OldModuleVersion -Root (Get-UserModuleRoot)
  exit 0
} catch {
  Write-Error $_
  exit 1
}
