# Restore user module paths not added when running with -NoProfile.
# Use GetFolderPath('MyDocuments') instead of $HOME/Documents so that
# OneDrive-redirected Documents folders on Windows are resolved correctly.
# Relative paths below (settings, targets, tests/) resolve against this directory, whatever
# the caller's working directory.
Set-Location -LiteralPath $PSScriptRoot
$sep = [IO.Path]::PathSeparator
# DOTFILES_PS_DOCUMENTS overrides it: on Windows the known folder ignores USERPROFILE, so
# only an override can move it (tests use it to hide the real modules).
$docs = if ($env:DOTFILES_PS_DOCUMENTS) { $env:DOTFILES_PS_DOCUMENTS } else { [Environment]::GetFolderPath('MyDocuments') }
# DOTFILES_PS_PIN_FILE points the runner at a fixture pin file (tests only) and says so with
# a warning (the warning stream, which pwsh -File prints on stdout). A missing or unreadable
# file sets $pinError, and the runner exits 1 with that error instead of a misleading "has no pin".
$pinFile = if ($env:DOTFILES_PS_PIN_FILE) { $env:DOTFILES_PS_PIN_FILE } else { Join-Path $PSScriptRoot '..' 'powershell_module_pins.psd1' }
if ($env:DOTFILES_PS_PIN_FILE) { Write-Warning "using pin file override: $pinFile" }
$pinError = $null
$testPins = try { (Import-PowerShellDataFile -LiteralPath $pinFile -ErrorAction Stop).Test } catch { $pinError = "cannot read pin file ${pinFile}: $($_.Exception.Message)"; $null }
if ($pinError) { Write-Error $pinError; exit 1 }
@(
    (Join-Path $HOME '.local' 'share' 'powershell' 'Modules')   # pwsh, macOS/Linux
    if ($docs) {
        (Join-Path $docs 'PowerShell' 'Modules')                # pwsh, Windows
        (Join-Path $docs 'WindowsPowerShell' 'Modules')         # Windows PowerShell, Windows
    }
) | Where-Object { $_ -and (Test-Path $_) -and ($env:PSModulePath -split $sep) -notcontains $_ } |
    ForEach-Object { $env:PSModulePath = $_ + $sep + $env:PSModulePath }

# Fail closed when a tool module is missing: a bare Import-Module error is non-terminating
# and the run would carry on (and exit 0) without analysing anything.
foreach ($tool in @('PSScriptAnalyzer')) {
    $version = if ($testPins) { $testPins[$tool] }
    if (-not $version) {
        Write-Error "$tool has no pin in powershell_module_pins.psd1 (Test section)"
        exit 1
    }
    try { Import-Module $tool -RequiredVersion $version -ErrorAction Stop }
    catch {
        Write-Error "$tool $version cannot be loaded. Install it: pwsh -NoProfile -File ./install-test-modules.ps1"
        exit 1
    }
}
# Fail closed: -ErrorAction Stop does not terminate Invoke-ScriptAnalyzer, so a missing
# settings file or target would print an error and still exit 0. Check every path up
# front, analyse each file in its own call (-Path takes one string) and treat any error
# the analyzer records as a failure.
$settings = './PSScriptAnalyzerSettings.psd1'
$targets = @('./setup_windows.ps1', '../install_powershell_modules.ps1', '../update_powershell_modules.ps1', '../profile.ps1')
foreach ($path in @($settings) + $targets) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { Write-Error "lint input missing: $path"; exit 1 }
}
$r = @()
foreach ($file in $targets) {
    $analyzerErrors = $null
    $r += @(Invoke-ScriptAnalyzer -Path $file -Settings $settings -ErrorVariable analyzerErrors -ErrorAction SilentlyContinue)
    if ($analyzerErrors) { Write-Error "PSScriptAnalyzer failed on ${file}: $($analyzerErrors -join '; ')"; exit 1 }
}
if ($r.Count -gt 0) { $r | Format-Table -AutoSize; exit 1 }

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
$config.CodeCoverage.Path = @('./setup_windows.ps1', '../install_powershell_modules.ps1', '../update_powershell_modules.ps1', '../profile.ps1')
$config.CodeCoverage.OutputFormat = 'JaCoCo'
$config.CodeCoverage.OutputPath = './coverage.xml'
$result = Invoke-Pester -Configuration $config

if ($null -eq $result.CodeCoverage) {
    Write-Error "Pester returned no CodeCoverage result - verify Pester >= 5.0"
    exit 1
}
Write-Host ""
Write-Host "Coverage: $($result.CodeCoverage.CoveragePercent)%"

if ($result.CodeCoverage.CoveragePercent -lt 90) {
    Write-Error "Coverage $($result.CodeCoverage.CoveragePercent)% is below 90% floor"
    exit 1
}
