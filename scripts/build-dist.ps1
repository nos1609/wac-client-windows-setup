[CmdletBinding()]
param(
  [string]$OutputRoot = "",
  [string]$PackageName = "wac-client-windows-setup",
  [switch]$VerifyReleaseChecksum = ($env:WAC_VERIFY_RELEASE_CHECKSUM -eq "true")
)

$ErrorActionPreference = "Stop"

function Resolve-RepoRoot {
  return (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot "..")).Path
}

function Find-BuildPython {
  $probeArgs = @("-I", "-c", "import sys; print(sys.version_info.major, sys.version_info.minor)")
  foreach ($name in @("python3", "python")) {
    foreach ($candidate in (Get-Command -Name $name -CommandType Application -All -ErrorAction SilentlyContinue)) {
      try {
        $version = & $candidate.Source @probeArgs 2>$null
        if ($LASTEXITCODE -eq 0 -and "$version" -match '^3 ([0-9]+)$' -and [int]$Matches[1] -ge 8) {
          return $candidate.Source
        }
      } catch {
        Write-Verbose "Could not run Python version check for $($candidate.Source)."
      }
    }
  }
  throw "Python 3.8 or later is required to build the release ZIP. Checked python3 and python on PATH."
}

function Copy-PackageItem {
  param(
    [Parameter(Mandatory = $true)][string]$RepoRoot,
    [Parameter(Mandatory = $true)][string]$Destination,
    [Parameter(Mandatory = $true)][string]$RelativePath
  )

  $source = Join-Path $RepoRoot $RelativePath
  if (-not (Test-Path -LiteralPath $source)) {
    throw "Required package item is missing: $RelativePath"
  }

  Copy-Item -LiteralPath $source -Destination $Destination -Recurse -Force
}

function Assert-NoForbiddenReleaseFiles {
  param([Parameter(Mandatory = $true)][string]$Path)

  $forbidden = Get-ChildItem -LiteralPath $Path -Recurse -Force -File |
    Where-Object {
      $_.Extension -in @(".exe", ".msi", ".msix", ".appx", ".cab") -or
      $_.FullName -match "\\payload-[^\\]+\\"
    }

  if ($forbidden) {
    $list = ($forbidden | Select-Object -ExpandProperty FullName) -join [Environment]::NewLine
    throw "Release package contains forbidden binary/payload files:$([Environment]::NewLine)$list"
  }
}

$python = Find-BuildPython
$repoRoot = Resolve-RepoRoot
if ([string]::IsNullOrWhiteSpace($OutputRoot)) {
  $OutputRoot = Join-Path $repoRoot "dist"
}
$OutputRoot = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputRoot)

$packageRoot = Join-Path $OutputRoot $PackageName
$zipPath = Join-Path $OutputRoot "$PackageName.zip"
$hashPath = "$zipPath.sha256"

if (Test-Path -LiteralPath $OutputRoot) {
  $resolvedOutput = Resolve-Path -LiteralPath $OutputRoot
  if (-not $resolvedOutput.Path.StartsWith($repoRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw "Refusing to clean output outside repository: $resolvedOutput"
  }
  Remove-Item -LiteralPath $resolvedOutput.Path -Recurse -Force
}

New-Item -ItemType Directory -Path $packageRoot -Force | Out-Null

foreach ($item in @(
  "install-wac.cmd",
  "interactive-installer.ps1",
  "wac-setup-engine.ps1",
  "wac-certificate.ps1",
  "README.md",
  "README.en.md",
  "VERSION",
  "SECURITY.md",
  "SECURITY.en.md",
  "LICENSE",
  "NOTICE.md",
  "NOTICE.en.md",
  "tui"
)) {
  Copy-PackageItem -RepoRoot $repoRoot -Destination $packageRoot -RelativePath $item
}

Assert-NoForbiddenReleaseFiles -Path $packageRoot

$archiveArgs = @((Join-Path $PSScriptRoot "write-release-zip.py"), $packageRoot, $zipPath)
& $python @archiveArgs
if ($LASTEXITCODE -ne 0) { throw "Release ZIP creation failed." }
$hash = Get-FileHash -Algorithm SHA256 -LiteralPath $zipPath
if ($VerifyReleaseChecksum) {
  $expected = (Get-Content -LiteralPath (Join-Path $PSScriptRoot "release-package.sha256") -Raw).Trim()
  if ($expected -notmatch '^[0-9a-fA-F]{64}$' -or $hash.Hash -ne $expected) {
    throw "Release ZIP differs from the reviewed SHA256: $($hash.Hash)"
  }
}
$checksumLine = "{0}  {1}`r`n" -f $hash.Hash, (Split-Path -Leaf $zipPath)
[IO.File]::WriteAllText($hashPath, $checksumLine, [Text.UTF8Encoding]::new($false))

Write-Host ("Package: {0}" -f $packageRoot)
Write-Host ("Zip:     {0}" -f $zipPath)
Write-Host ("SHA256:  {0}" -f $hash.Hash)
