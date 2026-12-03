Describe 'Release ZIP packaging' {
  It 'builds the ZIP when the first python3 on PATH cannot run Python' {
    $build = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/build-dist.ps1'
    $bin = New-Item -ItemType Directory -Path (Join-Path $TestDrive 'bin')
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
      [IO.File]::WriteAllText((Join-Path $bin.FullName 'python3.cmd'), "@exit /b 127`r`n")
    } else {
      $falseCommand = Get-Command false -CommandType Application | Select-Object -First 1
      New-Item -ItemType SymbolicLink -Path (Join-Path $bin.FullName 'python3') -Target $falseCommand.Source | Out-Null
    }

    $previousPath = $env:PATH
    try {
      $env:PATH = $bin.FullName + [IO.Path]::PathSeparator + $previousPath
      $first = Get-Command python3 -CommandType Application | Select-Object -First 1
      (Split-Path -Parent $first.Source) | Should -Be $bin.FullName
      $output = Join-Path $TestDrive 'dist'
      & $build -OutputRoot $output
      $archive = Join-Path $output 'wac-client-windows-setup.zip'
      $hash = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash
      [IO.File]::ReadAllText("$archive.sha256") | Should -Be "$hash  wac-client-windows-setup.zip`r`n"

      Add-Type -AssemblyName System.IO.Compression.FileSystem
      $zip = [IO.Compression.ZipFile]::OpenRead($archive)
      try {
        $entries = $zip.Entries | ForEach-Object { $_.FullName.Replace('\', '/') }
        ($entries -match '(^|/)WindowsAdminCenter[^/]*\.(exe|msi)$') | Should -BeNullOrEmpty
        ($entries -match '(^|/)payload(?:-[^/]+)?/') | Should -BeNullOrEmpty
      } finally { $zip.Dispose() }
    } finally {
      $env:PATH = $previousPath
    }
  }
}
