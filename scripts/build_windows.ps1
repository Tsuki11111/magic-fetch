# 构建 Windows 绿色包：PyInstaller sidecar + Flutter release + 合并 + zip
# 用法：powershell -ExecutionPolicy Bypass -File scripts\build_windows.ps1
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root

$Python = Join-Path $Root ".venv\Scripts\python.exe"
if (-not (Test-Path $Python)) { throw "未找到 $Python，请先创建 .venv 并安装 requirements-dev.txt" }

Write-Host "[1/6] 构建 Python sidecar（PyInstaller onedir + windowed）"
& $Python -m PyInstaller --noconfirm --clean packaging\server.spec
if ($LASTEXITCODE -ne 0) { throw "PyInstaller 构建失败" }

Write-Host "[2/6] 构建运行环境组件包并生成 Flutter 内置清单"
& (Join-Path $Root "scripts\build_components.ps1")
if ($LASTEXITCODE -ne 0) { throw "运行环境组件包构建失败" }

Write-Host "[3/6] 构建 Flutter Windows release"
$Flutter = Get-Command flutter -ErrorAction SilentlyContinue
if (-not $Flutter -and (Test-Path "D:\flutter-sdk\flutter\bin\flutter.bat")) {
    $Flutter = "D:\flutter-sdk\flutter\bin\flutter.bat"
}
if (-not $Flutter) { throw "未找到 flutter 命令，请把 Flutter SDK 的 bin 目录加入 PATH" }
if (-not $env:PUB_HOSTED_URL) { $env:PUB_HOSTED_URL = "https://pub.flutter-io.cn" }
if (-not $env:FLUTTER_STORAGE_BASE_URL) { $env:FLUTTER_STORAGE_BASE_URL = "https://storage.flutter-io.cn" }

$ReleaseDir = Join-Path $Root "app\build\windows\x64\runner\Release"
$BuildAppDir = Join-Path $Root "app"
$TempBuildRoot = $null

# MSBuild 的自定义生成步骤无法正确处理含中文的绝对路径：
# 路径含非 ASCII 字符时，把 app 源码复制到纯 ASCII 临时目录构建，再把产物拷回
if ($Root -match '[^\x00-\x7F]') {
    $TempBuildRoot = Join-Path $env:TEMP "magic-fetch-build"
    if (Test-Path $TempBuildRoot) { Remove-Item -Recurse -Force $TempBuildRoot }
    New-Item -ItemType Directory -Path $TempBuildRoot | Out-Null
    $BuildAppDir = Join-Path $TempBuildRoot "app"
    robocopy (Join-Path $Root "app") $BuildAppDir /E /XD build .dart_tool /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "复制 Flutter 工程到临时目录失败" }
    $global:LASTEXITCODE = 0
    Write-Host "    项目路径含非 ASCII 字符，Flutter 构建改在临时目录进行：$BuildAppDir"
}

try {
    Push-Location $BuildAppDir
    try {
        & $Flutter pub get
        if ($LASTEXITCODE -ne 0) { throw "flutter pub get 失败" }
        & $Flutter build windows --release
        if ($LASTEXITCODE -ne 0) { throw "Flutter 构建失败" }
    } finally {
        Pop-Location
    }
    if ($TempBuildRoot) {
        $TempRelease = Join-Path $BuildAppDir "build\windows\x64\runner\Release"
        if (Test-Path $ReleaseDir) { Remove-Item -Recurse -Force $ReleaseDir }
        New-Item -ItemType Directory -Path (Split-Path -Parent $ReleaseDir) -Force | Out-Null
        Copy-Item -Recurse $TempRelease $ReleaseDir
    }
} finally {
    if ($TempBuildRoot -and (Test-Path $TempBuildRoot)) {
        Remove-Item -Recurse -Force $TempBuildRoot -ErrorAction SilentlyContinue
    }
}

if (-not (Test-Path $ReleaseDir)) { throw "未找到 Flutter 产物目录：$ReleaseDir" }

Write-Host "[4/6] 复制 VC++ 运行时 DLL 到发布目录"
& (Join-Path $Root "scripts\copy_vc_runtime.ps1") -ReleaseDir $ReleaseDir

$SidecarTarget = Join-Path $ReleaseDir "sidecar"
Write-Host "[5/6] 拷贝 sidecar 到 $SidecarTarget"
if (Test-Path $SidecarTarget) { Remove-Item -Recurse -Force $SidecarTarget }
Copy-Item -Recurse (Join-Path $Root "dist\magic-fetch-server") $SidecarTarget

Write-Host "[6/6] 打包 zip"
$Zip = Join-Path $Root "dist\magic-fetch-windows-x64.zip"
if (Test-Path $Zip) { Remove-Item -Force $Zip }
Compress-Archive -Path (Join-Path $ReleaseDir "*") -DestinationPath $Zip
$SizeMb = [math]::Round((Get-Item $Zip).Length / 1MB, 1)
Write-Host "完成：$Zip（$SizeMb MB）"
