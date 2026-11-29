# Installs the test tooling the runners and CI import, at the exact versions pinned in the
# Test section of powershell_module_pins.psd1.
function Install-TestModule {
  param([bool]$Windows = [bool]$IsWindows)

  $pins = (Import-PowerShellDataFile -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath '../powershell_module_pins.psd1')).Test
  foreach ($name in ($pins.Keys | Sort-Object)) {
    $installArgs = @{
      Name            = $name
      RequiredVersion = $pins[$name]
      Scope           = 'CurrentUser'
      Repository      = 'PSGallery'
      Force           = $true
      ErrorAction     = 'Stop'
    }
    # Windows PowerShell ships its own signed Pester, so a publisher mismatch would
    # otherwise stop the Pester install there. Scoped to Pester: no other module needs it.
    if ($Windows -and $name -eq 'Pester') { $installArgs['SkipPublisherCheck'] = $true }
    Write-Output "Installing '$name' $($pins[$name])"
    Install-Module @installArgs
  }
}

# Dot-sourcing (tests) defines the function without installing anything.
if ($MyInvocation.InvocationName -ne '.') { Install-TestModule }
