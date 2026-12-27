param(
    [switch]$Register
)

$ErrorActionPreference = 'Stop'

$fw = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319'
$csc = Join-Path $fw 'csc.exe'
if (-not (Test-Path -LiteralPath $csc)) {
    throw "未找到 Windows 内置 .NET Framework 编译器：$csc"
}

$sidecarDir = Join-Path $PSScriptRoot 'sidecars\toast-reply'
$srcFile = Join-Path $sidecarDir 'ToastReplyHost.cs'
$tmpExe  = Join-Path $sidecarDir 'ToastReplyHost.new.exe'
$outExe  = Join-Path $sidecarDir 'ToastReplyHost.exe'

Write-Host '[1/2] 正在编译 ToastReplyHost.exe ...' -ForegroundColor Cyan
& $csc /nologo /target:winexe /optimize+ `
    /r:"$fw\WPF\PresentationFramework.dll" `
    /r:"$fw\WPF\PresentationCore.dll" `
    /r:"$fw\WPF\WindowsBase.dll" `
    /r:"$fw\System.Xaml.dll" `
    /r:"$fw\System.Web.Extensions.dll" `
    /out:"$tmpExe" "$srcFile"

if ($LASTEXITCODE -ne 0) {
    throw "编译失败（ExitCode=$LASTEXITCODE）"
}

# Stop existing sidecar cleanly before swapping binary; Antigravity will auto-restart it
$running = Get-Process ToastReplyHost -ErrorAction SilentlyContinue
if ($running) {
    $running | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 300
}

Move-Item -LiteralPath $tmpExe -Destination $outExe -Force
Write-Host "[2/2] 编译完成：$outExe" -ForegroundColor Green

if ($Register) {
    & $outExe --register-only
    Write-Host '已注册用户级 Windows 通知 AUMID 与 COM 回调。' -ForegroundColor Green
}
