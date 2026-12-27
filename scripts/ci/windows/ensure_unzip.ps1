# Git for Windows 不再附带 unzip。Flutter SDK 缓存未命中时仍需要它。
$ErrorActionPreference = 'Stop'
if (-not (Get-Command unzip -ErrorAction SilentlyContinue)) {
    choco install unzip -y --no-progress
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    'C:\ProgramData\chocolatey\bin' | Out-File -FilePath $env:GITHUB_PATH -Encoding utf8 -Append
}
