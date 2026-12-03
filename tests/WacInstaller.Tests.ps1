Describe 'Interactive WAC setup' {
  BeforeAll {
    $root = Split-Path -Parent $PSScriptRoot
    . (Join-Path $root 'interactive-installer.ps1')
  }

  It 'offers Update first only for a managed installation' {
    $managed = [pscustomobject]@{ IsInstalledByThisSetup = $true }
    $fresh = [pscustomobject]@{ IsInstalledByThisSetup = $false }
    (Get-WacTuiActionItems $managed)[0].Action | Should -Be 'Update'
    (Get-WacTuiActionItems $fresh).Action -contains 'Update' | Should -Be $false
    (Get-WacTuiActionItems $managed).Count | Should -Be 5
  }

  It 'updates using saved settings and a fresh installer even after editing the custom plan' {
    $config = New-WacTuiConfig
    $config.Action = 'Update'
    $config.InstallerPath = 'cached.exe'
    $config.SkipExtraction = $true
    $config.Port = 1234
    $arguments = ConvertTo-WacSetupEngineArguments $config
    foreach ($flag in '-RefreshInstaller', '-KeepExistingData', '-RequireSetupMarker', '-DataDir', '-Language') {
      $arguments -contains $flag | Should -Be $true
    }
    foreach ($flag in '-InstallerPath', '-SkipExtraction', '-Port', '-PurgeData', '-GenerateCertificate') {
      $arguments -contains $flag | Should -Be $false
    }
    (Get-WacTuiPrimaryActionText $config 'Ru') | Should -Be 'Обновить'
  }

  It 'writes localized UTF-8 logs and reads progress independently of display language' {
    $engine = Join-Path $root 'wac-setup-engine.ps1'
    foreach ($lang in 'Ru', 'En') {
      $log = Join-Path $TestDrive "$lang.log"
      . $engine -WhatIf -Language $lang -LogPath $log
      Write-Log 'TCP port {0} is listening' -FormatArgs @(7443) -Phase 'PortCheck'
      $line = (Get-WacTuiInstallLogLines $log)[0]
      $expected = if ($lang -eq 'Ru') { 'TCP-порт 7443 принимает подключения' } else { 'TCP port 7443 is listening' }
      (Convert-WacTuiInstallLogLine -Line $line -Language $lang) | Should -Be $expected
      (Get-WacTuiProgressFromLogLines @($line)).Percent | Should -Be 99
    }
  }

  It 'waits for the installer and reports its exit code <Code>' -TestCases @(
    @{ Code = 0 }, @{ Code = 23 }
  ) {
    param([int]$Code)
    $script:fixtureExit = $Code
    $config = New-WacTuiConfig
    $config.AcceptedTerms = $true
    $config.Language = 'En'
    $script:fixtureLog = Join-Path $TestDrive 'process.log'
    $script:frames = New-Object System.Collections.ArrayList
    Mock Get-WacTuiInstallState { [pscustomobject]@{ MarkerStatus = 'Valid' } }
    Mock Test-WacTuiAdmin { $false }
    Mock Get-WacTuiWindowsPowerShellPath { (Get-Process -Id $PID).Path }
    Mock New-WacTuiInstallLogPath { $script:fixtureLog }
    Mock Set-WacTuiCursorVisible {}
    Mock Set-WacTuiAnimatedTerminalTitle {}
    Mock Show-WacTuiFrame {
      if ($Title -eq (Get-WacTuiCompleteTitle $config 'En')) {
        [IO.File]::ReadAllText($script:fixtureLog) | Should -Be 'finished'
      }
      [void]$script:frames.Add($Title)
    }
    Mock Invoke-WacTuiProcessRunAs {
      $Plan.ArgumentList -contains '-NonInteractive' | Should -Be $true
      $Plan.FilePath | Should -Be (Get-Process -Id $PID).Path
      $fixture = Join-Path $TestDrive 'delayed child.ps1'
      Set-Content -LiteralPath $fixture -Value 'param($Log, $ResultCode); Start-Sleep -Milliseconds 400; [IO.File]::WriteAllText($Log, "finished"); exit $ResultCode'
      $Plan.ArgumentList = @('-NoProfile','-NonInteractive','-File',$fixture,$Plan.LogPath,([string]$script:fixtureExit))
      Invoke-WacTuiProcessHidden -Plan $Plan
    }
    $failure = $null
    try { Invoke-WacTuiApply $config } catch { $failure = $_.Exception.Message }
    if ($Code) { $failure | Should -Match ([string]$Code) } else { ($null -eq $failure) | Should -Be $true }
    [IO.File]::ReadAllText($script:fixtureLog) | Should -Be 'finished'
    ($script:frames -contains (Get-WacTuiCompleteTitle $config 'En')) | Should -Be ($Code -eq 0)
  }
}
