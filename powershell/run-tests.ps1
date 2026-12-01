# Lints, then runs Pester with the coverage floor; the shared setup and lint live in runner-common.ps1.
. (Join-Path -Path $PSScriptRoot -ChildPath 'runner-common.ps1')
$testPins = Initialize-Runner
Invoke-Lint

$pesterVersion = if ($testPins) { $testPins['Pester'] }
if (-not $pesterVersion) {
    Write-Error "Pester has no pin in powershell_module_pins.psd1 (Test section)"
    exit 1
}
try { Import-Module Pester -RequiredVersion $pesterVersion -ErrorAction Stop }
catch {
    Write-Error "Pester $pesterVersion cannot be loaded. Install it: pwsh -NoProfile -File ./install-test-modules.ps1"
    exit 1
}
$config = New-PesterConfiguration
$config.Run.Path = 'tests/'
$config.Run.Exit = $true
$config.Run.PassThru = $true
$config.Output.Verbosity = 'Detailed'
$config.CodeCoverage.Enabled = $true
$config.CodeCoverage.Path = @('./setup_windows.ps1', '../install_powershell_modules.ps1', '../update_powershell_modules.ps1', '../profile.ps1', './bootstrap.ps1')
$config.CodeCoverage.OutputFormat = 'JaCoCo'
$config.CodeCoverage.OutputPath = './coverage.xml'
$result = Invoke-Pester -Configuration $config

if ($null -eq $result.CodeCoverage) {
    Write-Error "Pester $pesterVersion returned no CodeCoverage result"
    exit 1
}
Write-Output ""
Write-Output "Coverage: $($result.CodeCoverage.CoveragePercent)%"

if ($result.CodeCoverage.CoveragePercent -lt 90) {
    Write-Error "Coverage $($result.CodeCoverage.CoveragePercent)% is below 90% floor"
    exit 1
}
