# 构建运行环境组件包（ffmpeg 套件 + sidecar 修复包）并生成 Flutter 内置清单
# 用法：powershell -ExecutionPolicy Bypass -File scripts\build_components.ps1 [-FfmpegArchivePath <本地上游 zip>]
param(
    [string]$FfmpegArchivePath = ""
)
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root

# 上游 ffmpeg 锁定版本（BtbN/FFmpeg-Builds）：升级时同步修改这四项并重新跑一次脚本
$FfmpegTag = "autobuild-2026-11-30-12-45"
$FfmpegVersion = "N-129410-g7deb6639f9"
$FfmpegAsset = "ffmpeg-$FfmpegVersion-win64-gpl.zip"
$FfmpegSha256 = "18fbb8bf7aea6afd9defd850778e71f5944131b7cab49f5e32931fe8826a3822"
$UpstreamBaseUrl = "https://github.com/BtbN/FFmpeg-Builds/releases/download/$FfmpegTag"

$Python = Join-Path $Root ".venv\Scripts\python.exe"
if (-not (Test-Path $Python)) { throw "未找到 $Python，请先创建 .venv 并安装 requirements-dev.txt" }

function Read-Version([string]$Path, [string]$Pattern) {
    $text = Get-Content -Raw -Encoding UTF8 $Path
    $match = [regex]::Match($text, $Pattern, [System.Text.RegularExpressions.RegexOptions]::Multiline)
    if (-not $match.Success) { throw "无法从 $Path 读取版本号" }
    return $match.Groups[1].Value
}

Write-Host "[1/3] 校验四处版本号一致"
$PyprojectVersion = Read-Version (Join-Path $Root "pyproject.toml") '^version\s*=\s*"([^"]+)"'
$InitVersion = Read-Version (Join-Path $Root "magic_fetch\__init__.py") '__version__\s*=\s*"([^"]+)"'
$PubspecVersion = Read-Version (Join-Path $Root "app\pubspec.yaml") '^version:\s*([0-9A-Za-z.\-]+)'
if ($PubspecVersion.Contains("+")) { $PubspecVersion = $PubspecVersion.Split("+")[0] }
$DartVersion = Read-Version (Join-Path $Root "app\lib\core\app_version.dart") "appVersion\s*=\s*'([^']+)'"
if (($PyprojectVersion -ne $InitVersion) -or ($PyprojectVersion -ne $PubspecVersion) -or ($PyprojectVersion -ne $DartVersion)) {
    throw "四处版本号不一致：pyproject=$PyprojectVersion __init__=$InitVersion pubspec=$PubspecVersion app_version.dart=$DartVersion"
}
$Version = $PyprojectVersion
Write-Host "    版本号一致：$Version"

Write-Host "[2/3] 准备上游 ffmpeg 压缩包"
$CacheDir = Join-Path $Root "dist\components\cache"
New-Item -ItemType Directory -Path $CacheDir -Force | Out-Null
$UpstreamZip = $null
if ($FfmpegArchivePath) {
    if (-not (Test-Path $FfmpegArchivePath)) { throw "未找到 -FfmpegArchivePath：$FfmpegArchivePath" }
    $UpstreamZip = (Resolve-Path $FfmpegArchivePath).Path
    Write-Host "    使用本地 ffmpeg 压缩包：$UpstreamZip"
} else {
    $Cached = Join-Path $CacheDir $FfmpegAsset
    $CacheValid = $false
    if (Test-Path $Cached) {
        $CacheValid = ((Get-FileHash -Algorithm SHA256 $Cached).Hash.ToLower() -eq $FfmpegSha256)
    }
    if ($CacheValid) {
        $UpstreamZip = $Cached
        Write-Host "    复用已缓存且校验通过的上游压缩包：$Cached"
    } else {
        $Url = "$UpstreamBaseUrl/$FfmpegAsset"
        for ($attempt = 1; $attempt -le 3; $attempt++) {
            Write-Host "    下载上游压缩包（第 $attempt/3 次）：$Url"
            $Tmp = "$Cached.part"
            if (Test-Path $Tmp) { Remove-Item -Force $Tmp }
            # curl 的 stderr 进度/错误在 PS 5.1 里会被当成终止错误，调用期间临时放宽
            $PrevEap = $ErrorActionPreference
            $ErrorActionPreference = "Continue"
            $CurlOutput = & curl.exe -sS -L --fail --connect-timeout 20 --max-time 1800 -o $Tmp $Url 2>&1
            $CurlExit = $LASTEXITCODE
            $ErrorActionPreference = $PrevEap
            if ($CurlOutput) { Write-Host ("    curl: " + (($CurlOutput | Out-String).Trim())) }
            if (($CurlExit -eq 0) -and (Test-Path $Tmp) -and ((Get-FileHash -Algorithm SHA256 $Tmp).Hash.ToLower() -eq $FfmpegSha256)) {
                Move-Item -Force $Tmp $Cached
                $UpstreamZip = $Cached
                break
            }
            Write-Host "    下载失败或校验不符（curl 退出码 $CurlExit），稍后重试"
            if (Test-Path $Tmp) { Remove-Item -Force $Tmp }
            Start-Sleep -Seconds (3 * $attempt)
        }
        if (-not $UpstreamZip) { throw "上游 ffmpeg 压缩包下载失败或 SHA-256 不匹配（期望 $FfmpegSha256）" }
    }
}
$ActualHash = (Get-FileHash -Algorithm SHA256 $UpstreamZip).Hash.ToLower()
if ($ActualHash -ne $FfmpegSha256) {
    throw "上游 ffmpeg 压缩包 SHA-256 不匹配：期望 $FfmpegSha256，实际 $ActualHash"
}

Write-Host "[3/3] 生成组件包与内置清单"
& $Python (Join-Path $Root "scripts\build_components.py") `
    --app-version $Version `
    --ffmpeg-version $FfmpegVersion `
    --ffmpeg-tag $FfmpegTag `
    --ffmpeg-zip $UpstreamZip `
    --sidecar-dir (Join-Path $Root "dist\magic-fetch-server") `
    --dist-dir (Join-Path $Root "dist") `
    --manifest (Join-Path $Root "app\lib\core\components\component_manifest.g.dart")
if ($LASTEXITCODE -ne 0) { throw "组件包构建失败" }

Write-Host "完成：组件包已生成到 dist\，内置清单已写入 app\lib\core\components\component_manifest.g.dart"
Write-Host "    上传 Release 时需要：dist\magic-fetch-ffmpeg-windows-x64-$FfmpegVersion.zip、dist\magic-fetch-server-windows-x64-$Version.zip"
