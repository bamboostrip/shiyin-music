#requires -Version 5.1
<#
.SYNOPSIS
    从固定版本的开源 Folia 重建 `assets/folia_embed/` 嵌入渲染包。

.DESCRIPTION
    1. 如未指定 -Upstream，使用项目根目录下的 `.tmp-upstream-folia`（不存在时按固定 commit 浅克隆）。
    2. 把 `tool/folia_embed/` 的嵌入入口复制到上游 `embed/`，不修改上游任何已有文件。
    3. 用上游的 Vite 与插件只构建这个独立入口。
    4. 把产物整理成 Flutter assets：`assets/folia_embed/index.html` + `assets/...`。

    只有升级上游歌词引擎时才需要重新跑本脚本；日常 `flutter build` 直接打包已提交的 assets。
#>
param(
    [string]$Upstream = "",
    [switch]$SkipInstall,
    [switch]$ForceClone
)

$ErrorActionPreference = 'Stop'
$ProjectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$RepoUrl = 'https://github.com/chthollyphile/folia-major.git'
$Commit = '7b3d31c41ac8cafd30279d8c6ba6a087783ac8d9'
if (-not $Upstream) {
    $Upstream = Join-Path $ProjectRoot '.tmp-upstream-folia'
}
if ($ForceClone -and (Test-Path $Upstream)) {
    Remove-Item $Upstream -Recurse -Force
}
if (-not (Test-Path (Join-Path $Upstream '.git'))) {
    Write-Host "[folia-embed] cloning $RepoUrl @ $Commit"
    git clone --no-checkout $RepoUrl $Upstream
    if ($LASTEXITCODE -ne 0) { throw 'git clone failed' }
    git -C $Upstream fetch --depth 1 origin $Commit
    if ($LASTEXITCODE -ne 0) { throw 'git fetch failed' }
    git -C $Upstream checkout --detach $Commit
    if ($LASTEXITCODE -ne 0) { throw 'git checkout failed' }
}

$embedDir = Join-Path $Upstream 'embed'
New-Item -ItemType Directory -Force $embedDir | Out-Null
Copy-Item (Join-Path $PSScriptRoot 'embed.tsx') (Join-Path $embedDir 'embed.tsx') -Force
Copy-Item (Join-Path $PSScriptRoot 'embed.html') (Join-Path $embedDir 'embed.html') -Force
Copy-Item (Join-Path $PSScriptRoot 'vite.config.ts') (Join-Path $embedDir 'vite.config.ts') -Force

if (-not $SkipInstall -and -not (Test-Path (Join-Path $Upstream 'node_modules'))) {
    Write-Host '[folia-embed] installing upstream dependencies (npm ci)'
    Push-Location $Upstream
    try {
        npm ci --no-audit --no-fund
        if ($LASTEXITCODE -ne 0) { throw 'npm ci failed' }
    } finally {
        Pop-Location
    }
}

Push-Location $Upstream
try {
    npx vite build --config embed/vite.config.ts
    if ($LASTEXITCODE -ne 0) { throw 'vite build failed' }
} finally {
    Pop-Location
}

$dist = Join-Path $Upstream 'dist-embed'
$dest = Join-Path $ProjectRoot 'assets\folia_embed'
if (Test-Path $dest) { Remove-Item $dest -Recurse -Force }
New-Item -ItemType Directory -Force $dest | Out-Null
Copy-Item (Join-Path $dist 'assets') (Join-Path $dest 'assets') -Recurse
Copy-Item (Join-Path $dist 'nebbia-strokes.json') (Join-Path $dest 'nebbia-strokes.json')
Copy-Item (Join-Path $dist 'licenses') (Join-Path $dest 'licenses') -Recurse

$html = Get-Content (Join-Path $dist 'embed\embed.html') -Raw -Encoding utf8
$html = $html -replace '\.\./assets/', 'assets/'
Set-Content (Join-Path $dest 'index.html') -Value $html -NoNewline -Encoding utf8
Copy-Item (Join-Path $Upstream 'LICENSE') (Join-Path $dest 'LICENSE-Folia.txt') -Force

$files = Get-ChildItem $dest -Recurse -File
$sizeMb = [math]::Round((($files | Measure-Object Length -Sum).Sum / 1MB), 2)
Write-Host "[folia-embed] done: $($files.Count) files, $sizeMb MB -> assets/folia_embed"
