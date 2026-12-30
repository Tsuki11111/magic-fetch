# 复制 VC++ 运行时 DLL 到 Flutter 发布目录：绿色包不依赖目标机器预装 VC++ Redistributable
# 用法：powershell -ExecutionPolicy Bypass -File scripts\copy_vc_runtime.ps1 -ReleaseDir <Release 目录>
param(
    [Parameter(Mandatory = $true)][string]$ReleaseDir
)
$ErrorActionPreference = "Stop"

if (-not (Test-Path $ReleaseDir)) { throw "未找到发布目录：$ReleaseDir" }

# Flutter runner 与插件导入的 VC++ 运行时 DLL（dumpbin -DEPENDENTS 核对）
$VcRuntimeDlls = @("msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll")

# 定位 Visual Studio 的 VC++ 可再发行组件目录：<VS>\VC\Redist\MSVC\<版本>\x64\Microsoft.VC143.CRT
$RedistRoots = @()
$VsWhere = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
if (Test-Path $VsWhere) {
    foreach ($InstallPath in (& $VsWhere -products * -property installationPath)) {
        if ($InstallPath) { $RedistRoots += (Join-Path $InstallPath "VC\Redist\MSVC") }
    }
}
foreach ($ProgramFiles in @(${env:ProgramFiles(x86)}, $env:ProgramFiles)) {
    if (-not $ProgramFiles) { continue }
    $VsBase = Join-Path $ProgramFiles "Microsoft Visual Studio"
    if (-not (Test-Path $VsBase)) { continue }
    foreach ($YearDir in (Get-ChildItem -Path $VsBase -Directory -ErrorAction SilentlyContinue)) {
        foreach ($EditionDir in (Get-ChildItem -Path $YearDir.FullName -Directory -ErrorAction SilentlyContinue)) {
            $RedistRoots += (Join-Path $EditionDir.FullName "VC\Redist\MSVC")
        }
    }
}

$CrtDir = $null
foreach ($RedistRoot in $RedistRoots) {
    if (-not (Test-Path $RedistRoot)) { continue }
    $VersionDirs = Get-ChildItem -Path $RedistRoot -Directory | Sort-Object Name -Descending
    foreach ($VersionDir in $VersionDirs) {
        $X64Dir = Join-Path $VersionDir.FullName "x64"
        if (-not (Test-Path $X64Dir)) { continue }
        $Candidate = Get-ChildItem -Path $X64Dir -Directory -Filter "Microsoft.VC*.CRT" -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($Candidate) { $CrtDir = $Candidate.FullName; break }
    }
    if ($CrtDir) { break }
}
if (-not $CrtDir) { throw "未找到 Visual Studio 的 VC++ 运行时目录（VC\Redist\MSVC\*\x64\Microsoft.VC143.CRT）；请确认已安装 Visual Studio C++ 桌面开发组件" }

foreach ($Dll in $VcRuntimeDlls) {
    $Source = Join-Path $CrtDir $Dll
    if (-not (Test-Path $Source)) { throw "VC++ 运行时目录缺少 $Dll：$CrtDir" }
    Copy-Item -Force $Source (Join-Path $ReleaseDir $Dll)
}
Write-Host "    已复制 VC++ 运行时 DLL：$($VcRuntimeDlls -join ', ')（来自 $CrtDir）"
