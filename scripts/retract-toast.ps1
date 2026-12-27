param(
    [Parameter(Mandatory = $true)][string]$AppId,
    [Parameter(Mandatory = $true)][string]$Tag,
    [Parameter(Mandatory = $true)][string]$Group,
    [Parameter(Mandatory = $true)][string]$Nonce,
    [Parameter(Mandatory = $true)][string]$NoncePath,
    [Parameter(Mandatory = $true)][string]$XmlPath,
    [int]$DelaySeconds = 15
)

$ErrorActionPreference = 'SilentlyContinue'

function Test-UserFocusedOnToast {
    try {
        if (-not ('AgyToastFgCheck' -as [type])) {
            Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class AgyToastFgCheck {
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    public static uint GetFgPid() {
        IntPtr h = GetForegroundWindow();
        if (h == IntPtr.Zero) return 0;
        uint pid;
        GetWindowThreadProcessId(h, out pid);
        return pid;
    }
}
"@
        }
        $fgPid = [AgyToastFgCheck]::GetFgPid()
        if ($fgPid -eq 0) { return $false }
        $p = Get-Process -Id ([int]$fgPid) -ErrorAction SilentlyContinue
        if ($null -ne $p -and ($p.ProcessName -eq 'ShellExperienceHost' -or $p.ProcessName -eq 'ShellHost')) {
            return $true
        }
    } catch {}
    return $false
}

try {
    if ($DelaySeconds -gt 0) {
        Start-Sleep -Seconds $DelaySeconds
    }

    # If the user is actively typing in the toast input box, wait until they finish (up to 30s)
    $waited = 0
    while ($waited -lt 30 -and (Test-UserFocusedOnToast)) {
        Start-Sleep -Seconds 1
        $waited++
    }

    # Abort if a newer toast has already superseded this one
    if (Test-Path -LiteralPath $NoncePath) {
        $currentNonce = ([System.IO.File]::ReadAllText($NoncePath, [System.Text.Encoding]::UTF8)).Trim()
        if ($currentNonce -ne $Nonce) {
            return
        }
    }

    [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
    [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null

    # Check if the toast is still present (if the user already replied or dismissed it, do nothing)
    $stillExists = $false
    try {
        $hist = [Windows.UI.Notifications.ToastNotificationManager]::History.GetHistory($AppId)
        foreach ($item in $hist) {
            if ($item.Tag -eq $Tag -and $item.Group -eq $Group) {
                $stillExists = $true
                break
            }
        }
    } catch {
        $stillExists = $true
    }

    if (-not $stillExists) { return }

    # Remove live on-screen banner
    [Windows.UI.Notifications.ToastNotificationManager]::History.Remove($Tag, $Group, $AppId)

    # Re-insert silently into Notification Center (SuppressPopup = true) so it retracts like native Windows toast
    if (Test-Path -LiteralPath $XmlPath) {
        $xmlText = [System.IO.File]::ReadAllText($XmlPath, [System.Text.Encoding]::UTF8)
        if (-not [string]::IsNullOrWhiteSpace($xmlText)) {
            $xmlDoc = New-Object Windows.Data.Xml.Dom.XmlDocument
            $xmlDoc.LoadXml($xmlText)
            $silentToast = New-Object Windows.UI.Notifications.ToastNotification $xmlDoc
            $silentToast.Tag = $Tag
            $silentToast.Group = $Group
            $silentToast.SuppressPopup = $true
            $notifier = [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($AppId)
            $notifier.Show($silentToast)
        }
    }
} finally {
    try {
        if (Test-Path -LiteralPath $XmlPath) {
            Remove-Item -LiteralPath $XmlPath -Force -ErrorAction SilentlyContinue
        }
    } catch {}
}
