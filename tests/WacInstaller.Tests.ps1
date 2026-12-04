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

  Context 'Update and repair selection in the wizard' {
    BeforeEach {
      Mock Get-WacTuiCurrentPlatformRisk { [pscustomobject]@{ Code = 'WinClientX64' } }
      Mock Set-WacTuiWizardWindowSize {}
      Mock Show-WacTuiFrame {}
      Mock Read-WacTuiWelcomeAction { 'Next' }
      Mock Show-WacTuiLicenseScreen { 'Next' }
      Mock Read-WacTuiReadyAction { 'Install' }
      Mock Invoke-WacTuiApply {}
    }

    It 'keeps existing data in Express for a managed installation (<managed>)' -TestCases @(
      @{managed=$true}
      @{managed=$false}
    ) {
      param($managed)
      $script:installStateFixture = [pscustomobject]@{
        IsInstalledByThisSetup=$managed; MarkerStatus=$(if ($managed) { 'Valid' } else { 'Absent' }); Config=(New-WacTuiConfig)
      }
      Mock Get-WacTuiInstallState { $script:installStateFixture }
      Mock Read-WacTuiModeChoice { 'Express' }
      $config = Start-WacTuiWizard
      ((ConvertTo-WacSetupEngineArguments $config) -contains '-KeepExistingData') | Should -Be $managed
    }

    It 'updates using saved settings and a fresh installer even after editing the custom plan' {
      $script:savedConfig = New-WacTuiConfig
      $script:savedConfig.Port = 7443
      $script:choices = [System.Collections.Generic.Queue[string]]::new()
      $script:choices.Enqueue('Custom')
      $script:choices.Enqueue('Update')
      Mock Get-WacTuiInstallState {
        [pscustomobject]@{ IsInstalledByThisSetup = $true; MarkerStatus = 'Valid'; Config = $script:savedConfig }
      }
      Mock Read-WacTuiModeChoice { $script:choices.Dequeue() }
      Mock Edit-WacTuiCustomConfig {
        $Config.InstallerPath = 'cached.exe'
        $Config.SkipExtraction = $true
        $Config.Port = 1234
        'Back'
      }

      $config = Start-WacTuiWizard
      $config.Action | Should -Be 'Update'
      $config.InstallMode | Should -Be 'Update'
      $config.Port | Should -Be 7443
      $config.SkipExtraction | Should -Be $false
      $config.InstallerPath | Should -Be ''
      $arguments = ConvertTo-WacSetupEngineArguments $config
      foreach ($flag in '-RefreshInstaller', '-KeepExistingData', '-RequireSetupMarker', '-DataDir', '-Language') {
        $arguments -contains $flag | Should -Be $true
      }
      foreach ($flag in '-InstallerPath', '-SkipExtraction', '-Port', '-PurgeData', '-GenerateCertificate') {
        $arguments -contains $flag | Should -Be $false
      }
      (Get-WacTuiPrimaryActionText $config 'Ru') | Should -Be 'Обновить'
    }
  }

  It 'writes the <Locale> phase to its own UTF-8 log' -TestCases @(
    @{ Locale = 'Ru'; Expected = 'TCP-порт 7443 принимает подключения' }
    @{ Locale = 'En'; Expected = 'TCP port 7443 is listening' }
  ) {
    param([string]$Locale, [string]$Expected)
    $log = Join-Path $TestDrive "$Locale.log"
    (Test-Path -LiteralPath $log) | Should -Be $false
    . (Join-Path $root 'wac-setup-engine.ps1') -WhatIf -Language $Locale -LogPath $log
    Write-Log 'TCP port {0} is listening' -FormatArgs @(7443) -Phase 'PortCheck'
    (Test-Path -LiteralPath $log -PathType Leaf) | Should -Be $true
    $lines = Get-WacTuiInstallLogLines $log
    $lines.Count | Should -Be 1
    (Convert-WacTuiInstallLogLine -Line $lines[0] -Language $Locale) | Should -Be $Expected
    (Get-WacTuiProgressFromLogLines $lines).Percent | Should -Be 99
  }

  Context 'Direct engine elevation' {
    BeforeEach {
      $log = Join-Path $TestDrive 'diagnostics/elevation.log'
      . (Join-Path $root 'wac-setup-engine.ps1') -WhatIf -Language Ru -LogPath $log
    }

    It 'reports UAC cancellation before installation and returns 1223' {
      Mock Start-WacElevatedProcess { throw [ComponentModel.Win32Exception]::new(1223) }
      (Invoke-SelfElevated) | Should -Be 1223
      (Get-Content -LiteralPath $log -Raw -Encoding UTF8) | Should -Match 'Запрос прав администратора отменён'
    }

    It 'preserves other launch errors when the log directory is unavailable' {
      $script:DiagDir = Join-Path $TestDrive 'occupied'
      [IO.File]::WriteAllText($script:DiagDir, 'fixture')
      Mock Start-WacElevatedProcess { throw [ComponentModel.Win32Exception]::new(2) }
      $output = @(Invoke-SelfElevated 3>&1)
      $output[-1] | Should -Be 1
      ($output -join ' ') | Should -Match 'Не удалось запустить установку'
    }

    It 'passes a single effective log path to the elevated child (<kind>)' -TestCases @(
      @{kind='default'}, @{kind='explicit'}, @{kind='relative'}
    ) {
      param($kind)
      $engine = Join-Path $root 'wac-setup-engine.ps1'
      if ($kind -eq 'default') {
        if (-not (Get-PSDrive -Name C -ErrorAction SilentlyContinue)) {
          $null = New-PSDrive -Name C -PSProvider FileSystem -Root $TestDrive
        }
        . $engine -WhatIf -Language Ru
        $expected = $script:LogPath
      } else {
        $path = if ($kind -eq 'relative') { './child log.txt' } else { Join-Path $TestDrive 'chosen log.txt' }
        $expected = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($path)
        . $engine -WhatIf -Language Ru -LogPath $path
      }
      $arguments = Get-ElevationArgumentString
      [regex]::Matches($arguments, '(?i)(?:^| )-LogPath ').Count | Should -Be 1
      $arguments | Should -Match ([regex]::Escape(('-LogPath ' + (Join-CommandArgument $expected))))
    }

    It 'reports the log in the caller and preserves the elevated child exit code <Code>' -TestCases @(
      @{Code=0}, @{Code=23}
    ) {
      param($Code)
      $script:elevatedExit = $Code
      Mock Start-WacElevatedProcess {
        $start = [Diagnostics.ProcessStartInfo]::new()
        $start.FileName = (Get-Process -Id $PID).Path
        $start.Arguments = '-NoProfile -Command "Start-Sleep -Milliseconds 300; exit {0}"' -f $script:elevatedExit
        $start.UseShellExecute = $false
        [Diagnostics.Process]::Start($start)
      }
      $result = @(Invoke-SelfElevated 3>&1 6>&1)
      $result[-1] | Should -Be $Code
      $warnings = @($result | Where-Object { $_ -is [Management.Automation.WarningRecord] })
      if ($Code -eq 0) {
        $warnings.Count | Should -Be 0
        $messages = @($result | Where-Object { $_ -is [Management.Automation.InformationRecord] } | ForEach-Object { $_.ToString() })
        $messages | Should -Contain ((Get-Text 'LogPath') -f $log)
      } else {
        $warnings.Count | Should -Be 1
        $warnings[0].Message | Should -Be ((Get-Text 'FailedLog') -f $log)
      }
    }
  }

  It 'keeps child diagnostics when the log directory is <Kind>' -TestCases @(
    @{Kind='missing'}, @{Kind='blocked'}
  ) {
    param($Kind)
    $parent = Join-Path $TestDrive $Kind
    $plan = [pscustomobject]@{ LogPath = (Join-Path $parent 'setup.log') }
    $runner = [pscustomobject]@{ StdErrTask = [pscustomobject]@{ Result = 'child setup error' } }
    if ($Kind -eq 'blocked') { [IO.File]::WriteAllText($parent, 'occupied') }
    $output = @(Add-WacTuiChildProcessOutputToLog -Plan $plan -Runner $runner 3>&1)
    if ($Kind -eq 'blocked') {
      ($output -join ' ') | Should -Match 'child setup error'
    } else {
      (Get-Content -LiteralPath $plan.LogPath -Encoding UTF8) | Should -Contain 'child setup error'
    }
  }

  It 'shows that WAC is already current on the final update screen' {
    $plan = [pscustomobject]@{ LogPath = (Join-Path $TestDrive 'current.log'); UsesRunAs = $false }
    $config = New-WacTuiConfig
    $config.Language = 'Ru'
    $config.Action = 'Update'
    $state = New-WacTuiInstallRenderState
    Set-Content -LiteralPath $plan.LogPath -Encoding UTF8 -Value '[10:01:02] [INFO] [phase=AlreadyCurrent] WAC уже актуальна (версия 3.0.0.6).'
    $null = New-WacTuiInstallStatusLines -Plan $plan -Config $config -ExitCode 0 -Completed:$true -RenderState $state
    (Get-WacTuiCompleteTitle $config 'Ru' $state.LastPhaseName) | Should -Be 'WAC уже актуальна'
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
