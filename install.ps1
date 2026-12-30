param(
    [string]$TargetDir = (Join-Path $env:USERPROFILE '.gemini\config\plugins\task-done-notify')
)

$ErrorActionPreference = 'Stop'

$srcRoot = $PSScriptRoot
$srcFull = [System.IO.Path]::GetFullPath($srcRoot).TrimEnd('\')
$dstFull = [System.IO.Path]::GetFullPath($TargetDir).TrimEnd('\')

if (-not $srcFull.Equals($dstFull, [System.StringComparison]::OrdinalIgnoreCase)) {
    Write-Host "正在安装插件到：$dstFull" -ForegroundColor Cyan
    New-Item -ItemType Directory -Path $dstFull -Force | Out-Null

    $itemsToCopy = @(
        'plugin.json',
        'hooks.json',
        'notify-config.json',
        'sound-config.json',
        'README.md',
        'README_CN.md',
        'LICENSE',
        'build.ps1',
        '选择提示音.cmd',
        '选择提示音.vbs',
        'assets',
        'scripts',
        'sidecars'
    )

    foreach ($item in $itemsToCopy) {
        $from = Join-Path $srcFull $item
        $to   = Join-Path $dstFull $item
        if (-not (Test-Path -LiteralPath $from)) { continue }
        # Preserve existing user configs if upgrading in place
        if (($item -eq 'notify-config.json' -or $item -eq 'sound-config.json') -and (Test-Path -LiteralPath $to)) {
            Write-Host "保留现有配置：$item" -ForegroundColor DarkGray
            continue
        }
        if (Test-Path -LiteralPath $from -PathType Container) {
            New-Item -ItemType Directory -Path $to -Force | Out-Null
            Get-ChildItem -LiteralPath $from -File -Recurse -Force | ForEach-Object {
                $relativePath = $_.FullName.Substring($from.Length + 1)
                $destinationFile = Join-Path $to $relativePath
                New-Item -ItemType Directory -Path (Split-Path -Parent $destinationFile) -Force | Out-Null
                Copy-Item -LiteralPath $_.FullName -Destination $destinationFile -Force
            }
        } else {
            Copy-Item -LiteralPath $from -Destination $to -Force
        }
    }
}

& (Join-Path $dstFull 'build.ps1') -Register

Write-Host ''
Write-Host '安装完成！' -ForegroundColor Green
Write-Host '• Antigravity 会自动拉起 sidecars/toast-reply 后台服务（若未立即生效，在 Plugins 页切换一次开关即可）。'
Write-Host "• 自定义行为：$dstFull\notify-config.json"
Write-Host "• 自定义提示音：双击 $dstFull\选择提示音.vbs"
