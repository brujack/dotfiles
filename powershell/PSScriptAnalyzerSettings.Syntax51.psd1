# Syntax-only 5.1 check for setup_windows.ps1, which needs PowerShell 7 at run time but must
# still parse under 5.1 so that it can print its refusal message there.
@{
    IncludeRules = @('PSUseCompatibleSyntax')
    Rules        = @{
        PSUseCompatibleSyntax = @{ Enable = $true; TargetVersions = @('5.1') }
    }
}
