[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$tracked = & git -C $root ls-files
if ($LASTEXITCODE -ne 0 -or -not $tracked) { throw 'Cannot enumerate the release sources.' }
foreach ($name in $tracked) {
  if ($name -match '(^|/)(tmp|dist|\.codex|\.vscode|payload[^/]*)/|\.(exe|dll|msi|msix|appx|appxbundle|msixbundle|cab|pfx|p12|log|zip)$') {
    throw "Forbidden tracked file: $name"
  }
  if ($name -match '\.ps(m)?1$') {
    $errors = $null
    [Management.Automation.Language.Parser]::ParseFile((Join-Path $root $name), [ref]$null, [ref]$errors) | Out-Null
    if ($errors.Count) { throw $errors[0] }
  }
}
Import-Module Pester -MinimumVersion 6.2 -ErrorAction Stop
$portableTests = @('WacInstaller.Tests.ps1', 'WacMaintenance.Tests.ps1', 'WacPackage.Tests.ps1') |
  ForEach-Object { Join-Path (Join-Path $root 'tests') $_ }
$result = Invoke-Pester -Path $portableTests -PassThru
if ($result.Result -ne 'Passed' -or $result.PassedCount -eq 0) {
  throw "Portable WAC tests did not pass: $($result.Result)"
}

# The reusable workflow requires a clean checkout before and after the job.
$work = Join-Path ([IO.Path]::GetTempPath()) ('wac-build-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
try {
  # A relative output path must follow the PowerShell location, including for the checksum.
  Push-Location -LiteralPath $work
  try {
    & (Join-Path $PSScriptRoot 'build-dist.ps1') -OutputRoot 'dist'
  } finally { Pop-Location }
  $zip = Join-Path (Join-Path $work 'dist') 'wac-client-windows-setup.zip'
  $expected = ((Get-Content -LiteralPath "$zip.sha256" -Raw).Trim() -split '\s+')[0]
  if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ne $expected) {
    throw 'Release archive SHA256 mismatch.'
  }
  $expectedFiles = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'package-files.txt')
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  $archive = [IO.Compression.ZipFile]::OpenRead($zip)
  try {
    $files = @($archive.Entries | Where-Object Name | ForEach-Object { $_.FullName.Replace('\','/') })
    if (Compare-Object $expectedFiles $files) { throw 'Release archive contents do not match the public package.' }
  } finally { $archive.Dispose() }
} finally {
  if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force }
}
