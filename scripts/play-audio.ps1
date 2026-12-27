param(
    [Parameter(Mandatory = $true)]
    [string]$Path,
    [double]$Volume = 0.9,
    [int]$MaxSeconds = 8
)

$ErrorActionPreference = 'SilentlyContinue'
if (-not (Test-Path -LiteralPath $Path)) { exit 0 }

$ext = [System.IO.Path]::GetExtension($Path).ToLowerInvariant()
if ($ext -eq '.wav' -and $Volume -ge 0.99) {
    try {
        $player = New-Object System.Media.SoundPlayer $Path
        $player.PlaySync()
        $player.Dispose()
        exit 0
    } catch {}
}

try {
    Add-Type -AssemblyName PresentationCore
    $mp = New-Object System.Windows.Media.MediaPlayer
    $mp.Volume = [Math]::Max(0.0, [Math]::Min(1.0, $Volume))
    $mp.Open([Uri]$Path)

    $deadline = (Get-Date).AddSeconds(3)
    while (-not $mp.NaturalDuration.HasTimeSpan -and (Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 50
    }

    $durMs = 2500
    if ($mp.NaturalDuration.HasTimeSpan) {
        $durMs = [int][Math]::Min(($MaxSeconds * 1000), [Math]::Ceiling($mp.NaturalDuration.TimeSpan.TotalMilliseconds) + 150)
    }

    $mp.Play()
    Start-Sleep -Milliseconds $durMs
    $mp.Stop()
    $mp.Close()
} catch {
    if ($ext -eq '.wav') {
        try {
            $player = New-Object System.Media.SoundPlayer $Path
            $player.PlaySync()
            $player.Dispose()
        } catch {}
    }
}
exit 0
