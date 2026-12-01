# Syntax-only 5.1 check for setup_windows.ps1, which needs PowerShell 7 at run time but must
# still parse under 5.1 so that it can print its refusal message there, and for tests/bootstrap.Tests.ps1,
# which the 5.1 CI step runs and so must parse there too.
@{
    IncludeRules = @('PSUseCompatibleSyntax')
    Rules        = @{
        PSUseCompatibleSyntax = @{ Enable = $true; TargetVersions = @('5.1') }
    }
}
