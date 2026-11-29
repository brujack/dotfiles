BeforeAll {
  # Save the home-related environment first, so AfterAll can restore it even if the rest of
  # BeforeAll fails (R12).
  $script:savedEnv = @{
    HOME        = $env:HOME
    USERPROFILE = $env:USERPROFILE
    APPDATA     = $env:APPDATA
  }
  $script:savedProviderHome = (Get-PSProvider FileSystem).Home

  # Every command that could install or change repository state is stubbed if absent and
  # mocked BEFORE any dot-source or script run.
  foreach ($name in @('Install-Module', 'Update-Module', 'Save-Module', 'Set-PSRepository', 'Install-PSResource')) {
    if (-Not (Get-Command $name -ErrorAction SilentlyContinue)) {
      Set-Item -Path "function:global:$name" -Value { param($Name, $RequiredVersion, $Repository, $Scope, [switch]$Force, [switch]$AcceptLicense) }
    }
  }
  # Fail closed: these throw unless a test mocks them with a -ParameterFilter that matches
  # the call. An unfiltered inner mock would replace these defaults, so inner mocks of
  # Install-Module must always be filtered, and Update-Module and Set-PSRepository are never
  # mocked again (a call to either is a failure).
  Mock Install-Module   { throw "unmocked call: Install-Module $args" }
  Mock Update-Module    { throw "unmocked call: Update-Module $args" }
  Mock Set-PSRepository { throw "unmocked call: Set-PSRepository $args" }
  Mock Save-Module      { throw "unmocked call: Save-Module $args" }
  Mock Install-PSResource { throw "unmocked call: Install-PSResource $args" }
  Mock Write-Output { }
  Mock Get-Module   { $null }
  # Only to get Get-ModulePin; the guard stops it installing anything.
  . (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '..', 'install_powershell_modules.ps1')
  $script:updateScript = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '..', 'update_powershell_modules.ps1'
}

AfterAll {
  if ($null -ne $script:savedEnv) {
    foreach ($name in $script:savedEnv.Keys) {
      if ($null -eq $script:savedEnv[$name]) {
        Remove-Item -LiteralPath "Env:$name" -ErrorAction SilentlyContinue
      } else {
        Set-Item -LiteralPath "Env:$name" -Value $script:savedEnv[$name]
      }
    }
    (Get-PSProvider FileSystem).Home = $script:savedProviderHome
  }
}

Describe "update_powershell_modules.ps1" {
  BeforeEach {
    Mock Install-Module   { } -ParameterFilter { $Repository -eq 'PSGallery' -and $Scope -eq 'CurrentUser' -and $Force -and $RequiredVersion -match '^\d+(\.\d+)+$' }
    Mock Write-Output     { }
    Mock Get-Module       { $null }
  }

  It "never calls Update-Module, which would move modules past the pins" {
    & $script:updateScript
    Should -Invoke Update-Module -Times 0
  }

  It "enforces the pins by installing each pinned module" {
    & $script:updateScript
    $pins = Get-ModulePin -Unix:($IsLinux -or $IsMacOS)
    Should -Invoke Install-Module -Times $pins.Count -Exactly -ParameterFilter {
      $RequiredVersion -eq $pins[[string]$Name]
    }
  }

  It "does nothing when every pinned version is already installed" {
    Mock Get-Module {
      $pins = Get-ModulePin -Unix:($IsLinux -or $IsMacOS)
      [PSCustomObject]@{ Name = $Name; Version = [version]$pins[[string]$Name] }
    }
    & $script:updateScript
    Should -Invoke Install-Module -Times 0
  }

  It "never changes PSGallery trust" {
    & $script:updateScript
    Should -Invoke Set-PSRepository -Times 0
  }
}
