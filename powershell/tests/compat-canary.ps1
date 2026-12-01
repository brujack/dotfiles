# Canary: one construct that Windows PowerShell 5.1 cannot parse. Both 5.1 lint passes (the Compat51 and Syntax51 settings) must each report exactly one PSUseCompatibleSyntax finding here; any other count means the rules stopped working.
$a = $null ?? 1
