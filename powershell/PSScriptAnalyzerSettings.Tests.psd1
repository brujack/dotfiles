# Settings for tests/*.Tests.ps1. Global stub functions and mock parameter lists
# are the Pester pattern, so these two rules do not apply to test files.
@{ ExcludeRules = @('PSAvoidGlobalVars', 'PSReviewUnusedParameter') }
