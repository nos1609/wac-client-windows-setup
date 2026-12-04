<#
Setup engine for Windows Admin Center on client Windows x64.

This bypasses the WAC Inno preflight that currently rejects client
Windows SKUs by extracting the signed installer payload and applying the
same practical machine configuration directly.

Run elevated:
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\wac-setup-engine.ps1
  pwsh.exe       -NoProfile -ExecutionPolicy Bypass -File .\wac-setup-engine.ps1
#>

[CmdletBinding(SupportsShouldProcess = $true)]
param(
  [string]$InstallerPath = "",
  [string]$InnoExtractPath = "",
  [string]$ExtractOut = "",
  [string]$InstallDir = "$env:ProgramFiles\WindowsAdminCenter",
  [string]$DataDir = "$env:ProgramData\WindowsAdminCenter",
  [int]$Port = 6600,
  [int]$ServicePortStart = 6601,
  [int]$ServicePortEnd = 6610,
  [string]$EndpointFqdn = $env:COMPUTERNAME,
  [string]$ServiceFqdn = "localhost",
  [string]$CertificateThumbprint = "",
  [string]$CertificateSubject = "WindowsAdminCenterSelfSigned",
  [ValidateSet("Automatic", "Manual", "Notification")]
  [string]$SoftwareUpdateMode = "Manual",
  [ValidateSet("Required", "Optional")]
  [string]$DiagnosticDataMode = "Required",
  [ValidateSet("LocalOnly", "LocalSubnet", "Any")]
  [string]$NetworkAccess = "LocalOnly",
  [ValidateSet("ConfigureTrustedHosts", "NotConfigureTrustedHosts")]
  [string]$TrustedHostsMode = "NotConfigureTrustedHosts",
  [ValidateSet("Enable", "Disable")]
  [string]$WinRmHttpsMode = "Disable",
  [switch]$TrustSelfSignedCertificate,
  [switch]$GenerateCertificate,
  [switch]$RenewCertificate,
  [switch]$ScheduledRenewal,
  [switch]$RefreshInstaller,
  [switch]$RequireSetupMarker,
  [switch]$SkipExtraction,
  [switch]$SkipPsRemoting,
  [switch]$KeepExistingData,
  [switch]$SkipArchitectureCheck,
  [switch]$Uninstall,
  [switch]$PurgeData,
  [ValidateSet("Auto", "Ru", "En")]
  [string]$Language = "Auto",
  [string]$LogPath = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
function Get-NativeProcessOutputEncoding {
  try {
    $oemCodePage = [Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage
    if ($oemCodePage -gt 0) {
      return [System.Text.Encoding]::GetEncoding($oemCodePage)
    }
  } catch {
  }

  return [Console]::OutputEncoding
}

$script:OriginalBoundParameters = @{}
foreach ($key in $PSBoundParameters.Keys) {
  $script:OriginalBoundParameters[$key] = $PSBoundParameters[$key]
}
$script:NativeProcessOutputEncoding = Get-NativeProcessOutputEncoding
try {
  [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
  $OutputEncoding = [Console]::OutputEncoding
} catch {
}

$script:ServiceName = "WindowsAdminCenter"
$script:AccountServiceName = "WindowsAdminCenterAccountManagement"
$script:UpdaterScheduledTaskName = "WindowsAdminCenterUpdater"
$script:UpdaterScheduledTaskSecurityDescriptor = "O:BAD:AI(A;;FR;;;SY)(A;;0x1200a9;;;NS)(A;ID;0x1f019f;;;BA)(A;ID;0x1f019f;;;SY)(A;ID;FA;;;BA)"
$script:AppId = "{13EF9EED-B613-4D2D-8B82-7E5B90BE4990}"
$script:InnoExtractVersion = "670"
$script:InnoExtractZipSha256 = "79B69B9B1FCD98F42CCD4B245EFDF6A03BCFB674BA6AF482F5A46891C9ED4D14"
$script:InnoExtractZipUrl = "https://github.com/UserUnknownFactor/innoextract_win/releases/download/670/innoextract670.zip"
$script:WingetDownloadTimeoutSeconds = 120
$script:PreviousTrustedHosts = $null
$script:Stamp = Get-Date -Format "yyyyMMdd-HHmmss"
if ([string]::IsNullOrWhiteSpace($LogPath)) {
  $script:DiagDir = "C:\WAC-Diag"
  $script:LogPath = Join-Path $script:DiagDir ("wac-setup-install-{0}.log" -f $script:Stamp)
} else {
  $script:LogPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($LogPath)
  $script:DiagDir = Split-Path -Parent $script:LogPath
}
$script:Language = if ($Language -eq "Auto") {
  if ([Globalization.CultureInfo]::CurrentUICulture.TwoLetterISOLanguageName -eq "ru") { "Ru" } else { "En" }
} else {
  $Language
}
function ConvertFrom-CodePoint {
  param([Parameter(ValueFromRemainingArguments = $true)][int[]]$CodePoint)
  return -join ($CodePoint | ForEach-Object { [char]$_ })
}

$script:Text = @{
  RunningInstaller = @{
    En = "Running WAC setup engine."
    Ru = "Запуск установочного движка WAC."
  }
  Complete = @{
    En = "Windows Admin Center setup completed."
    Ru = "Установка Windows Admin Center завершена."
  }
  Open = @{
    En = "Open"
    Ru = ConvertFrom-CodePoint 0x041E 0x0442 0x043A 0x0440 0x044B 0x0442 0x044C
  }
  OpenUrl = @{
    En = "Open: https://localhost:{0}"
    Ru = ConvertFrom-CodePoint 0x041E 0x0442 0x043A 0x0440 0x044B 0x0442 0x044C 0x3A 0x20 0x68 0x74 0x74 0x70 0x73 0x3A 0x2F 0x2F 0x6C 0x6F 0x63 0x61 0x6C 0x68 0x6F 0x73 0x74 0x3A 0x7B 0x30 0x7D
  }
  Log = @{
    En = "Log"
    Ru = ConvertFrom-CodePoint 0x041B 0x043E 0x0433
  }
  LogPath = @{
    En = "Log:  {0}"
    Ru = ConvertFrom-CodePoint 0x041B 0x043E 0x0433 0x3A 0x20 0x20 0x7B 0x30 0x7D
  }
  Failed = @{
    En = "FAILED"
    Ru = ConvertFrom-CodePoint 0x041E 0x0428 0x0418 0x0411 0x041A 0x0410
  }
  FailedLog = @{
    En = "FAILED. Log: {0}"
    Ru = ConvertFrom-CodePoint 0x041E 0x0428 0x0418 0x0411 0x041A 0x0410 0x2E 0x20 0x041B 0x043E 0x0433 0x3A 0x20 0x7B 0x30 0x7D
  }
  InnoExtractDllFailure = @{
    En = "innoextract failed to start: a required DLL is missing. Check tools\libbz2-1.dll."
    Ru = ConvertFrom-CodePoint 0x0069 0x006E 0x006E 0x006F 0x0065 0x0078 0x0074 0x0072 0x0061 0x0063 0x0074 0x0020 0x043D 0x0435 0x0020 0x0437 0x0430 0x043F 0x0443 0x0441 0x0442 0x0438 0x043B 0x0441 0x044F 0x003A 0x0020 0x043D 0x0435 0x0020 0x043D 0x0430 0x0439 0x0434 0x0435 0x043D 0x0430 0x0020 0x043D 0x0443 0x0436 0x043D 0x0430 0x044F 0x0020 0x0044 0x004C 0x004C 0x002E 0x0020 0x041F 0x0440 0x043E 0x0432 0x0435 0x0440 0x044C 0x0442 0x0435 0x0020 0x0074 0x006F 0x006F 0x006C 0x0073 0x005C 0x006C 0x0069 0x0062 0x0062 0x007A 0x0032 0x002D 0x0031 0x002E 0x0064 0x006C 0x006C 0x002E
  }
  ElevationCancelled = @{
    En = "Administrator approval was cancelled."
    Ru = "Запрос прав администратора отменён."
  }
  ElevationFailed = @{
    En = "Could not start setup with administrator rights: {0}"
    Ru = "Не удалось запустить установку с правами администратора: {0}"
  }
  RequestingAdmin = @{
    En = "Requesting administrator privileges. UAC will open an elevated PowerShell window."
    Ru = ConvertFrom-CodePoint 0x0417 0x0430 0x043F 0x0440 0x0430 0x0448 0x0438 0x0432 0x0430 0x044E 0x0020 0x043F 0x0440 0x0430 0x0432 0x0430 0x0020 0x0430 0x0434 0x043C 0x0438 0x043D 0x0438 0x0441 0x0442 0x0440 0x0430 0x0442 0x043E 0x0440 0x0430 0x002E 0x0020 0x0055 0x0041 0x0043 0x0020 0x043E 0x0442 0x043A 0x0440 0x043E 0x0435 0x0442 0x0020 0x043F 0x043E 0x0432 0x044B 0x0448 0x0435 0x043D 0x043D 0x043E 0x0435 0x0020 0x043E 0x043A 0x043D 0x043E 0x0020 0x0050 0x006F 0x0077 0x0065 0x0072 0x0053 0x0068 0x0065 0x006C 0x006C 0x002E
  }
  FreshDownloadFailed = @{
    En = "A fresh Microsoft installer could not be downloaded."
    Ru = "Не удалось загрузить актуальный установщик Microsoft."
  }
  FreshDirectoryRequired = @{
    En = "Refresh requires a new extraction directory."
    Ru = "Для обновления требуется новый каталог распаковки."
  }
  InstallerMissing = @{
    En = "Windows Admin Center installer was not found locally and download failed. Pass -InstallerPath."
    Ru = "Не удалось найти или загрузить установщик Windows Admin Center. Укажите -InstallerPath."
  }
  UnexpectedSigner = @{
    En = "Installer signature is valid, but the signer is not Microsoft Corporation."
    Ru = "Установщик подписан другим издателем. Требуется подпись Microsoft Corporation."
  }
  ExtractorMissing = @{
    En = "innoextract.exe not found locally and download failed. Put it next to this script or pass -InnoExtractPath."
    Ru = "Не удалось найти или загрузить innoextract.exe. Поместите его рядом со скриптом или укажите -InnoExtractPath."
  }
  UnknownGatewayVersion = @{
    En = "Cannot determine the WAC gateway version in {0}. Update stopped."
    Ru = "Не удалось определить версию шлюза WAC в файле {0}. Обновление остановлено."
  }
  OlderGatewayVersion = @{
    En = "The WAC package ({0}) is older than the installed gateway ({1}). Update stopped."
    Ru = "Версия WAC в пакете ({0}) старее установленной ({1}). Обновление остановлено."
  }
  MissingGatewayService = @{
    En = "Update requires the registered WindowsAdminCenter service. After an interrupted update, choose Reinstall / repair in the wizard or run the setup engine with -KeepExistingData."
    Ru = "Для обновления требуется зарегистрированная служба WindowsAdminCenter. После прерванного обновления выберите в мастере «Переустановить / восстановить» или запустите движок с параметром -KeepExistingData."
  }
  MissingUpdateMarker = @{
    En = "Update requires the existing WAC setup marker."
    Ru = "Для обновления требуется маркер установленного WAC."
  }
  UninstallComplete = @{
    En = "Windows Admin Center uninstall completed."
    Ru = "Удаление Windows Admin Center завершено."
  }
}

function Get-Text {
  param(
    [Parameter(Mandatory = $true)][string]$Key,
    [ValidateSet("Ru", "En")][string]$Lang = $script:Language
  )
  $entry = $script:Text[$Key]
  if ($entry -and $entry[$Lang]) { return $entry[$Lang] }
  if ($entry -and $entry["En"]) { return $entry["En"] }
  return $Key
}

function Add-LogContent {
  param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Value)

  $encoding = [System.Text.UTF8Encoding]::new($false)
  $lastError = $null
  for ($attempt = 0; $attempt -lt 30; $attempt++) {
    try {
      $stream = [System.IO.File]::Open($script:LogPath, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
      try {
        $writer = New-Object System.IO.StreamWriter($stream, $encoding)
        try {
          $writer.WriteLine($Value)
        } finally {
          $writer.Dispose()
        }
      } finally {
        $stream.Dispose()
      }
      return
    } catch {
      $lastError = $_.Exception
      Start-Sleep -Milliseconds 100
    }
  }

  if ($lastError) { throw $lastError }
}

function Write-UserText {
  param(
    [Parameter(Mandatory = $true)][string]$Key,
    [object[]]$FormatArgs = @()
  )

  $line = Get-Text $Key
  if ($FormatArgs.Count -gt 0) {
    $line = $line -f $FormatArgs
  }
  Write-Host $line
  Add-LogContent -Value ("[{0}] [USER] {1}" -f (Get-Date -Format "HH:mm:ss"), $line)
}

$script:RussianLogMessages = @{
  'Could not remove temporary update directory {0}: {1}' = 'Не удалось удалить временный каталог обновления {0}: {1}'
  'WAC is already up to date (version {0}).' = 'WAC уже актуальна (версия {0}).'
  'Updating WAC from {0} to {1}.' = 'Обновление WAC с версии {0} до {1}.'
  'Setup failed: {0}' = 'Ошибка установки: {0}'
  'Looking for a signed local WAC installer' = 'Поиск и проверка подписи локального установщика WAC'
  'RUN: {0} {1}' = 'Команда: {0} {1}'
  'TIMEOUT {0}: exceeded {1} seconds' = 'Превышено время ожидания {0} ({1} с)'
  'EXIT {0}: {1}' = 'Код выхода {0}: {1}'
  'Ignoring cached Windows Admin Center installer that could not be validated: {0}' = 'Не удалось проверить установщик WAC в кэше: {0}'
  'Ignoring cached Windows Admin Center installer with invalid signature: {0} ({1})' = 'У установщика WAC в кэше недействительная подпись: {0} ({1})'
  'Ignoring cached Windows Admin Center installer with unexpected signer: {0}' = 'Установщик WAC в кэше подписан другим издателем: {0}'
  'Using cached Windows Admin Center installer: {0}' = 'Используется установщик WAC из кэша: {0}'
  'winget.exe not found; skipping winget download' = 'winget.exe не найден. Загрузка через winget пропущена'
  'Downloading Windows Admin Center installer with winget' = 'Загрузка установщика WAC через winget'
  'winget download failed with exit code {0}; falling back to cached installer or aka.ms' = 'winget вернул код {0}. Поиск установщика в кэше или на aka.ms'
  'Using cached Windows Admin Center installer after winget failure' = 'После ошибки winget используется установщик WAC из кэша'
  'winget download completed but Windows Admin Center installer was not found; falling back to aka.ms' = 'После загрузки через winget установщик WAC не найден. Загрузка с aka.ms'
  'Downloaded installer with winget: {0}' = 'Установщик загружен через winget: {0}'
  'Downloading Windows Admin Center installer from https://aka.ms/WACDownload' = 'Загрузка установщика WAC с https://aka.ms/WACDownload'
  'aka.ms download failed: {0}' = 'Не удалось загрузить установщик с aka.ms: {0}'
  'Downloaded installer from aka.ms: {0}' = 'Установщик загружен с aka.ms: {0}'
  'aka.ms download finished but installer file was not found' = 'Загрузка с aka.ms завершена, но файл установщика не найден'
  'Downloading innoextract from {0}' = 'Загрузка innoextract с {0}'
  'innoextract official zip download failed: {0}' = 'Не удалось загрузить официальный архив innoextract: {0}'
  'Downloaded and expanded innoextract official zip: {0}' = 'Официальный архив innoextract загружен и распакован: {0}'
  'innoextract official zip expanded but innoextract.exe was not found' = 'В распакованном архиве отсутствует innoextract.exe'
  'OS: {0}; Version={1}; Build={2}; Arch={3}; ProductType={4}; SKU={5}' = 'ОС: {0}, версия {1}, сборка {2}, архитектура {3}, тип продукта {4}, SKU {5}'
  'Stopping service {0}' = 'Остановка службы {0}'
  'Certificate selected: Thumbprint={0} Subject={1}' = 'Выбран сертификат: отпечаток {0}, субъект {1}'
  'Certificate DNS names: {0}' = 'DNS-имена сертификата: {0}'
  'Using supplied certificate thumbprint {0}' = 'Используется заданный сертификат с отпечатком {0}'
  'Reusing self-signed certificate {0}' = 'Используется существующий самоподписанный сертификат {0}'
  'Existing certificate {0} does not cover required WAC names; creating a new one' = 'Сертификат {0} не покрывает нужные имена WAC. Будет создан новый сертификат'
  'Creating self-signed certificate for {0}' = 'Создание самоподписанного сертификата для {0}'
  'Certificate already trusted in LocalMachine Root: {0}' = 'Сертификат уже есть в доверенных корневых сертификатах компьютера: {0}'
  'Trusting certificate in LocalMachine Root: {0}' = 'Добавление сертификата в доверенные корневые сертификаты компьютера: {0}'
  'Granting NETWORK SERVICE access to certificate private key' = 'Выдача NETWORK SERVICE доступа к закрытому ключу сертификата'
  'Could not resolve certificate private key via .NET API: {0}' = 'Не удалось найти закрытый ключ через .NET API: {0}'
  'Could not resolve certificate private key file from certificate APIs or certutil output.' = 'Не удалось найти файл закрытого ключа через API сертификатов или certutil'
  'No certificate private key ACL was changed; HTTPS may fail with Schannel 0x8009030D.' = 'Права на закрытый ключ не изменены. Возможна ошибка HTTPS Schannel 0x8009030D'
  'Configuring appsettings.json' = 'Запись appsettings.json'
  'Registering HTTP.SYS for port {0}' = 'Регистрация HTTP.SYS для порта {0}'
  'Registering firewall rules' = 'Регистрация правил брандмауэра'
  'NetworkAccess=LocalOnly; skipping inbound Windows Admin Center firewall rules' = 'Выбран локальный доступ. Входящие правила брандмауэра WAC пропущены'
  'NetworkAccess={0} RemoteAddress={1}' = 'Сетевой доступ: {0}, удалённый адрес: {1}'
  'Leaving WinRM TrustedHosts unchanged' = 'Список WinRM TrustedHosts сохранён без изменений'
  'WinRM TrustedHosts is controlled by policy; leaving it unchanged' = 'Список WinRM TrustedHosts задан политикой. Значение сохранено'
  'Configuring WinRM TrustedHosts=*' = 'Настройка WinRM TrustedHosts=*'
  'Could not read WinRM TrustedHosts: {0}' = 'Не удалось прочитать WinRM TrustedHosts: {0}'
  'TrustedHosts backup is not available; leaving current value unchanged' = 'Резервная копия TrustedHosts недоступна. Текущее значение сохранено'
  'TrustedHosts changed after setup; leaving current value unchanged' = 'TrustedHosts изменён после установки. Текущее значение сохранено'
  'Restoring WinRM TrustedHosts to previous value' = 'Восстановление прежнего значения WinRM TrustedHosts'
  'WinRM over HTTPS disabled in WAC configuration; existing WinRM HTTPS listeners are left unchanged' = 'WinRM через HTTPS отключён в WAC. Существующие обработчики WinRM HTTPS сохранены'
  'Configuring WinRM HTTPS listener on port 5986' = 'Настройка обработчика WinRM HTTPS на порту 5986'
  'Registering services' = 'Регистрация служб'
  'Unregistering Windows Admin Center updater scheduled task' = 'Удаление задачи обновления Windows Admin Center'
  'WindowsAdminCenterUpdater.exe not found; skipping updater scheduled task' = 'WindowsAdminCenterUpdater.exe не найден. Регистрация задачи обновления пропущена'
  'Copying Windows Admin Center updater files' = 'Копирование файлов обновления Windows Admin Center'
  'WindowsAdminCenterUpdater.exe not found in updater data directory; skipping scheduled task' = 'В каталоге данных Updater нет WindowsAdminCenterUpdater.exe. Регистрация задачи пропущена'
  'Registering Windows Admin Center updater scheduled task' = 'Регистрация задачи обновления Windows Admin Center'
  'efbundle.exe not found; skipping database initialization' = 'efbundle.exe не найден. Инициализация базы данных пропущена'
  'Initializing WAC database' = 'Инициализация базы данных WAC'
  'Wrote setup marker: {0}' = 'Маркер установки записан: {0}'
  'TCP port {0} is listening' = 'TCP-порт {0} принимает подключения'
  'Service is running but TCP port {0} did not accept a local connection yet' = 'Служба работает, но TCP-порт {0} пока не принял локальное подключение'
  'Removing Windows Admin Center firewall rules' = 'Удаление правил брандмауэра Windows Admin Center'
  'Uninstalling Windows Admin Center' = 'Удаление Windows Admin Center'
  'Removing install directory: {0}' = 'Удаление каталога установки: {0}'
  'Removing WAC data directory: {0}' = 'Удаление каталога данных WAC: {0}'
  'Keeping WAC data directory: {0}' = 'Сохранение каталога данных WAC: {0}'
  'InstallDir={0}' = 'Каталог установки: {0}'
  'DataDir={0}' = 'Каталог данных: {0}'
  'Port={0} PurgeData={1}' = 'Порт: {0}, удаление данных: {1}'
  'InstallerPath={0}' = 'Установщик: {0}'
  'ExtractOut={0}' = 'Каталог распаковки: {0}'
  'Port={0} ServicePortRange={1}-{2} EndpointFqdn={3} ServiceFqdn={4}' = 'Порт шлюза: {0}, служебные порты: {1}–{2}, имя шлюза: {3}, имя службы: {4}'
  'SoftwareUpdateMode={0} DiagnosticDataMode={1} NetworkAccess={2} TrustedHostsMode={3} WinRmHttpsMode={4}' = 'Режим обновлений: {0}, диагностика: {1}, сетевой доступ: {2}, TrustedHosts: {3}, WinRM HTTPS: {4}'
  'Language={0}' = 'Язык журнала: {0}'
  'Installer signature status: {0}' = 'Состояние подписи установщика: {0}'
  'Installer signature signer: {0}' = 'Издатель установщика: {0}'
  'Extracting installer payload with {0}' = 'Распаковка установщика с помощью {0}'
  'Stopping/removing previous WAC services and bindings' = 'Остановка и удаление прежних служб и привязок WAC'
  'Copying files' = 'Копирование файлов'
  'Enabling PowerShell remoting' = 'Включение удалённого взаимодействия PowerShell'
  'Skipping TrustedHosts configuration because PowerShell Remoting step is disabled' = 'Настройка TrustedHosts пропущена: удалённое взаимодействие PowerShell отключено'
  'Skipping WinRM HTTPS listener because PowerShell Remoting step is disabled' = 'Настройка обработчика WinRM HTTPS пропущена: удалённое взаимодействие PowerShell отключено'
  'Starting WindowsAdminCenter service' = 'Запуск службы WindowsAdminCenter'
  'Service status: {0}' = 'Состояние службы: {0}'
  'Renewed WAC certificate, expires {0:o}' = 'Сертификат WAC обновлён. Действует до {0:o}'
}

function Write-Log {
  param(
    [Parameter(Mandatory = $true)][string]$Message,
    [ValidateSet("INFO", "WARN", "ERROR", "STEP")][string]$Level = "INFO",
    [object[]]$FormatArgs = @(),
    [string]$Phase = ""
  )
  if ($script:Language -eq "Ru" -and $script:RussianLogMessages.ContainsKey($Message)) {
    $Message = $script:RussianLogMessages[$Message]
  }
  if ($FormatArgs.Count) { $Message = $Message -f $FormatArgs }
  if ($Phase) { $Message = "[phase=$Phase] $Message" }
  $line = "[{0}] [{1}] {2}" -f (Get-Date -Format "HH:mm:ss"), $Level, $Message
  Write-Host $line
  Add-LogContent -Value $line
}

function Test-Admin {
  $id = [Security.Principal.WindowsIdentity]::GetCurrent()
  $principal = New-Object Security.Principal.WindowsPrincipal($id)
  return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Join-CommandArgument {
  param([Parameter(Mandatory = $true)][string]$Value)
  if ($Value -notmatch '[\s"]') { return $Value }
  return '"' + ($Value -replace '\\(?=")', '$0' -replace '"', '\"') + '"'
}

function Get-ElevationArgumentString {
  $items = New-Object System.Collections.Generic.List[string]
  $baseArgs = @("-NoLogo", "-NoProfile")
  $baseArgs += @("-ExecutionPolicy", "Bypass", "-File", $PSCommandPath, "-LogPath", $script:LogPath)
  foreach ($item in $baseArgs) {
    [void]$items.Add((Join-CommandArgument $item))
  }

  foreach ($key in $script:OriginalBoundParameters.Keys) {
    if ($key -in "WhatIf", "LogPath") { continue }
    $value = $script:OriginalBoundParameters[$key]
    if ($value -is [System.Management.Automation.SwitchParameter]) {
      if ($value.IsPresent) { [void]$items.Add("-$key") }
      continue
    }
    if ($null -ne $value -and "$value" -ne "") {
      [void]$items.Add("-$key")
      [void]$items.Add((Join-CommandArgument ([string]$value)))
    }
  }
  return ($items -join " ")
}

function Start-WacElevatedProcess {
  $hostExe = if ($PSVersionTable.PSEdition -eq "Core") { "pwsh.exe" } else { "powershell.exe" }
  $startInfo = [Diagnostics.ProcessStartInfo]::new()
  $startInfo.FileName = Join-Path $PSHOME $hostExe
  $startInfo.Arguments = Get-ElevationArgumentString
  $startInfo.UseShellExecute = $true
  $startInfo.Verb = "runas"
  return [Diagnostics.Process]::Start($startInfo)
}

function Invoke-SelfElevated {
  Write-Host (Get-Text "RequestingAdmin")
  try {
    $child = Start-WacElevatedProcess
  } catch {
    $reason = $_.Exception.GetBaseException()
    $cancelled = $reason -is [ComponentModel.Win32Exception] -and $reason.NativeErrorCode -eq 1223
    $message = if ($cancelled) { Get-Text "ElevationCancelled" } else { (Get-Text "ElevationFailed") -f $reason.Message }
    Write-Warning $message
    try {
      if ($script:DiagDir) { [void][IO.Directory]::CreateDirectory($script:DiagDir) }
      Add-LogContent -Value ("[{0}] [ERROR] {1}" -f (Get-Date -Format "HH:mm:ss"), $message)
    } catch {
      Write-Warning $_.Exception.Message
    }
    if ($cancelled) { return 1223 }
    return 1
  }
  try {
    $child.WaitForExit()
    if ($child.ExitCode -ne 0) {
      Write-Warning ((Get-Text "FailedLog") -f $script:LogPath)
    } else {
      Write-Host ((Get-Text "LogPath") -f $script:LogPath)
    }
    return $child.ExitCode
  } finally { $child.Dispose() }
}

if (($GenerateCertificate -and $CertificateThumbprint) -or (($RenewCertificate -or $ScheduledRenewal) -and ($Uninstall -or $GenerateCertificate -or $CertificateThumbprint -or $RefreshInstaller))) {
  throw 'Conflicting certificate, uninstall, or upgrade options.'
}
if ($WhatIfPreference) {
  Write-Host 'Preview only. No WAC installation or maintenance operations will run.'
  return
}
if (-not (Test-Admin)) { exit (Invoke-SelfElevated) }
New-Item -ItemType Directory -Path $script:DiagDir -Force | Out-Null

function Assert-Admin {
  if (-not (Test-Admin)) { throw "Run from an elevated PowerShell session." }
}

function Invoke-LoggedProcess {
  param(
    [Parameter(Mandatory = $true)][string]$FilePath,
    [string[]]$ArgumentList = @(),
    [string]$WorkingDirectory = "",
    [int]$TimeoutSeconds = 0,
    [bool]$LogOutputOnSuccess = $true
  )

  Write-Log "RUN: {0} {1}" -FormatArgs @($FilePath, ($ArgumentList -join " "))
  $previousLocation = Get-Location
  try {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FilePath
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = $script:NativeProcessOutputEncoding
    $psi.StandardErrorEncoding = $script:NativeProcessOutputEncoding
    if (-not [string]::IsNullOrWhiteSpace($WorkingDirectory)) {
      $psi.WorkingDirectory = $WorkingDirectory
    }
    $psi.Arguments = (($ArgumentList | ForEach-Object {
      if ($_ -match '[\s"]') {
        '"' + ($_ -replace '"', '\"') + '"'
      } else {
        $_
      }
    }) -join " ")

    $process = [System.Diagnostics.Process]::Start($psi)
    $stdoutTask = $process.StandardOutput.ReadToEndAsync()
    $stderrTask = $process.StandardError.ReadToEndAsync()
    $completed = if ($TimeoutSeconds -gt 0) {
      $process.WaitForExit($TimeoutSeconds * 1000)
    } else {
      $process.WaitForExit()
      $true
    }

    if (-not $completed) {
      try { $process.Kill() } catch {}
      Write-Log "TIMEOUT {0}: exceeded {1} seconds" "WARN" -FormatArgs @($FilePath, $TimeoutSeconds)
      return [pscustomobject]@{ ExitCode = -1; StdOut = ""; StdErr = "Timed out after $TimeoutSeconds seconds."; TimedOut = $true }
    }

    $stdout = $stdoutTask.Result
    $stderr = $stderrTask.Result
    if ($stdout -and ($LogOutputOnSuccess -or $process.ExitCode -ne 0)) { Add-LogContent -Value $stdout }
    if ($stderr -and ($LogOutputOnSuccess -or $process.ExitCode -ne 0)) { Add-LogContent -Value $stderr }
    Write-Log "EXIT {0}: {1}" -FormatArgs @($FilePath, $process.ExitCode)
    return [pscustomobject]@{ ExitCode = $process.ExitCode; StdOut = $stdout; StdErr = $stderr; TimedOut = $false }
  } finally {
    Set-Location -LiteralPath $previousLocation.Path
  }
}

function Get-DefaultInstallerPath {
  $searchRoots = @($PSScriptRoot)
  foreach ($root in $searchRoots) {
    if (-not (Test-Path -LiteralPath $root)) { continue }
    $candidate = Get-ChildItem -LiteralPath $root -File -Filter "WindowsAdminCenter*.exe" -ErrorAction SilentlyContinue |
      Sort-Object LastWriteTime -Descending |
      Select-Object -First 1
    if ($candidate) { return $candidate.FullName }
  }

  return ""
}

function Get-InstallerDownloadDirectory {
  return (Join-Path $env:ProgramData "WACSetup\downloads")
}

function Find-WacInstallerInDirectory {
  param([Parameter(Mandatory = $true)][string]$Path)

  $installer = Find-WacInstallersInDirectory -Path $Path | Select-Object -First 1
  if ($installer) { return $installer }
  return ""
}

function Find-WacInstallersInDirectory {
  param([Parameter(Mandatory = $true)][string]$Path)

  if (-not (Test-Path -LiteralPath $Path)) { return "" }

  $candidates = Get-ChildItem -LiteralPath $Path -Recurse -File -Filter "*.exe" -ErrorAction SilentlyContinue |
    Where-Object {
      $_.Name -match "WindowsAdminCenter|Windows Admin Center|WAC" -or
      $_.VersionInfo.ProductName -match "Windows Admin Center"
    } |
    Sort-Object LastWriteTime -Descending

  return @($candidates | ForEach-Object { $_.FullName })
}

function Test-WacInstallerAuthenticode {
  param([Parameter(Mandatory = $true)][string]$Path)

  try {
    $sig = Get-AuthenticodeSignature -LiteralPath $Path -ErrorAction Stop
  } catch {
    Write-Log "Ignoring cached Windows Admin Center installer that could not be validated: {0}" "WARN" -FormatArgs @($Path)
    return $false
  }

  if ($sig.Status -ne "Valid") {
    Write-Log "Ignoring cached Windows Admin Center installer with invalid signature: {0} ({1})" "WARN" -FormatArgs @($Path, $sig.Status)
    return $false
  }
  if ($null -eq $sig.SignerCertificate -or $sig.SignerCertificate.Subject -notmatch "(^|,\s*)O=Microsoft Corporation(,|$)") {
    Write-Log "Ignoring cached Windows Admin Center installer with unexpected signer: {0}" "WARN" -FormatArgs @($Path)
    return $false
  }

  return $true
}

function Get-CachedWacInstaller {
  $downloadDir = Get-InstallerDownloadDirectory
  $candidates = Find-WacInstallersInDirectory -Path $downloadDir

  foreach ($installer in @($candidates)) {
    if ([string]::IsNullOrWhiteSpace($installer)) { continue }
    if (Test-WacInstallerAuthenticode -Path $installer) {
      Write-Log "Using cached Windows Admin Center installer: {0}" -FormatArgs @($installer)
      return $installer
    }
  }

  return ""
}

function Save-WacInstallerFromWinget {
  $winget = Get-Command "winget.exe" -ErrorAction SilentlyContinue
  if (-not $winget) {
    Write-Log "winget.exe not found; skipping winget download" "WARN"
    return ""
  }

  $downloadDir = Get-InstallerDownloadDirectory
  New-Item -ItemType Directory -Path $downloadDir -Force | Out-Null

  Write-Log "Downloading Windows Admin Center installer with winget" "STEP"
  $arguments = @(
    "download",
    "--id", "Microsoft.WindowsAdminCenter",
    "--exact",
    "--source", "winget",
    "--architecture", "x64",
    "--download-directory", $downloadDir,
    "--accept-package-agreements",
    "--accept-source-agreements",
    "--disable-interactivity"
  )

  $result = Invoke-LoggedProcess -FilePath $winget.Source -ArgumentList $arguments -TimeoutSeconds $script:WingetDownloadTimeoutSeconds -LogOutputOnSuccess:$false
  if ($result.ExitCode -ne 0) {
    Write-Log "winget download failed with exit code {0}; falling back to cached installer or aka.ms" "WARN" -FormatArgs @($result.ExitCode)
    $cachedInstaller = Get-CachedWacInstaller
    if (-not [string]::IsNullOrWhiteSpace($cachedInstaller)) {
      Write-Log "Using cached Windows Admin Center installer after winget failure"
      return $cachedInstaller
    }
    return ""
  }

  $installer = Find-WacInstallerInDirectory -Path $downloadDir
  if ([string]::IsNullOrWhiteSpace($installer)) {
    Write-Log "winget download completed but Windows Admin Center installer was not found; falling back to aka.ms" "WARN"
    return ""
  }

  Write-Log "Downloaded installer with winget: {0}" -FormatArgs @($installer)
  return $installer
}

function Save-WacInstallerFromAkaMs {
  param([string]$DownloadDir = (Get-InstallerDownloadDirectory))
  New-Item -ItemType Directory -Path $downloadDir -Force | Out-Null

  $target = Join-Path $downloadDir "WindowsAdminCenter.exe"
  Write-Log "Downloading Windows Admin Center installer from https://aka.ms/WACDownload" "STEP"

  try {
    if (Get-Command "Start-BitsTransfer" -ErrorAction SilentlyContinue) {
      Start-BitsTransfer -Source "https://aka.ms/WACDownload" -Destination $target -ErrorAction Stop
    } else {
      Invoke-WebRequest -Uri "https://aka.ms/WACDownload" -OutFile $target -UseBasicParsing -ErrorAction Stop
    }
  } catch {
    Write-Log "aka.ms download failed: {0}" "WARN" -FormatArgs @($_.Exception.Message)
    return ""
  }

  if (Test-Path -LiteralPath $target) {
    Write-Log "Downloaded installer from aka.ms: {0}" -FormatArgs @($target)
    return $target
  }

  Write-Log "aka.ms download finished but installer file was not found" "WARN"
  return ""
}

function Get-DefaultInnoExtractPath {
  $cmd = Get-Command innoextract.exe -ErrorAction SilentlyContinue
  if ($cmd) { return $cmd.Source }

  $candidates = @(
    (Join-Path $PSScriptRoot "innoextract670\innoextract.exe"),
    (Join-Path $PSScriptRoot "tools\innoextract.exe"),
    (Join-Path $PSScriptRoot "innoextract.exe")
  )
  foreach ($candidate in $candidates) {
    $resolved = Resolve-Path -LiteralPath $candidate -ErrorAction SilentlyContinue
    if ($resolved) { return $resolved.Path }
  }
  return ""
}

function Get-InnoExtractDownloadDirectory {
  return (Join-Path $env:ProgramData ("WACSetup\tools\innoextract-{0}" -f $script:InnoExtractVersion))
}

function Find-InnoExtractInDirectory {
  param([Parameter(Mandatory = $true)][string]$Path)

  if (-not (Test-Path -LiteralPath $Path)) { return "" }
  $candidate = Get-ChildItem -LiteralPath $Path -Recurse -File -Filter "innoextract.exe" -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending |
    Select-Object -First 1
  if ($candidate) { return $candidate.FullName }
  return ""
}

function Expand-InnoExtractZip {
  param(
    [Parameter(Mandatory = $true)][string]$ZipPath,
    [Parameter(Mandatory = $true)][string]$DestinationPath
  )

  if (Test-Path -LiteralPath $DestinationPath) {
    Remove-Item -LiteralPath $DestinationPath -Recurse -Force
  }
  New-Item -ItemType Directory -Path $DestinationPath -Force | Out-Null
  Expand-Archive -LiteralPath $ZipPath -DestinationPath $DestinationPath -Force
  return (Find-InnoExtractInDirectory -Path $DestinationPath)
}

function Save-InnoExtractFromOfficialZip {
  $downloadDir = Get-InnoExtractDownloadDirectory
  New-Item -ItemType Directory -Path $downloadDir -Force | Out-Null

  $zipPath = Join-Path $downloadDir ("innoextract-{0}.zip" -f $script:InnoExtractVersion)
  Write-Log "Downloading innoextract from {0}" "STEP" -FormatArgs @($script:InnoExtractZipUrl)
  try {
    Invoke-WebRequest -Uri $script:InnoExtractZipUrl -OutFile $zipPath -UseBasicParsing -ErrorAction Stop
  } catch {
    Write-Log "innoextract official zip download failed: {0}" "WARN" -FormatArgs @($_.Exception.Message)
    return ""
  }

  $hash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash
  if ($hash -ne $script:InnoExtractZipSha256) {
    throw "innoextract zip SHA256 mismatch. Expected $script:InnoExtractZipSha256, got $hash."
  }

  $expanded = Expand-InnoExtractZip -ZipPath $zipPath -DestinationPath (Join-Path $downloadDir "expanded-official")
  if ($expanded) {
    Write-Log "Downloaded and expanded innoextract official zip: {0}" -FormatArgs @($expanded)
    return $expanded
  }

  Write-Log "innoextract official zip expanded but innoextract.exe was not found" "WARN"
  return ""
}

function Save-InnoExtract {
  return (Save-InnoExtractFromOfficialZip)
}

function Test-TargetArchitecture {
  if ($SkipArchitectureCheck -or $env:WAC_SKIP_ARCHITECTURE_CHECK -eq "1") { return }

  $os = Get-CimInstance Win32_OperatingSystem
  $arch = $os.OSArchitecture
  Write-Log "OS: {0}; Version={1}; Build={2}; Arch={3}; ProductType={4}; SKU={5}" -FormatArgs @($os.Caption, $os.Version, $os.BuildNumber, $arch, $os.ProductType, $os.OperatingSystemSKU)

  if ($arch -notmatch "64" -or $env:PROCESSOR_ARCHITECTURE -eq "ARM64") {
    throw "This script is intentionally scoped to Windows x64. Current OSArchitecture=$arch PROCESSOR_ARCHITECTURE=$env:PROCESSOR_ARCHITECTURE."
  }
}

function Set-JsonValue {
  param(
    [Parameter(Mandatory = $true)]$Object,
    [Parameter(Mandatory = $true)][object[]]$Path,
    [Parameter(Mandatory = $true)]$Value
  )

  $node = $Object
  for ($i = 0; $i -lt ($Path.Count - 1); $i++) {
    $key = $Path[$i]
    if ($key -is [int]) {
      $node = $node[$key]
    } else {
      if (-not ($node.PSObject.Properties.Name -contains $key)) {
        $node | Add-Member -NotePropertyName $key -NotePropertyValue ([pscustomobject]@{})
      }
      $node = $node.$key
    }
  }

  $leaf = $Path[$Path.Count - 1]
  if ($leaf -is [int]) {
    $node[$leaf] = $Value
  } elseif ($node.PSObject.Properties.Name -contains $leaf) {
    $node.$leaf = $Value
  } else {
    $node | Add-Member -NotePropertyName $leaf -NotePropertyValue $Value
  }
}

function Read-WacAppSettingsJson {
  param([Parameter(Mandatory = $true)][string]$AppSettingsPath)

  try {
    return (Get-Content -LiteralPath $AppSettingsPath -Encoding UTF8 -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop)
  } catch {
    throw "WAC appsettings.json is missing or invalid. Payload extraction may be incomplete or corrupt: $AppSettingsPath. $($_.Exception.Message)"
  }
}

function Get-InstallerProductVersion {
  param([Parameter(Mandatory = $true)][string]$Path)

  $version = (Get-Item -LiteralPath $Path -ErrorAction Stop).VersionInfo.ProductVersion
  if ([string]::IsNullOrWhiteSpace($version)) { return "" }
  return $version.Trim()
}

function Get-WacGatewayFileVersion {
  param([Parameter(Mandatory = $true)][string]$Path)

  # Compare the fixed numeric version of the same executable on both sides.
  $unknown = (Get-Text 'UnknownGatewayVersion') -f $Path
  try {
    $info = [Diagnostics.FileVersionInfo]::GetVersionInfo($Path)
  } catch {
    throw ("{0} {1}" -f $unknown, $_.Exception.Message)
  }
  if ([string]::IsNullOrWhiteSpace($info.FileVersion)) { throw $unknown }
  $version = [version]::new($info.FileMajorPart, $info.FileMinorPart, $info.FileBuildPart, $info.FilePrivatePart)
  if ($version -eq [version]'0.0.0.0') { throw $unknown }
  return $version
}

function Test-WacUpdateRequired {
  param(
    [Parameter(Mandatory = $true)][string]$InstalledGateway,
    [Parameter(Mandatory = $true)][string]$PackageGateway
  )

  $installed = Get-WacGatewayFileVersion $InstalledGateway
  $candidate = Get-WacGatewayFileVersion $PackageGateway
  if ($candidate -lt $installed) { throw ((Get-Text 'OlderGatewayVersion') -f $candidate, $installed) }
  if ($candidate -eq $installed) {
    Write-Log 'WAC is already up to date (version {0}).' -FormatArgs @($installed) -Phase 'AlreadyCurrent'
    return $false
  }
  Write-Log 'Updating WAC from {0} to {1}.' -FormatArgs @($installed, $candidate)
  return $true
}

function Test-WacAdministrationTemplate {
  param([Parameter(Mandatory = $true)]$Template)
  $wac = $Template.WindowsAdminCenter
  $services = @($wac.Services)
  return ($services.Count -eq 2 -and $services[0].Name -eq 'WinREST' -and $services[1].Name -eq 'WinStream' -and
    -not $wac.PSObject.Properties['EnterpriseService'])
}

function Resolve-WacAdministrationTemplate {
  param([string]$PayloadApp)
  $config = Join-Path $PayloadApp 'Service\appsettings.json'
  if (Test-WacAdministrationTemplate (Read-WacAppSettingsJson $config)) { return $config }
  if ($SkipExtraction) { throw 'Offline payload must contain the Administration Mode appsettings.json.' }
  # In the combined installer, two conditional entries target the same path.
  $scratch = Join-Path $ExtractOut ('config-' + [guid]::NewGuid().ToString('N'))
  $result = Invoke-LoggedProcess -FilePath $InnoExtractPath -ArgumentList @(
    '--silent','--collisions','rename','--include','app\Service\appsettings.json','--output-dir',$scratch,$InstallerPath
  )
  if ($result.ExitCode -ne 0) { throw 'Could not extract the Administration Mode configuration variants.' }
  $variants = Join-Path $scratch 'app\Service'
  if (-not (Test-Path -LiteralPath $variants -PathType Container)) {
    throw 'No Administration Mode configuration variants were extracted. Check the Windows innoextract include filter.'
  }
  $matchesAdmin = @(Get-ChildItem -LiteralPath $variants -File -Filter 'appsettings.json*' |
    Where-Object { Test-WacAdministrationTemplate (Read-WacAppSettingsJson $_.FullName) })
  if ($matchesAdmin.Count -ne 1) { throw 'Cannot identify a unique Administration Mode configuration.' }
  return $matchesAdmin[0].FullName
}

function Get-WacAppSettingsNuGetVersion {
  param(
    [Parameter(Mandatory = $true)]$AppSettings,
    [Parameter(Mandatory = $true)][string]$Fallback
  )

  $value = $null
  if ($AppSettings.PSObject.Properties.Name -contains "WindowsAdminCenter") {
    $wac = $AppSettings.WindowsAdminCenter
    if ($wac -and $wac.PSObject.Properties.Name -contains "System") {
      $system = $wac.System
      if ($system -and $system.PSObject.Properties.Name -contains "NuGetVersion") {
        $value = $system.NuGetVersion
      }
    }
  }

  if ([string]::IsNullOrWhiteSpace([string]$value)) { return $Fallback }
  return ([string]$value).Trim()
}

function Copy-DirectoryContents {
  param(
    [Parameter(Mandatory = $true)][string]$Source,
    [Parameter(Mandatory = $true)][string]$Destination,
    [string[]]$Exclude = @()
  )

  if (-not (Test-Path -LiteralPath $Source)) { throw "Source directory not found: $Source" }
  New-Item -ItemType Directory -Path $Destination -Force | Out-Null
  Get-ChildItem -LiteralPath $Source -Force | Where-Object { $_.Name -notin $Exclude } | Copy-Item -Destination $Destination -Recurse -Force
}

function Stop-And-DeleteService {
  param([Parameter(Mandatory = $true)][string]$Name)

  $svc = Get-Service -Name $Name -ErrorAction SilentlyContinue
  if ($svc) {
    Write-Log "Stopping service {0}" -FormatArgs @($Name)
    Stop-Service -Name $Name -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2
  [void](Invoke-LoggedProcess -FilePath "sc.exe" -ArgumentList @("delete", $Name) -LogOutputOnSuccess:$false)
    Start-Sleep -Seconds 2
  }
}

function Wait-WacServiceRunning {
  param(
    [Parameter(Mandatory = $true)][string]$Name,
    [int]$TimeoutSeconds = 60
  )

  $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
  do {
    $svc = Get-Service -Name $Name -ErrorAction Stop
    if ($svc.Status -eq "Running") { return $svc }
    Start-Sleep -Milliseconds 500
  } while ((Get-Date) -lt $deadline)

  return (Get-Service -Name $Name -ErrorAction Stop)
}

function Remove-HttpSysBinding {
  param([int]$BindingPort)

  [void](Invoke-LoggedProcess -FilePath "netsh.exe" -ArgumentList @("http", "delete", "sslcert", "ipport=0.0.0.0:$BindingPort") -LogOutputOnSuccess:$false)
  [void](Invoke-LoggedProcess -FilePath "netsh.exe" -ArgumentList @("http", "delete", "urlacl", "url=https://+:$BindingPort/") -LogOutputOnSuccess:$false)
}

function Get-WacUnsafeAccessMask {
  param([string]$Path, [switch]$Ancestor)
  if (-not $Ancestor) { return 0xD0156 }
  # DELETE on the volume root cannot remove the volume. DELETE_CHILD, WRITE_DAC
  # and WRITE_OWNER can still compromise its children and must be checked.
  if ($null -eq [IO.Directory]::GetParent([IO.Path]::GetFullPath($Path))) { return 0xC0040 }
  return 0xD0040
}

function Assert-WacCodeAccess {
  param([string]$Path, [switch]$Ancestor)
  $acl = Get-Acl -LiteralPath $Path -ErrorAction Stop
  $descriptor = [Security.AccessControl.RawSecurityDescriptor]::new($acl.GetSecurityDescriptorBinaryForm(), 0)
  if ($null -eq $descriptor.DiscretionaryAcl) { throw "Missing discretionary ACL on $Path" }
  $sidType = [Security.Principal.SecurityIdentifier]
  $trusted = @('S-1-5-18', 'S-1-5-32-544', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
  # On ancestors, block replacement of a child or of the ancestor itself.
  # In the executable tree, also block creating or writing files and attributes.
  $unsafeRights = Get-WacUnsafeAccessMask -Path $Path -Ancestor:$Ancestor
  $ownerRestricted = $false
  foreach ($rule in $acl.GetAccessRules($true,$true,$sidType)) {
    if ($rule.PropagationFlags -band [Security.AccessControl.PropagationFlags]::InheritOnly) { continue }
    $sid = $rule.IdentityReference.Value
    if ($sid -eq 'S-1-3-4') { $ownerRestricted = $true }
    if ($rule.AccessControlType -eq 'Allow' -and $sid -notin $trusted -and ([int]$rule.FileSystemRights -band $unsafeRights)) {
      throw "Unsafe access to a privileged WAC path: $Path (SID $sid)"
    }
  }
  if (-not $ownerRestricted -and $acl.GetOwner($sidType).Value -notin $trusted) {
    throw "Unrestricted owner of a privileged WAC path: $Path"
  }
}

function Assert-WacInstallLayout {
  $protectedTrees = @($env:SystemRoot, (Get-WacMaintenanceDirectory))
  $reservedDirs = $protectedTrees + @($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramData)
  $roots = foreach ($target in @($InstallDir,$DataDir)) {
    if ($target -notmatch '^[a-zA-Z]:\\' -or $target.Substring(2).Contains(':')) { throw "Expected a local drive path: $target" }
    $path = [IO.Path]::GetFullPath($target).TrimEnd('\')
    if ($path.Length -le 2) { throw 'A drive root cannot be a WAC installation directory.' }
    foreach ($reserved in $reservedDirs) {
      if (-not $reserved) { continue }
      $reserved = [IO.Path]::GetFullPath($reserved).TrimEnd('\')
      if ($path -eq $reserved -or $reserved.StartsWith($path + '\', [StringComparison]::OrdinalIgnoreCase)) {
        throw "Cannot use a system or maintenance directory as a WAC target: $path"
      }
    }
    foreach ($reserved in $protectedTrees) {
      if ($path.StartsWith($reserved + '\', [StringComparison]::OrdinalIgnoreCase)) {
        throw "Cannot place WAC inside a system or maintenance directory: $path"
      }
    }
    if (Test-Path -LiteralPath $path) { Assert-WacLocalPath $path }
    $parent = [IO.Directory]::GetParent($path)
    while ($null -ne $parent) {
      if ($parent.Exists) {
        if ($parent.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Unexpected reparse point: $parent" }
        Assert-WacCodeAccess -Path $parent.FullName -Ancestor
      }
      $parent = $parent.Parent
    }
    $path + '\'
  }
  if ($roots[0].StartsWith($roots[1], [StringComparison]::OrdinalIgnoreCase) -or
      $roots[1].StartsWith($roots[0], [StringComparison]::OrdinalIgnoreCase)) {
    throw 'The WAC installation and data directories must be separate.'
  }
}

function Set-WacDirectorySecurity {
  param([string]$Path, [switch]$Data)
  # Protected code inherits read/execute for the gateway. OWNER RIGHTS prevents
  # an individual file owner from changing the DACL through implicit WRITE_DAC.
  $sddl = 'O:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;FRFX;;;AU)(A;OICI;FRFX;;;NS)(A;OICI;RC;;;OW)'
  if ($Data) {
    # Create files/directories at the data root; Modify only on ordinary children.
    # The protected Updater directory never inherits these rights.
    $sddl += '(A;;0x6;;;NS)(A;OICIIO;0x1301bf;;;NS)'
  }
  $acl = [Security.AccessControl.DirectorySecurity]::new()
  $acl.SetSecurityDescriptorSddlForm($sddl)
  Set-Acl -LiteralPath $Path -AclObject $acl -ErrorAction Stop
}

function Initialize-WacInstallationDirectories {
  param([Parameter(Mandatory = $true)][bool]$PreserveData)

  $updater = Join-Path $DataDir 'Updater'
  if (-not $PreserveData -and [IO.Directory]::Exists($DataDir)) {
    Assert-WacLocalPath $DataDir
    [IO.Directory]::Delete($DataDir, $true)
  }
  if (-not [IO.Directory]::Exists($DataDir)) { New-Item -ItemType Directory -Path $DataDir -ErrorAction Stop | Out-Null }
  Assert-WacLocalPath $DataDir
  Set-WacDirectorySecurity -Path $DataDir
  Assert-WacCodeAccess -Path $DataDir

  # Rebuild both executable trees. Legacy installations granted explicit Modify
  # on individual files, and merging into them would also retain stale DLLs.
  foreach ($path in @($updater,$InstallDir)) {
    if ([IO.Directory]::Exists($path)) {
      Assert-WacLocalPath $path
      [IO.Directory]::Delete($path, $true)
    }
    New-Item -ItemType Directory -Path $path -ErrorAction Stop | Out-Null
    Assert-WacLocalPath $path
    Set-WacDirectorySecurity -Path $path
    Assert-WacCodeAccess -Path $path
  }
  Set-WacDirectorySecurity -Path $DataDir -Data
  Assert-WacCodeAccess -Path $DataDir -Ancestor
  Assert-WacCodeAccess -Path $updater
}

function Install-WacPayload {
  param(
    [Parameter(Mandatory = $true)][string]$PayloadApp,
    [Parameter(Mandatory = $true)][string]$PayloadData,
    [Parameter(Mandatory = $true)][string]$AdminTemplate,
    $SetupMarker
  )

  $preserveData = $KeepExistingData -or ($RefreshInstaller -and ($SetupMarker -or (Test-Path -LiteralPath $DataDir)))
  Initialize-WacInstallationDirectories -PreserveData $preserveData
  Copy-DirectoryContents -Source $PayloadApp -Destination $InstallDir -Exclude 'Enterprise'
  Copy-Item -LiteralPath $AdminTemplate -Destination (Join-Path $InstallDir 'Service\appsettings.json') -Force
  if ((-not $preserveData) -and (Test-Path -LiteralPath $PayloadData)) {
    Copy-DirectoryContents -Source $PayloadData -Destination $DataDir -Exclude 'Updater'
  } elseif ($preserveData -and (Test-Path -LiteralPath (Join-Path $PayloadData 'UX'))) {
    Copy-DirectoryContents -Source (Join-Path $PayloadData 'UX') -Destination (Join-Path $DataDir 'UX')
  }
}

function Assert-WacExecutableTree {
  param([string]$Path)
  Assert-WacLocalPath $Path
  Assert-WacCodeAccess -Path $Path
  $pending = [Collections.Generic.Stack[string]]::new()
  $pending.Push($Path)
  while ($pending.Count) {
    foreach ($child in [IO.DirectoryInfo]::new($pending.Pop()).EnumerateFileSystemInfos()) {
      if ($child.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Reparse point in the executable tree: $($child.FullName)" }
      Assert-WacCodeAccess -Path $child.FullName
      if ($child -is [IO.DirectoryInfo]) { $pending.Push($child.FullName) }
    }
  }
}

function Get-EffectiveCertificateSubject {
  if ($WinRmHttpsMode -eq "Enable" -and -not [string]::IsNullOrWhiteSpace($EndpointFqdn)) {
    if ($script:OriginalBoundParameters.ContainsKey("CertificateSubject") -and -not (Test-IsDefaultCertificateSubject -Subject $CertificateSubject)) {
      $subjectName = Get-CertificateSubjectCommonName -Subject $CertificateSubject
      if (-not (Test-CertificateDnsName -Pattern $subjectName -Name $EndpointFqdn)) {
        throw "CertificateSubject must match EndpointFqdn when WinRM over HTTPS is enabled. Omit -CertificateSubject or set it to $EndpointFqdn."
      }
    }
    return $EndpointFqdn
  }

  return $CertificateSubject
}

function Get-CertificateSubjectCommonName {
  param([AllowNull()][string]$Subject = "")

  $value = if ($null -eq $Subject) { "" } else { $Subject.Trim() }
  $match = [regex]::Match($value, "^\s*CN\s*=\s*([^,]+)", [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
  if ($match.Success) {
    return $match.Groups[1].Value.Trim()
  }
  return $value
}

function Test-IsDefaultCertificateSubject {
  param([AllowNull()][string]$Subject = "")

  return [string]::Equals(
    (Get-CertificateSubjectCommonName -Subject $Subject),
    "WindowsAdminCenterSelfSigned",
    [System.StringComparison]::OrdinalIgnoreCase
  )
}

function Get-RequiredGeneratedCertificateDnsNames {
  $serviceHostname = if ([string]::IsNullOrWhiteSpace($ServiceFqdn)) { "localhost" } else { $ServiceFqdn }
  $names = @($EndpointFqdn, $env:COMPUTERNAME, $serviceHostname, "localhost") |
    Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } |
    ForEach-Object { ([string]$_).Trim() } |
    Sort-Object -Unique
  return @($names)
}

function Get-CertificateDnsNames {
  param([Parameter(Mandatory = $true)]$Certificate)

  $names = New-Object System.Collections.Generic.List[string]
  if ($Certificate.PSObject.Properties.Name -contains "DnsNameList") {
    foreach ($name in @($Certificate.DnsNameList)) {
      if (-not [string]::IsNullOrWhiteSpace([string]$name)) {
        [void]$names.Add(([string]$name).Trim())
      }
    }
  }

  if ($Certificate.Subject -match "(^|,\s*)CN=([^,]+)") {
    [void]$names.Add($matches[2].Trim())
  }

  return @($names | Sort-Object -Unique)
}

function Test-CertificateDnsName {
  param(
    [Parameter(Mandatory = $true)][string]$Pattern,
    [Parameter(Mandatory = $true)][string]$Name
  )

  $patternValue = $Pattern.Trim().ToLowerInvariant()
  $nameValue = $Name.Trim().ToLowerInvariant()
  if ($patternValue -eq $nameValue) { return $true }

  if ($patternValue.StartsWith("*.")) {
    $suffix = $patternValue.Substring(1)
    if ($nameValue.EndsWith($suffix) -and (($nameValue.Length - $suffix.Length) -gt 0)) {
      $prefix = $nameValue.Substring(0, $nameValue.Length - $suffix.Length)
      return ($prefix -notmatch "\.")
    }
  }

  return $false
}

function Test-CertificateHasUsablePrivateKey {
  param([Parameter(Mandatory = $true)]$Certificate)

  if (-not $Certificate.HasPrivateKey) { return $false }

  $rsa = $null
  try {
    $rsa = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($Certificate)
    if ($rsa) { return $true }
  } catch {
  } finally {
    if ($rsa) { $rsa.Dispose() }
  }

  $ecdsa = $null
  try {
    $ecdsa = [System.Security.Cryptography.X509Certificates.ECDsaCertificateExtensions]::GetECDsaPrivateKey($Certificate)
    return ($null -ne $ecdsa)
  } catch {
    return $false
  } finally {
    if ($ecdsa) { $ecdsa.Dispose() }
  }
}

function Test-CertificateHasServerAuthentication {
  param([Parameter(Mandatory = $true)]$Certificate)

  if (-not ($Certificate.PSObject.Properties.Name -contains "EnhancedKeyUsageList")) {
    return $false
  }

  foreach ($usage in @($Certificate.EnhancedKeyUsageList)) {
    $oidValue = if ($usage.PSObject.Properties.Name -contains "ObjectId") { [string]$usage.ObjectId } else { "" }
    $friendlyName = if ($usage.PSObject.Properties.Name -contains "FriendlyName") { [string]$usage.FriendlyName } else { "" }
    if ($oidValue -eq "1.3.6.1.5.5.7.3.1" -or $friendlyName -eq "Server Authentication") {
      return $true
    }
  }

  return $false
}

function Test-CertificateUsableForWac {
  param(
    [Parameter(Mandatory = $true)]$Certificate,
    [Parameter(Mandatory = $true)][string[]]$RequiredDnsNames
  )

  if (-not $Certificate.HasPrivateKey) { return $false }
  if (-not (Test-CertificateHasServerAuthentication -Certificate $Certificate)) { return $false }

  $certNames = @(Get-CertificateDnsNames -Certificate $Certificate)
  foreach ($requiredName in $RequiredDnsNames) {
    $matched = $false
    foreach ($certName in $certNames) {
      if (Test-CertificateDnsName -Pattern $certName -Name $requiredName) {
        $matched = $true
        break
      }
    }
    if (-not $matched) { return $false }
  }

  return $true
}

function Test-ReusableGeneratedCertificate {
  param([Parameter(Mandatory = $true)]$Certificate)

  return (
    $Certificate.Issuer -eq $Certificate.Subject -and
    $Certificate.FriendlyName -eq "Windows Admin Center Self-Signed Certificate" -and
    (Test-WacEndEntityCertificate $Certificate) -and
    (Test-CertificateHasServerAuthentication -Certificate $Certificate) -and
    (Test-CertificateHasUsablePrivateKey -Certificate $Certificate)
  )
}

function Assert-SuppliedCertificateUsableForWac {
  param([Parameter(Mandatory = $true)]$Certificate)

  $now = Get-Date
  if ($now -lt $Certificate.NotBefore -or $now -ge $Certificate.NotAfter) {
    throw "Certificate $($Certificate.Thumbprint) is outside its validity period: $($Certificate.NotBefore) to $($Certificate.NotAfter)."
  }
  if (-not (Test-CertificateHasUsablePrivateKey -Certificate $Certificate)) {
    throw "Supplied certificate $($Certificate.Thumbprint) does not have an accessible private key."
  }
  if (-not (Test-CertificateHasServerAuthentication -Certificate $Certificate)) {
    throw "Supplied certificate $($Certificate.Thumbprint) is not valid for Server Authentication."
  }
  $gatewayHostname = if ([string]::IsNullOrWhiteSpace($EndpointFqdn)) { $env:COMPUTERNAME } else { $EndpointFqdn }
  $serviceHostname = if ([string]::IsNullOrWhiteSpace($ServiceFqdn)) { "localhost" } else { $ServiceFqdn }
  $requiredNames = @($gatewayHostname, $serviceHostname) |
    Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } |
    Sort-Object -Unique
  if (-not (Test-CertificateUsableForWac -Certificate $Certificate -RequiredDnsNames $requiredNames)) {
    throw "Supplied certificate $($Certificate.Thumbprint) does not cover required WAC names: $($requiredNames -join ', ')."
  }
  # Match the post-install TLS probe: machine trust, server auth, no revocation lookup.
  $chain = [Security.Cryptography.X509Certificates.X509Chain]::new($true)
  try {
    $chain.ChainPolicy.RevocationMode = [Security.Cryptography.X509Certificates.X509RevocationMode]::NoCheck
    [void]$chain.ChainPolicy.ApplicationPolicy.Add([Security.Cryptography.Oid]::new('1.3.6.1.5.5.7.3.1'))
    if (-not $chain.Build($Certificate)) {
      throw "Supplied certificate does not have a trusted server authentication chain: $($chain.ChainStatus.Status -join ', ')."
    }
  } finally { $chain.Dispose() }
}

function Write-CertificateDiagnostics {
  param([Parameter(Mandatory = $true)]$Certificate)

  $dnsNames = @(Get-CertificateDnsNames -Certificate $Certificate) -join ", "
  if ([string]::IsNullOrWhiteSpace($dnsNames)) { $dnsNames = "<none>" }
  Write-Log "Certificate selected: Thumbprint={0} Subject={1}" -FormatArgs @($Certificate.Thumbprint, $Certificate.Subject)
  Write-Log "Certificate DNS names: {0}" -FormatArgs @($dnsNames)
}

function Get-OrCreateCertificate {
  if (-not [string]::IsNullOrWhiteSpace($CertificateThumbprint)) {
    $cert = Get-Item -LiteralPath ("Cert:\LocalMachine\My\{0}" -f $CertificateThumbprint) -ErrorAction Stop
    Assert-SuppliedCertificateUsableForWac -Certificate $cert
    Write-Log "Using supplied certificate thumbprint {0}" -FormatArgs @($cert.Thumbprint)
    return $cert
  }

  $effectiveSubject = Get-EffectiveCertificateSubject
  $subject = if ($effectiveSubject.StartsWith("CN=")) { $effectiveSubject } else { "CN=$effectiveSubject" }
  $requiredNames = Get-RequiredGeneratedCertificateDnsNames
  $cert = Get-ChildItem Cert:\LocalMachine\My\* -ErrorAction SilentlyContinue |
    Where-Object { $_.Subject -eq $subject -and $_.NotBefore -le (Get-Date) -and $_.NotAfter -gt (Get-Date).AddDays(7) } |
    Where-Object { Test-ReusableGeneratedCertificate -Certificate $_ } |
    Where-Object { Test-CertificateUsableForWac -Certificate $_ -RequiredDnsNames $requiredNames } |
    Sort-Object NotAfter -Descending |
    Select-Object -First 1

  if ($cert) {
    Write-Log "Reusing self-signed certificate {0}" -FormatArgs @($cert.Thumbprint) -Phase "Certificate"
    return $cert
  }

  $staleCert = Get-ChildItem Cert:\LocalMachine\My\* -ErrorAction SilentlyContinue |
    Where-Object { $_.Subject -eq $subject -and $_.NotAfter -gt (Get-Date).AddDays(7) } |
    Where-Object { Test-ReusableGeneratedCertificate -Certificate $_ } |
    Select-Object -First 1
  if ($staleCert) {
    Write-Log "Existing certificate {0} does not cover required WAC names; creating a new one" "WARN" -FormatArgs @($staleCert.Thumbprint)
  }

  Write-Log "Creating self-signed certificate for {0}" -FormatArgs @($EndpointFqdn) -Phase "Certificate"
  $newCertSubject = if ($effectiveSubject.StartsWith("CN=")) { $effectiveSubject } else { "CN=$effectiveSubject" }
  $keySecurity = New-Object System.Security.AccessControl.FileSecurity
  $keySecurity.SetSecurityDescriptorSddlForm("O:SYG:SYD:AI(A;;GAGR;;;SY)(A;;GAGR;;;NS)(A;;GAGR;;;BA)")
  $certArgs = @{
    Subject           = $newCertSubject
    DnsName           = $requiredNames
    FriendlyName      = "Windows Admin Center Self-Signed Certificate"
    KeyAlgorithm      = "RSA"
    KeyLength         = 2048
    KeyUsage          = "DigitalSignature", "KeyEncipherment"
    TextExtension     = "2.5.29.37={text}1.3.6.1.5.5.7.3.1", "2.5.29.19={text}CA=false"
    HashAlgorithm     = "SHA256"
    Provider          = "Microsoft Enhanced RSA and AES Cryptographic Provider"
    CertStoreLocation = "Cert:\LocalMachine\My"
    NotAfter          = (Get-Date).AddDays(60)
    SecurityDescriptor = $keySecurity
  }
  $cert = New-SelfSignedCertificate @certArgs
  return $cert
}

function Ensure-TrustedCertificate {
  param([Parameter(Mandatory = $true)]$Certificate)

  $rootPath = "Cert:\LocalMachine\Root\{0}" -f $Certificate.Thumbprint
  $trusted = Get-Item -LiteralPath $rootPath -ErrorAction SilentlyContinue
  if ($trusted) {
    Write-Log "Certificate already trusted in LocalMachine Root: {0}" -FormatArgs @($Certificate.Thumbprint)
    return
  }

  Write-Log "Trusting certificate in LocalMachine Root: {0}" -FormatArgs @($Certificate.Thumbprint)
  $tmp = Join-Path (Get-WacMaintenanceDirectory) ([guid]::NewGuid().ToString('N') + '.cer')
  try {
    Export-Certificate -Cert $Certificate -FilePath $tmp -Type CERT | Out-Null
    Import-Certificate -FilePath $tmp -CertStoreLocation Cert:\LocalMachine\Root -ErrorAction Stop | Out-Null
    $trusted = Get-Item -LiteralPath $rootPath -ErrorAction SilentlyContinue
    if (-not $trusted) {
      throw "Certificate was imported but is not visible in LocalMachine Root: $($Certificate.Thumbprint)"
    }
  } finally {
    Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
  }
}

function Get-CertificateCommonName {
  param([Parameter(Mandatory = $true)]$Certificate)

  if ($Certificate.Subject -match "(^|,\s*)CN=([^,]+)") {
    return $matches[2]
  }

  return $Certificate.Subject
}

function Grant-CertificatePrivateKeyAcl {
  param([Parameter(Mandatory = $true)]$Certificate)

  Write-Log "Granting NETWORK SERVICE access to certificate private key" -Phase "Certificate"
  $paths = New-Object System.Collections.Generic.List[string]
  $foundCandidates = 0

  function Add-PrivateKeyPathCandidate {
    param([Parameter(Mandatory = $true)][string]$Name)

    $trimmed = $Name.Trim()
    if ([string]::IsNullOrWhiteSpace($trimmed)) { return }
    [void]$paths.Add((Join-Path $env:ProgramData "Microsoft\Crypto\RSA\MachineKeys\$trimmed"))
    [void]$paths.Add((Join-Path $env:ProgramData "Microsoft\Crypto\Keys\$trimmed"))
  }

  $rsaKey = $null
  try {
    $rsaKey = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($Certificate)
    if ($rsaKey -is [System.Security.Cryptography.RSACryptoServiceProvider]) {
      Add-PrivateKeyPathCandidate -Name $rsaKey.CspKeyContainerInfo.UniqueKeyContainerName
    } else {
      $keyProperty = $rsaKey.PSObject.Properties["Key"]
      if ($keyProperty -and $rsaKey.Key -and $rsaKey.Key.UniqueName) {
        Add-PrivateKeyPathCandidate -Name $rsaKey.Key.UniqueName
      }
    }
  } catch {
    Write-Log "Could not resolve certificate private key via .NET API: {0}" "WARN" -FormatArgs @($_.Exception.Message)
  } finally {
    if ($rsaKey -and ($rsaKey -is [System.IDisposable])) {
      $rsaKey.Dispose()
    }
  }

  try {
    $keyName = $Certificate.PrivateKey.CspKeyContainerInfo.UniqueKeyContainerName
    if ($keyName) {
      Add-PrivateKeyPathCandidate -Name $keyName
    }
  } catch {}

  try {
    $certutil = Invoke-LoggedProcess -FilePath "certutil.exe" -ArgumentList @("-store", "My", $Certificate.Thumbprint) -LogOutputOnSuccess:$false
    foreach ($line in ($certutil.StdOut -split "`r?`n")) {
      if ($line -match "(?:Unique container name|Уникальное имя контейнера)\s*:\s*(.+)$") {
        Add-PrivateKeyPathCandidate -Name $matches[1]
      } elseif ($line -match "(?:Key Container|Контейнер ключа)\s*=\s*(.+)$") {
        Add-PrivateKeyPathCandidate -Name $matches[1]
      }
    }
  } catch {}

  if ($paths.Count -eq 0) {
    Write-Log "Could not resolve certificate private key file from certificate APIs or certutil output." "WARN"
  }

  foreach ($path in ($paths | Select-Object -Unique)) {
    if (Test-Path -LiteralPath $path) {
      [void](Invoke-LoggedProcess -FilePath "icacls.exe" -ArgumentList @($path, "/grant", "*S-1-5-20:R") -LogOutputOnSuccess:$false)
      $foundCandidates++
    }
  }

  if ($foundCandidates -eq 0) {
    Write-Log "No certificate private key ACL was changed; HTTPS may fail with Schannel 0x8009030D." "WARN"
  }
}

function Configure-AppSettings {
  param(
    [Parameter(Mandatory = $true)][string]$AppSettingsPath,
    [Parameter(Mandatory = $true)]$Certificate
  )

  Write-Log "Configuring appsettings.json" -Phase "Config"
  $json = Read-WacAppSettingsJson -AppSettingsPath $AppSettingsPath
  $certSubject = Get-CertificateCommonName -Certificate $Certificate
  $service0 = "https://{0}:{1}" -f $ServiceFqdn, $ServicePortStart
  $service1 = "https://{0}:{1}" -f $ServiceFqdn, ($ServicePortStart + 1)

  Set-JsonValue $json @("Kestrel", "Endpoints", "WindowsAdminCenter", "Url") "https://*:$Port"
  Set-JsonValue $json @("Kestrel", "Endpoints", "WindowsAdminCenter", "Certificate", "Subject") $certSubject
  Set-JsonValue $json @("Kestrel", "Endpoints", "WindowsAdminCenter", "Certificate", "Thumbprint") $Certificate.Thumbprint
  if ([string]::IsNullOrWhiteSpace($CertificateThumbprint)) {
    Set-JsonValue $json @("Kestrel", "Endpoints", "WindowsAdminCenter", "Certificate", "AllowInvalid") $true
    Set-JsonValue $json @("WindowsAdminCenter", "ServiceCertificate", "AllowInvalid") $true
  }
  Set-JsonValue $json @("WindowsAdminCenter", "ServiceCertificate", "Subject") $certSubject
  Set-JsonValue $json @("WindowsAdminCenter", "ServiceCertificate", "Thumbprint") $Certificate.Thumbprint
  Set-JsonValue $json @("WindowsAdminCenter", "Http", "EndpointFqdn") $EndpointFqdn
  Set-JsonValue $json @("WindowsAdminCenter", "Http", "ServiceFqdn") $ServiceFqdn
  Set-JsonValue $json @("WindowsAdminCenter", "Http", "HttpSysUrls") @("https://+:$Port")
  Set-JsonValue $json @("WindowsAdminCenter", "System", "RuntimeMode") "Service"
  Set-JsonValue $json @("WindowsAdminCenter", "System", "InstallationType") "Standard"
  Set-JsonValue $json @("WindowsAdminCenter", "System", "OperationMode") "Production"
  Set-JsonValue $json @("WindowsAdminCenter", "System", "TokenAuthenticationMode") "FormLogin"
  Set-JsonValue $json @("WindowsAdminCenter", "System", "SoftwareUpdate") $SoftwareUpdateMode
  Set-JsonValue $json @("WindowsAdminCenter", "System", "TelemetryPrivacy") $DiagnosticDataMode
  Set-JsonValue $json @("WindowsAdminCenter", "System", "InstallDate") (Get-Date -Format "yyyyMMdd")
  $gatewayInfo = (Get-Item -LiteralPath (Join-Path $InstallDir 'Service\WindowsAdminCenter.exe')).VersionInfo
  Set-JsonValue $json @("WindowsAdminCenter", "System", "FileVersion") $gatewayInfo.FileVersion
  $nuGetVersion = Get-WacAppSettingsNuGetVersion -AppSettings $json -Fallback "2.6.6"
  if ($nuGetVersion -eq '0.0.0.0') {
    $nuGetVersion = ([string]$gatewayInfo.ProductVersion -split '\+', 2)[0]
    if ($nuGetVersion -notmatch '^\d+\.\d+\.\d+(?:[.-][\w.-]+)?$') { throw 'Unknown gateway package version.' }
  }
  Set-JsonValue $json @("WindowsAdminCenter", "System", "NuGetVersion") $nuGetVersion
  Set-JsonValue $json @("WindowsAdminCenter", "FileSystem", "ProgramDataPath") $DataDir
  Set-JsonValue $json @("WindowsAdminCenter", "FileSystem", "ProgramFilesPath") $InstallDir
  Set-JsonValue $json @("WindowsAdminCenter", "ServicePortRange", "Start") $ServicePortStart
  Set-JsonValue $json @("WindowsAdminCenter", "ServicePortRange", "End") $ServicePortEnd
  Set-JsonValue $json @("WindowsAdminCenter", "FeatureParameters", "Base", "WinRmOverHttps") ($WinRmHttpsMode -eq "Enable")
  Set-JsonValue $json @("WindowsAdminCenter", "Services", 0, "Endpoint") $service0
  Set-JsonValue $json @("WindowsAdminCenter", "Services", 1, "Endpoint") $service1

  $json | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $AppSettingsPath -Encoding UTF8
}

function Register-HttpSys {
  param([Parameter(Mandatory = $true)]$Certificate)

  Write-Log "Registering HTTP.SYS for port {0}" -FormatArgs @($Port) -Phase "HttpSys"
  Remove-HttpSysBinding -BindingPort $Port
  $binding = Invoke-LoggedProcess -FilePath "netsh.exe" -ArgumentList @("http", "add", "sslcert", "ipport=0.0.0.0:$Port", "certhash=$($Certificate.Thumbprint)", "appid=$script:AppId", "certstorename=MY") -LogOutputOnSuccess:$false
  if ($binding.ExitCode -ne 0 -or (Get-WacHttpBindingHash $Port) -ne $Certificate.Thumbprint) {
    throw "Failed to register the HTTP.SYS certificate on port $Port."
  }
  $reservation = Invoke-LoggedProcess -FilePath "netsh.exe" -ArgumentList @("http", "add", "urlacl", "url=https://+:$Port/", "sddl=D:(A;;GX;;;NS)") -LogOutputOnSuccess:$false
  if ($reservation.ExitCode -ne 0) { throw "Failed to reserve the HTTP.SYS URL on port $Port." }
}

function Register-Firewall {
  Write-Log "Registering firewall rules" -Phase "Firewall"
  Get-NetFirewallRule -DisplayName "Windows Admin Center*" -ErrorAction SilentlyContinue |
    Remove-NetFirewallRule -ErrorAction SilentlyContinue

  if ($NetworkAccess -eq "LocalOnly") {
    Write-Log "NetworkAccess=LocalOnly; skipping inbound Windows Admin Center firewall rules"
    return
  }

  $remoteAddress = if ($NetworkAccess -eq "LocalSubnet") { "LocalSubnet" } else { "Any" }
  Write-Log "NetworkAccess={0} RemoteAddress={1}" -FormatArgs @($NetworkAccess, $remoteAddress)
  New-NetFirewallRule -DisplayName "Windows Admin Center HTTPS $Port" -Direction Inbound -Action Allow -Protocol TCP -LocalPort $Port -RemoteAddress $remoteAddress | Out-Null
  New-NetFirewallRule -DisplayName "Windows Admin Center service ports $ServicePortStart-$ServicePortEnd" -Direction Inbound -Action Allow -Protocol TCP -LocalPort "$ServicePortStart-$ServicePortEnd" -RemoteAddress $remoteAddress | Out-Null
}

function Set-WinRmTrustedHostsMode {
  if ($TrustedHostsMode -eq "NotConfigureTrustedHosts") {
    Write-Log "Leaving WinRM TrustedHosts unchanged"
    return
  }

  $policyPath = "HKLM:\Software\Policies\Microsoft\Windows\WinRM\Client"
  $trustedHostsPolicy = Get-ItemProperty -Path $policyPath -Name TrustedHosts -ErrorAction SilentlyContinue
  if ($trustedHostsPolicy) {
    Write-Log "WinRM TrustedHosts is controlled by policy; leaving it unchanged" "WARN"
    return
  }

  Write-Log "Configuring WinRM TrustedHosts=*"
  $current = Get-WinRmTrustedHostsValue
  if ($current -ne "*") {
    $script:PreviousTrustedHosts = $current
  }
  Set-Item -Path WSMan:\localhost\Client\TrustedHosts -Value "*" -Force
}

function Get-WinRmTrustedHostsValue {
  try {
    return [string](Get-Item -Path WSMan:\localhost\Client\TrustedHosts -ErrorAction Stop).Value
  } catch {
    Write-Log "Could not read WinRM TrustedHosts: {0}" "WARN" -FormatArgs @($_.Exception.Message)
    return $null
  }
}

function Restore-WinRmTrustedHosts {
  param([AllowNull()][string]$PreviousValue)

  if ($null -eq $PreviousValue) {
    Write-Log "TrustedHosts backup is not available; leaving current value unchanged" "WARN"
    return
  }

  $current = Get-WinRmTrustedHostsValue
  if ($current -ne "*") {
    Write-Log "TrustedHosts changed after setup; leaving current value unchanged" "WARN"
    return
  }

  Write-Log "Restoring WinRM TrustedHosts to previous value"
  Set-Item -Path WSMan:\localhost\Client\TrustedHosts -Value $PreviousValue -Force
}

function Get-WinRmCommandPath {
  $command = Get-Command "winrm.cmd" -ErrorAction SilentlyContinue
  if ($command) { return $command.Source }

  $command = Get-Command "winrm" -ErrorAction SilentlyContinue
  if ($command) { return $command.Source }

  throw "WinRM command-line tool was not found. Expected winrm.cmd in the Windows system directory."
}

function Set-WinRmHttpsMode {
  param([Parameter(Mandatory = $true)]$Certificate)

  if ($WinRmHttpsMode -eq "Disable") {
    Write-Log "WinRM over HTTPS disabled in WAC configuration; existing WinRM HTTPS listeners are left unchanged"
    return
  }

  Write-Log "Configuring WinRM HTTPS listener on port 5986"
  $hostname = if ([string]::IsNullOrWhiteSpace($EndpointFqdn)) { $env:COMPUTERNAME } else { $EndpointFqdn }
  $listenerResource = "winrm/config/Listener?Address=*+Transport=HTTPS"
  $winrm = Get-WinRmCommandPath
  [void](Invoke-LoggedProcess -FilePath $winrm -ArgumentList @("delete", $listenerResource) -LogOutputOnSuccess:$false)
  $createResult = Invoke-LoggedProcess -FilePath $winrm -ArgumentList @("create", $listenerResource, "@{Hostname=`"$hostname`";CertificateThumbprint=`"$($Certificate.Thumbprint)`"}") -LogOutputOnSuccess:$false
  if ($createResult.ExitCode -ne 0) {
    throw "Failed to create WinRM HTTPS listener with certificate $($Certificate.Thumbprint). See $script:LogPath"
  }

  Get-NetFirewallRule -DisplayName "Windows Remote Management HTTPS*" -ErrorAction SilentlyContinue |
    Remove-NetFirewallRule -ErrorAction SilentlyContinue
  New-NetFirewallRule -DisplayName "Windows Remote Management HTTPS 5986" -Direction Inbound -Action Allow -Protocol TCP -LocalPort 5986 | Out-Null
}

function Register-Services {
  $svcExe = Join-Path $InstallDir "Service\WindowsAdminCenter.exe"
  $accountExe = Join-Path $InstallDir "Service\WindowsAdminCenterAccountManagement.exe"

  Write-Log "Registering services" -Phase "Services"
  [void](Invoke-LoggedProcess -FilePath "sc.exe" -ArgumentList @("create", $script:ServiceName, "type=", "own", "start=", "auto", "depend=", "winrm", "obj=", "NT AUTHORITY\NetworkService", "binPath=", "`"$svcExe`"", "DisplayName=", "Windows Admin Center") -LogOutputOnSuccess:$false)
  [void](Invoke-LoggedProcess -FilePath "sc.exe" -ArgumentList @("description", $script:ServiceName, "Manage remote Windows computers from web service.") -LogOutputOnSuccess:$false)

  [void](Invoke-LoggedProcess -FilePath "sc.exe" -ArgumentList @("create", $script:AccountServiceName, "type=", "own", "start=", "demand", "binPath=", "`"$accountExe`"", "DisplayName=", "Windows Admin Center Account Management") -LogOutputOnSuccess:$false)
  [void](Invoke-LoggedProcess -FilePath "sc.exe" -ArgumentList @("description", $script:AccountServiceName, "Manage AAD token and account for Windows Admin Center.") -LogOutputOnSuccess:$false)
  [void](Invoke-LoggedProcess -FilePath "sc.exe" -ArgumentList @("sdset", $script:AccountServiceName, "D:(A;;CCLCSWRPWPLO;;;NS)(A;;CCLCSWRPWPDTLOCRRC;;;SY)(A;;CCDCLCSWRPWPDTLOCRSDRCWDWO;;;BA)(A;;CCLCSWLOCRRC;;;IU)(A;;CCLCSWLOCRRC;;;SU)S:(AU;FA;CCDCLCSWRPWPDTLOCRSDRCWDWO;;;WD)") -LogOutputOnSuccess:$false)
}

function Unregister-UpdaterScheduledTask {
  $task = Get-ScheduledTask -TaskName $script:UpdaterScheduledTaskName -ErrorAction SilentlyContinue
  if (-not $task) { return }

  Write-Log "Unregistering Windows Admin Center updater scheduled task"
  Stop-ScheduledTask -TaskName $script:UpdaterScheduledTaskName -ErrorAction SilentlyContinue
  Unregister-ScheduledTask -TaskName $script:UpdaterScheduledTaskName -Confirm:$false -ErrorAction Stop
}

function Copy-UpdaterFiles {
  $serviceDir = Join-Path $InstallDir "Service"
  $updaterDir = Join-Path $DataDir "Updater"
  $updaterExe = Join-Path $serviceDir "WindowsAdminCenterUpdater.exe"
  if (-not (Test-Path -LiteralPath $updaterExe)) {
    Write-Log "WindowsAdminCenterUpdater.exe not found; skipping updater scheduled task" "WARN"
    return $false
  }

  Write-Log "Copying Windows Admin Center updater files"
  New-Item -ItemType Directory -Path $updaterDir -Force | Out-Null
  Copy-Item -Path (Join-Path $serviceDir "*") -Destination $updaterDir -Recurse -Force -Exclude @("WindowsAdminCenter.exe", "WindowsAdminCenterAccountManagement.exe", "WindowsAdminCenterLauncher.exe", "efbundle.exe")
  Copy-Item -LiteralPath $updaterExe -Destination $updaterDir -Force
  return $true
}

function Register-UpdaterScheduledTask {
  $updaterExe = Join-Path (Join-Path $DataDir "Updater") "WindowsAdminCenterUpdater.exe"
  if (-not (Test-Path -LiteralPath $updaterExe)) {
    Write-Log "WindowsAdminCenterUpdater.exe not found in updater data directory; skipping scheduled task" "WARN"
    return
  }

  Unregister-UpdaterScheduledTask
  Write-Log "Registering Windows Admin Center updater scheduled task"
  $action = New-ScheduledTaskAction -Execute ([System.IO.Path]::GetFullPath($updaterExe))
  Register-ScheduledTask -TaskName $script:UpdaterScheduledTaskName -Action $action -User "SYSTEM" -RunLevel Highest -Force | Out-Null

  $scheduler = New-Object -ComObject Schedule.Service
  $scheduler.Connect()
  $task = $scheduler.GetFolder("\").GetTask($script:UpdaterScheduledTaskName)
  $task.SetSecurityDescriptor($script:UpdaterScheduledTaskSecurityDescriptor, 0)
}

function Initialize-Database {
  $serviceDir = Join-Path $InstallDir "Service"
  $efBundle = Join-Path $serviceDir "efbundle.exe"
  if (-not (Test-Path -LiteralPath $efBundle)) {
    Write-Log "efbundle.exe not found; skipping database initialization" "WARN"
    return
  }

  Write-Log "Initializing WAC database" -Phase "Database"
  $result = Invoke-LoggedProcess -FilePath $efBundle -WorkingDirectory $serviceDir -LogOutputOnSuccess:$false
  if ($result.ExitCode -ne 0) {
    throw "efbundle.exe failed with exit code $($result.ExitCode). See $script:LogPath"
  }
}

function Test-TcpPort {
  param([int]$TcpPort)
  try {
    $client = New-Object System.Net.Sockets.TcpClient
    $async = $client.BeginConnect("127.0.0.1", $TcpPort, $null, $null)
    $ok = $async.AsyncWaitHandle.WaitOne(3000, $false)
    if ($ok) { $client.EndConnect($async) }
    $client.Close()
    return $ok
  } catch {
    return $false
  }
}

function Get-WacMarkerValue {
  param(
    [AllowNull()]$Marker,
    [Parameter(Mandatory = $true)][string]$Name
  )

  if ($null -eq $Marker) { return $null }
  if ($Marker.PSObject.Properties.Name -notcontains $Name) { return $null }
  return $Marker.$Name
}

function Assert-WacMarkerDirectories {
  param($Marker, [switch]$ProtectedMarker, [switch]$RequireGatewayService)
  $recorded = [IO.Path]::GetFullPath($Marker.installDir).TrimEnd('\')
  # A legacy marker must describe the directory from which it was read.
  if ((-not $ProtectedMarker -or $script:OriginalBoundParameters.ContainsKey('DataDir')) -and
      [IO.Path]::GetFullPath($Marker.dataDir).TrimEnd('\') -ne [IO.Path]::GetFullPath($DataDir).TrimEnd('\')) {
    throw 'The WAC marker points outside the selected data directory.'
  }
  if ($script:OriginalBoundParameters.ContainsKey('InstallDir') -and [IO.Path]::GetFullPath($InstallDir).TrimEnd('\') -ne $recorded) {
    throw 'The selected installation directory does not match the WAC marker.'
  }
  $installed = Get-CimInstance -ClassName Win32_Service -Filter "Name='WindowsAdminCenter'" -ErrorAction Stop
  if ($installed) {
    if ($installed.PathName.Trim('"') -ne [IO.Path]::Combine($recorded, 'Service', 'WindowsAdminCenter.exe')) {
      throw 'The installation directory does not match the registered gateway service.'
    }
  } elseif ($RequireGatewayService) {
    throw (Get-Text 'MissingGatewayService')
  } elseif (-not $ProtectedMarker) {
    throw 'Cannot verify the legacy installation directory without the registered gateway service.'
  }
}

function Apply-WacSetupMarkerDefaults {
  param($Marker)

  if ($null -eq $Marker) { return }
  if (-not $script:OriginalBoundParameters.ContainsKey("InstallDir") -and $Marker.installDir) { Set-Variable -Name InstallDir -Scope Script -Value ([string]$Marker.installDir) }
  if (-not $script:OriginalBoundParameters.ContainsKey("DataDir") -and $Marker.dataDir) { Set-Variable -Name DataDir -Scope Script -Value ([string]$Marker.dataDir) }
  if (-not $script:OriginalBoundParameters.ContainsKey("Port") -and $Marker.port) { Set-Variable -Name Port -Scope Script -Value ([int]$Marker.port) }
  if (-not $script:OriginalBoundParameters.ContainsKey("ServicePortStart") -and $Marker.servicePortStart) { Set-Variable -Name ServicePortStart -Scope Script -Value ([int]$Marker.servicePortStart) }
  if (-not $script:OriginalBoundParameters.ContainsKey("ServicePortEnd") -and $Marker.servicePortEnd) { Set-Variable -Name ServicePortEnd -Scope Script -Value ([int]$Marker.servicePortEnd) }
  if (-not $script:OriginalBoundParameters.ContainsKey("EndpointFqdn") -and $Marker.endpointFqdn) { Set-Variable -Name EndpointFqdn -Scope Script -Value ([string]$Marker.endpointFqdn) }
  if (-not $script:OriginalBoundParameters.ContainsKey("ServiceFqdn") -and $Marker.serviceFqdn) { Set-Variable -Name ServiceFqdn -Scope Script -Value ([string]$Marker.serviceFqdn) }
  if (-not $GenerateCertificate -and -not $script:OriginalBoundParameters.ContainsKey("CertificateThumbprint") -and $Marker.certificateThumbprint) {
    if ((Get-WacMarkerCertificateSource $Marker) -eq 'Explicit') {
      $script:CertificateThumbprint = [string]$Marker.certificateThumbprint
    }
  }
  if (-not $script:OriginalBoundParameters.ContainsKey("CertificateSubject") -and $Marker.certificateSubject) { Set-Variable -Name CertificateSubject -Scope Script -Value ([string]$Marker.certificateSubject) }
  if (-not $script:OriginalBoundParameters.ContainsKey("TrustSelfSignedCertificate") -and $Marker.trustSelfSignedCertificate) { Set-Variable -Name TrustSelfSignedCertificate -Scope Script -Value ([bool]$Marker.trustSelfSignedCertificate) }
  if (-not $script:OriginalBoundParameters.ContainsKey("SoftwareUpdateMode") -and $Marker.softwareUpdateMode) { Set-Variable -Name SoftwareUpdateMode -Scope Script -Value ([string]$Marker.softwareUpdateMode) }
  if (-not $script:OriginalBoundParameters.ContainsKey("DiagnosticDataMode") -and $Marker.diagnosticDataMode) { Set-Variable -Name DiagnosticDataMode -Scope Script -Value ([string]$Marker.diagnosticDataMode) }
  if (-not $script:OriginalBoundParameters.ContainsKey("NetworkAccess") -and $Marker.networkAccess) { Set-Variable -Name NetworkAccess -Scope Script -Value ([string]$Marker.networkAccess) }
  if (-not $script:OriginalBoundParameters.ContainsKey("TrustedHostsMode") -and $Marker.trustedHostsMode) { Set-Variable -Name TrustedHostsMode -Scope Script -Value ([string]$Marker.trustedHostsMode) }
  if (-not $script:OriginalBoundParameters.ContainsKey("WinRmHttpsMode") -and $Marker.winRmHttpsMode) { Set-Variable -Name WinRmHttpsMode -Scope Script -Value ([string]$Marker.winRmHttpsMode) }
  if (-not $script:OriginalBoundParameters.ContainsKey("SkipPsRemoting") -and $Marker.skipPsRemoting) { Set-Variable -Name SkipPsRemoting -Scope Script -Value ([bool]$Marker.skipPsRemoting) }
  if (-not $script:OriginalBoundParameters.ContainsKey("KeepExistingData") -and $Marker.keepExistingData) { Set-Variable -Name KeepExistingData -Scope Script -Value ([bool]$Marker.keepExistingData) }
  if (-not $script:OriginalBoundParameters.ContainsKey("SkipArchitectureCheck") -and $Marker.architectureOverride) { Set-Variable -Name SkipArchitectureCheck -Scope Script -Value ([bool]$Marker.architectureOverride) }
}

function Write-WacSetupMarker {
  param(
    [string]$ProductVersion = "",
    [string]$CertificateHash = ""
  )

  New-Item -ItemType Directory -Path $DataDir -Force | Out-Null
  $markerPath = Get-WacProtectedMarkerPath
  $marker = [ordered]@{
    markerVersion = 2
    installedBy = "wac-client-windows-setup"
    installedAt = (Get-Date).ToString("o")
    productVersion = $ProductVersion
    installDir = $InstallDir
    dataDir = $DataDir
    port = $Port
    servicePortStart = $ServicePortStart
    servicePortEnd = $ServicePortEnd
    endpointFqdn = $EndpointFqdn
    serviceFqdn = $ServiceFqdn
    certificateThumbprint = $CertificateHash
    certificateSource = if ($CertificateThumbprint) { 'Explicit' } else { 'Generated' }
    certificateSubject = Get-EffectiveCertificateSubject
    trustSelfSignedCertificate = [bool]$TrustSelfSignedCertificate
    softwareUpdateMode = $SoftwareUpdateMode
    diagnosticDataMode = $DiagnosticDataMode
    networkAccess = $NetworkAccess
    trustedHostsMode = $TrustedHostsMode
    previousTrustedHosts = $script:PreviousTrustedHosts
    winRmHttpsMode = $WinRmHttpsMode
    skipPsRemoting = [bool]$SkipPsRemoting
    keepExistingData = [bool]$KeepExistingData
    architectureOverride = [bool]$SkipArchitectureCheck
  }
  Write-WacProtectedMarker $marker
  Write-Log "Wrote setup marker: {0}" -FormatArgs @($markerPath)
}

function Complete-WacGatewaySetup {
  param($Certificate, [string]$ProductVersion, [string]$EnginePath)

  # Service configuration is live even if the following TLS probe fails.
  Write-WacSetupMarker -ProductVersion $ProductVersion -CertificateHash $Certificate.Thumbprint
  if ($CertificateThumbprint) {
    Remove-WacRenewalTask
  } else {
    Register-WacRenewalTask -Marker (Read-WacSetupMarker) -EnginePath $EnginePath
  }

  if (Test-TcpPort -TcpPort $Port) {
    Write-Log "TCP port {0} is listening" -FormatArgs @($Port) -Phase "PortCheck"
  } else {
    Write-Log "Service is running but TCP port {0} did not accept a local connection yet" "WARN" -FormatArgs @($Port)
  }

  $probeNames = if ($CertificateThumbprint) { @($EndpointFqdn, $ServiceFqdn) } else { Get-RequiredGeneratedCertificateDnsNames }
  Assert-WacServedCertificate -Certificate $Certificate -Names $probeNames -Port $Port -AllowUntrustedRoot:(!$CertificateThumbprint -and !$TrustSelfSignedCertificate)
}

function Remove-WacSetupMarker {
  foreach ($path in @((Get-WacSetupMarkerPath $DataDir), (Get-WacProtectedMarkerPath))) {
    if ([IO.File]::Exists($path)) { [IO.File]::Delete($path) }
  }
}

function Remove-WacFirewallRules {
  Write-Log "Removing Windows Admin Center firewall rules"
  Get-NetFirewallRule -DisplayName "Windows Admin Center*" -ErrorAction SilentlyContinue |
    Remove-NetFirewallRule -ErrorAction SilentlyContinue
}

function Invoke-WacUninstall {
  Write-Log "Uninstalling Windows Admin Center" "STEP"
  Assert-WacInstallLayout
  Save-WacRecoveryMarker -Marker $setupMarker
  Remove-WacRenewalTask
  Stop-And-DeleteService $script:ServiceName
  Stop-And-DeleteService $script:AccountServiceName
  Unregister-UpdaterScheduledTask
  Remove-HttpSysBinding -BindingPort $Port
  Remove-WacFirewallRules
  $previousTrustedHosts = Get-WacMarkerValue -Marker $setupMarker -Name "previousTrustedHosts"
  Restore-WinRmTrustedHosts -PreviousValue $previousTrustedHosts

  Write-Log "Removing install directory: {0}" -FormatArgs @($InstallDir)
  if ([IO.Directory]::Exists($InstallDir)) {
    Assert-WacLocalPath $InstallDir
    [IO.Directory]::Delete($InstallDir, $true)
  }

  if ($PurgeData) {
    Write-Log "Removing WAC data directory: {0}" "WARN" -FormatArgs @($DataDir)
    if ([IO.Directory]::Exists($DataDir)) {
      Assert-WacLocalPath $DataDir
      [IO.Directory]::Delete($DataDir, $true)
    }
  } else {
    Write-Log "Keeping WAC data directory: {0}" -FormatArgs @($DataDir)
  }
  Remove-WacSetupMarker
}

. (Join-Path $PSScriptRoot 'wac-certificate.ps1')

$freshDir = $null
$setupLock = $null
try {
  Assert-Admin

  $setupLock = Enter-WacMaintenanceLock
  if ($ScheduledRenewal) {
    if ($PSCmdlet.ShouldProcess('Windows Admin Center', 'Check scheduled certificate renewal')) {
      Invoke-WacScheduledRenewal
    }
    return
  }
  $markerPath = Get-WacReadableMarkerPath $DataDir
  $setupMarker = Read-WacSetupMarker -Path $markerPath
  if (($RefreshInstaller -or $RequireSetupMarker) -and -not $setupMarker) { throw (Get-Text "MissingUpdateMarker") }
  if ($setupMarker) {
    Assert-WacMarkerDirectories -Marker $setupMarker -ProtectedMarker:($markerPath -eq (Get-WacProtectedMarkerPath)) -RequireGatewayService:$RefreshInstaller
  }
  if ($RenewCertificate) {
    if (-not $setupMarker) { throw 'Certificate recovery requires an existing WAC wrapper marker.' }
    if ($PSCmdlet.ShouldProcess($DataDir, 'Renew the wrapper-managed WAC certificate')) {
      Invoke-WacManualRenewal -Marker $setupMarker -EnginePath $PSCommandPath
    }
    return
  }
  if ($setupMarker) {
    Apply-WacSetupMarkerDefaults -Marker $setupMarker
    $existingPreviousTrustedHosts = Get-WacMarkerValue -Marker $setupMarker -Name "previousTrustedHosts"
    if ($null -ne $existingPreviousTrustedHosts) { $script:PreviousTrustedHosts = [string]$existingPreviousTrustedHosts }
  }

  if ($Uninstall) {
    Write-Log "InstallDir={0}" "STEP" -FormatArgs @($InstallDir)
    Write-Log "DataDir={0}" -FormatArgs @($DataDir)
    Write-Log "Port={0} PurgeData={1}" -FormatArgs @($Port, [bool]$PurgeData)
    if ($PSCmdlet.ShouldProcess($InstallDir, "Uninstall Windows Admin Center")) {
      Invoke-WacUninstall
    }
    Write-Host ""
    Write-UserText "UninstallComplete"
    Write-UserText "LogPath" @($script:LogPath)
    return
  }

  Test-TargetArchitecture

  if ($RefreshInstaller) {
    if ($InstallerPath -or $SkipExtraction) { throw '-RefreshInstaller requires a fresh online installer and extraction.' }
    # Keep long WAC module paths within innoextract's limit under the protected directory.
    $stagePath = Join-Path (Get-WacMaintenanceDirectory) ([IO.Path]::GetRandomFileName())
    $freshDir = (New-Item -ItemType Directory -Path $stagePath -ErrorAction Stop).FullName
    $InstallerPath = Save-WacInstallerFromAkaMs -DownloadDir $freshDir
    if (-not $InstallerPath) { throw (Get-Text "FreshDownloadFailed") }
    if (-not $ExtractOut) { $ExtractOut = Join-Path $freshDir 'payload' }
    if (Test-Path -LiteralPath $ExtractOut) { throw (Get-Text "FreshDirectoryRequired") }
  }
  if ([string]::IsNullOrWhiteSpace($InstallerPath)) {
    Write-Log "Looking for a signed local WAC installer"
    $InstallerPath = Get-DefaultInstallerPath
  }
  if ([string]::IsNullOrWhiteSpace($InstallerPath)) { $InstallerPath = Get-CachedWacInstaller }
  if ([string]::IsNullOrWhiteSpace($InstallerPath)) { $InstallerPath = Save-WacInstallerFromWinget }
  if ([string]::IsNullOrWhiteSpace($InstallerPath)) { $InstallerPath = Save-WacInstallerFromAkaMs }
  if ([string]::IsNullOrWhiteSpace($InstallerPath) -or -not (Test-Path -LiteralPath $InstallerPath)) {
    throw (Get-Text "InstallerMissing")
  }
  $InstallerPath = (Resolve-Path -LiteralPath $InstallerPath).Path

  if ([string]::IsNullOrWhiteSpace($ExtractOut)) {
    $ExtractOut = Join-Path $env:ProgramData "WACSetup\payload"
  }

  Write-Log "InstallerPath={0}" "STEP" -FormatArgs @($InstallerPath)
  Write-Log "ExtractOut={0}" -FormatArgs @($ExtractOut)
  Write-Log "InstallDir={0}" -FormatArgs @($InstallDir)
  Write-Log "DataDir={0}" -FormatArgs @($DataDir)
  Write-Log "Port={0} ServicePortRange={1}-{2} EndpointFqdn={3} ServiceFqdn={4}" -FormatArgs @($Port, $ServicePortStart, $ServicePortEnd, $EndpointFqdn, $ServiceFqdn)
  Write-Log "SoftwareUpdateMode={0} DiagnosticDataMode={1} NetworkAccess={2} TrustedHostsMode={3} WinRmHttpsMode={4}" -FormatArgs @($SoftwareUpdateMode, $DiagnosticDataMode, $NetworkAccess, $TrustedHostsMode, $WinRmHttpsMode)
  Write-Log "Language={0}" -FormatArgs @($script:Language)
  Write-UserText "RunningInstaller"

  $sig = Get-AuthenticodeSignature -LiteralPath $InstallerPath
  Write-Log "Installer signature status: {0}" -FormatArgs @($sig.Status)
  if ($sig.Status -ne "Valid") { throw "Installer signature is not valid: $($sig.StatusMessage)" }
  if ($null -eq $sig.SignerCertificate -or $sig.SignerCertificate.Subject -notmatch "(^|,\s*)O=Microsoft Corporation(,|$)") {
    throw (Get-Text "UnexpectedSigner")
  }
  Write-Log "Installer signature signer: {0}" -FormatArgs @($sig.SignerCertificate.Subject)

  if (-not $SkipExtraction) {
    if ([string]::IsNullOrWhiteSpace($InnoExtractPath)) { $InnoExtractPath = Get-DefaultInnoExtractPath }
    if ([string]::IsNullOrWhiteSpace($InnoExtractPath)) { $InnoExtractPath = Save-InnoExtract }
    if ([string]::IsNullOrWhiteSpace($InnoExtractPath) -or -not (Test-Path -LiteralPath $InnoExtractPath)) {
      throw (Get-Text "ExtractorMissing")
    }
    $InnoExtractPath = (Resolve-Path -LiteralPath $InnoExtractPath).Path
    Write-Log "Extracting installer payload with {0}" "STEP" -FormatArgs @($InnoExtractPath) -Phase "Extract"
    New-Item -ItemType Directory -Path $ExtractOut -Force | Out-Null
    $extractResult = Invoke-LoggedProcess -FilePath $InnoExtractPath -ArgumentList @("--silent", "--output-dir", $ExtractOut, $InstallerPath)
    if ($extractResult.ExitCode -eq -1073741515) { throw (Get-Text "InnoExtractDllFailure") }
    if ($extractResult.ExitCode -ne 0) { throw "innoextract failed with exit code $($extractResult.ExitCode)" }
  }

  $payloadApp = Join-Path $ExtractOut "app"
  $payloadData = Join-Path $ExtractOut "commonappdata\WindowsAdminCenter"
  $payloadSvc = Join-Path $payloadApp "Service\WindowsAdminCenter.exe"
  if (-not (Test-Path -LiteralPath $payloadSvc)) {
    throw "Extracted payload is incomplete. Missing: $payloadSvc"
  }
  $accountExe = Join-Path $payloadApp 'Service\WindowsAdminCenterAccountManagement.exe'
  if (-not (Test-Path -LiteralPath $accountExe -PathType Leaf)) { throw "Missing Administration Mode service: $accountExe" }
  $adminTemplate = Resolve-WacAdministrationTemplate -PayloadApp $payloadApp
  if ($RefreshInstaller) {
    $installedGateway = Join-Path $InstallDir 'Service\WindowsAdminCenter.exe'
    if (-not (Test-WacUpdateRequired -InstalledGateway $installedGateway -PackageGateway $payloadSvc)) { return }
  }
  # Validate an operator-supplied certificate before touching the running installation.
  if ($CertificateThumbprint) {
    Assert-SuppliedCertificateUsableForWac -Certificate (Get-Item -LiteralPath "Cert:\LocalMachine\My\$CertificateThumbprint")
  }

  if ($PSCmdlet.ShouldProcess($InstallDir, "Install Windows Admin Center")) {
    Assert-WacInstallLayout
    Save-WacRecoveryMarker -Marker $setupMarker -ForUpdate:$RefreshInstaller
    Write-Log "Stopping/removing previous WAC services and bindings" "STEP" -Phase "Cleanup"
    Stop-And-DeleteService $script:ServiceName
    Stop-And-DeleteService $script:AccountServiceName
    Unregister-UpdaterScheduledTask
    Remove-HttpSysBinding -BindingPort $Port

    Write-Log "Copying files" "STEP" -Phase "CopyFiles"
    Install-WacPayload -PayloadApp $payloadApp -PayloadData $payloadData -AdminTemplate $adminTemplate -SetupMarker $setupMarker
    New-Item -ItemType Directory -Path (Join-Path $DataDir "Logs"), (Join-Path $DataDir "Database") -Force | Out-Null
    $configLog = Join-Path $DataDir 'Logs\Configuration.log'
    if (-not (Test-Path -LiteralPath $configLog)) { New-Item -ItemType File -Path $configLog -ErrorAction Stop | Out-Null }

    Assert-WacExecutableTree -Path $InstallDir

    try { New-EventLog -LogName Application -Source "WAC-Configuration" -ErrorAction SilentlyContinue } catch {}

    $cert = Get-OrCreateCertificate
    Write-CertificateDiagnostics -Certificate $cert
    if ($TrustSelfSignedCertificate -and [string]::IsNullOrWhiteSpace($CertificateThumbprint)) {
      Ensure-TrustedCertificate -Certificate $cert
    }
    Grant-CertificatePrivateKeyAcl -Certificate $cert
    Configure-AppSettings -AppSettingsPath (Join-Path $InstallDir "Service\appsettings.json") -Certificate $cert
    Register-HttpSys -Certificate $cert
    Register-Firewall

    if (-not $SkipPsRemoting) {
      Write-Log "Enabling PowerShell remoting" "STEP" -Phase "WinRm"
      Enable-PSRemoting -SkipNetworkProfileCheck -Force
      Set-Service -Name WinRM -StartupType Automatic
      Start-Service -Name WinRM
      Set-WinRmTrustedHostsMode
      Set-WinRmHttpsMode -Certificate $cert
    } else {
      if ($TrustedHostsMode -eq "ConfigureTrustedHosts") {
        Write-Log "Skipping TrustedHosts configuration because PowerShell Remoting step is disabled" "WARN"
      }
      if ($WinRmHttpsMode -eq "Enable") {
        Write-Log "Skipping WinRM HTTPS listener because PowerShell Remoting step is disabled" "WARN"
      }
    }

    Initialize-Database
    if (Copy-UpdaterFiles) {
      Assert-WacExecutableTree -Path (Join-Path $DataDir 'Updater')
      Register-UpdaterScheduledTask
    }
    Register-Services

    Write-Log "Starting WindowsAdminCenter service" "STEP" -Phase "Start"
    Start-Service -Name $script:ServiceName
    $svc = Wait-WacServiceRunning -Name $script:ServiceName
    Write-Log "Service status: {0}" -FormatArgs @($svc.Status)
    if ($svc.Status -ne "Running") {
      throw "WindowsAdminCenter service is not running. Status=$($svc.Status). See $script:LogPath"
    }

    $productVersion = Get-InstallerProductVersion -Path $InstallerPath
    Complete-WacGatewaySetup -Certificate $cert -ProductVersion $productVersion -EnginePath $PSCommandPath
  }

  Write-Host ""
  Write-UserText "Complete"
  Write-UserText "OpenUrl" @($Port)
  Write-UserText "LogPath" @($script:LogPath)
} catch {
  Write-Log "Setup failed: {0}" "ERROR" -FormatArgs @($_.Exception.Message)
  Write-Host ""
  Write-UserText "FailedLog" @($script:LogPath)
  exit 1
} finally {
  try {
    if ($freshDir -and [IO.Directory]::Exists($freshDir)) {
      Assert-WacLocalPath $freshDir
      [IO.Directory]::Delete($freshDir, $true)
    }
  } catch {
    Write-Log 'Could not remove temporary update directory {0}: {1}' 'WARN' -FormatArgs @($freshDir, $_.Exception.Message)
  } finally {
    if ($setupLock) { $setupLock.Dispose() }
  }
}








