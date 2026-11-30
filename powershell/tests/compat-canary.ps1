# Canary: one construct that Windows PowerShell 5.1 cannot parse. The Compat51 lint pass expects exactly one finding here; any other count means the rules stopped working.
$a = $null ?? 1
