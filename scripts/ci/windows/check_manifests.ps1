$ErrorActionPreference = 'Stop'
gh release download v1.29.380 --repo microsoft/winget-cli --pattern Microsoft.DesktopAppInstaller_8wekyb3d8bbwe.msixbundle --dir "$env:RUNNER_TEMP/winget"
if ($LASTEXITCODE -ne 0) { throw "WinGet download failed" }
$bundle = "$env:RUNNER_TEMP/winget/Microsoft.DesktopAppInstaller_8wekyb3d8bbwe.msixbundle"
$unpacked = "$env:RUNNER_TEMP/winget/bundle"
[System.IO.Compression.ZipFile]::ExtractToDirectory($bundle, $unpacked)
$packages = @(Get-ChildItem "$unpacked/*_x64.msix")
if ($packages.Count -ne 1) { throw "Expected one x64 WinGet package" }
[System.IO.Compression.ZipFile]::ExtractToDirectory($packages[0].FullName, "$env:RUNNER_TEMP/winget/cli")
& "$env:RUNNER_TEMP/winget/cli/winget.exe" --version
if ($LASTEXITCODE -ne 0) { throw "WinGet startup failed" }
& "$env:RUNNER_TEMP/winget/cli/winget.exe" validate --manifest "$env:RUNNER_TEMP/distribution-fixtures/winget/manifests/l/Lingyan000/FluxDO/1.0.0"
if ($LASTEXITCODE -ne 0) { throw "WinGet manifest validation failed" }
