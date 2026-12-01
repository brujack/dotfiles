# Shared opening of run-lint.ps1 and run-tests.ps1, dot-sourced by each. The setup is a function
# because an exit in a dot-sourced file's top level ends only that file, not the runner; an exit
# in a function ends the runner.

# Reports a failure and ends the runner. Write-Error from inside a function is rendered with a
# source-line frame that word-wraps the message at 80 columns; one plain stderr line keeps the
# message greppable and identical for every failure.
function Invoke-RunnerFailure {
    param([string]$Message)
    $Host.UI.WriteErrorLine($Message)
    exit 1
}

# Returns the Test pins. Restores user module paths not added when running with -NoProfile.
# Uses GetFolderPath('MyDocuments') instead of $HOME/Documents so that OneDrive-redirected
# Documents folders on Windows are resolved correctly. Relative paths in this file (settings,
# targets) resolve against this directory, whatever the caller's working directory.
function Initialize-Runner {
    Set-Location -LiteralPath $PSScriptRoot
    $sep = [IO.Path]::PathSeparator
    # DOTFILES_PS_DOCUMENTS overrides it: on Windows the known folder ignores USERPROFILE, so
    # only an override can move it (tests use it to hide the real modules).
    $docs = if ($env:DOTFILES_PS_DOCUMENTS) { $env:DOTFILES_PS_DOCUMENTS } else { [Environment]::GetFolderPath('MyDocuments') }
    # DOTFILES_PS_PIN_FILE points the runner at a fixture pin file (tests only) and says so with
    # a warning (the warning stream, which pwsh -File prints on stdout). A missing or unreadable
    # file sets $pinError, and the runner exits 1 with that error instead of a misleading "has no pin".
    $pinFile = if ($env:DOTFILES_PS_PIN_FILE) { $env:DOTFILES_PS_PIN_FILE } else { Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'powershell_module_pins.psd1' }
    if ($env:DOTFILES_PS_PIN_FILE) { Write-Warning "using pin file override: $pinFile" }
    $pinError = $null
    $testPins = try { (Import-PowerShellDataFile -LiteralPath $pinFile -ErrorAction Stop).Test } catch { $pinError = "cannot read pin file ${pinFile}: $($_.Exception.Message)"; $null }
    if ($pinError) { Invoke-RunnerFailure $pinError }
    @(
        (Join-Path -Path $HOME -ChildPath '.local' -AdditionalChildPath 'share', 'powershell', 'Modules')   # pwsh, macOS/Linux
        if ($docs) {
            (Join-Path -Path $docs -ChildPath 'PowerShell' -AdditionalChildPath 'Modules')             # pwsh, Windows
            (Join-Path -Path $docs -ChildPath 'WindowsPowerShell' -AdditionalChildPath 'Modules')         # Windows PowerShell, Windows
        }
    ) | Where-Object { $_ -and (Test-Path $_) -and ($env:PSModulePath -split $sep) -notcontains $_ } |
        ForEach-Object { $env:PSModulePath = $_ + $sep + $env:PSModulePath }

    # Fail closed when a tool module is missing: a bare Import-Module error is non-terminating
    # and the run would carry on (and exit 0) without analysing anything.
    foreach ($tool in @('PSScriptAnalyzer')) {
        $version = if ($testPins) { $testPins[$tool] }
        if (-not $version) {
            Invoke-RunnerFailure "$tool has no pin in powershell_module_pins.psd1 (Test section)"
        }
        try { Import-Module $tool -RequiredVersion $version -ErrorAction Stop }
        catch {
            Invoke-RunnerFailure "$tool $version cannot be loaded. Install it: pwsh -NoProfile -File ./install-test-modules.ps1"
        }
    }
    return $testPins
}

# Lint targets. The production list sits next to the test list so both runners lint the same
# files; relative paths resolve against this directory (Initialize-Runner sets the location).
$ProductionTargets = @('./run-lint.ps1', './run-tests.ps1', './runner-common.ps1', './install-test-modules.ps1', './setup_windows.ps1', '../install_powershell_modules.ps1', '../update_powershell_modules.ps1', '../profile.ps1', './bootstrap.ps1')

# Fail closed: -ErrorAction Stop does not terminate Invoke-ScriptAnalyzer, so a missing
# settings file or target would print an error and still exit 0. Check every path up
# front, analyse each file in its own call (-Path takes one string) and treat any error
# the analyzer records as a failure.
function Invoke-Lint {
    $TestTargets = @(Get-ChildItem -Path './tests/*.Tests.ps1' -ErrorAction SilentlyContinue | ForEach-Object { './tests/' + $_.Name })
    # An empty glob would lint no test file and pass; fail closed instead.
    if ($TestTargets.Count -eq 0) { Invoke-RunnerFailure 'lint input missing: ./tests/*.Tests.ps1' }
    $jobs = @(
        @{ Settings = './PSScriptAnalyzerSettings.psd1'; Targets = $ProductionTargets }
        @{ Settings = './PSScriptAnalyzerSettings.Tests.psd1'; Targets = $TestTargets }
        # Windows PowerShell 5.1 pass: bootstrap.ps1 must be clean; setup_windows.ps1 and tests/bootstrap.Tests.ps1 (run by the 5.1 CI step) only have to parse.
        @{ Settings = './PSScriptAnalyzerSettings.Compat51.psd1'; Targets = @('./bootstrap.ps1') }
        @{ Settings = './PSScriptAnalyzerSettings.Syntax51.psd1'; Targets = @('./setup_windows.ps1', './tests/bootstrap.Tests.ps1') }
        # The canary holds one 7-only construct and must yield exactly one PSUseCompatibleSyntax
        # finding under each 5.1 settings file: proof both files are live and that no other rule fires.
        @{ Settings = './PSScriptAnalyzerSettings.Compat51.psd1'; Targets = @('./tests/compat-canary.ps1'); ExpectedRule = 'PSUseCompatibleSyntax' }
        @{ Settings = './PSScriptAnalyzerSettings.Syntax51.psd1'; Targets = @('./tests/compat-canary.ps1'); ExpectedRule = 'PSUseCompatibleSyntax' }
    )
    foreach ($job in $jobs) {
        foreach ($path in @($job.Settings) + $job.Targets) {
            if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { Invoke-RunnerFailure "lint input missing: $path" }
        }
    }
    $findings = @()
    foreach ($job in $jobs) {
        foreach ($file in $job.Targets) {
            $analyzerErrors = $null
            $result = @(Invoke-ScriptAnalyzer -Path $file -Settings $job.Settings -ErrorVariable analyzerErrors -ErrorAction SilentlyContinue)
            if ($analyzerErrors) { Invoke-RunnerFailure "PSScriptAnalyzer failed on ${file}: $($analyzerErrors -join '; ')" }
            if ($job.ContainsKey('ExpectedRule')) {
                if ($result.Count -ne 1 -or $result[0].RuleName -ne $job.ExpectedRule) {
                    $got = if ($result.Count) { ($result | ForEach-Object { $_.RuleName }) -join ', ' } else { 'none' }
                    $result | Format-Table -AutoSize | Out-String | ForEach-Object { $Host.UI.WriteErrorLine($_) }
                    Invoke-RunnerFailure "compatibility canary expected one $($job.ExpectedRule) finding, got: $got"
                }
            } else {
                $findings += $result
            }
        }
    }
    if ($findings.Count -gt 0) { $findings | Format-Table -AutoSize; exit 1 }
}
