Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName PresentationCore

Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class PickerWin32 {
    [DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
}
"@ -ErrorAction SilentlyContinue

# Hide only the attached console window (never the GUI Form!)
try {
    $conHwnd = [PickerWin32]::GetConsoleWindow()
    if ($conHwnd -ne [IntPtr]::Zero) {
        [void][PickerWin32]::ShowWindow($conHwnd, 0)
    }
} catch {}

[System.Windows.Forms.Application]::EnableVisualStyles()

$pluginRoot = Split-Path -Parent $PSScriptRoot
$cfgPath = Join-Path $pluginRoot 'sound-config.json'

# Load existing config
$cfgEnabled = $true
$cfgSoundPath = 'C:\Windows\Media\Windows Notify Messaging.wav'
$cfgVolume = 0.9
if (Test-Path -LiteralPath $cfgPath) {
    try {
        $cfg = [System.IO.File]::ReadAllText($cfgPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($null -ne $cfg.enabled) { $cfgEnabled = [bool]$cfg.enabled }
        if (-not [string]::IsNullOrWhiteSpace($cfg.soundPath)) { $cfgSoundPath = [string]$cfg.soundPath }
        if ($null -ne $cfg.volume) { $cfgVolume = [double]$cfg.volume }
    } catch {}
}

# Build curated + full Windows Media list
$recommended = @(
    @{ file = 'Windows Notify Messaging.wav';          label = '★ 轻快消息音 (Messaging)' },
    @{ file = 'Windows Notify System Generic.wav';     label = '★ 经典系统提示音 (System Generic)' },
    @{ file = 'Windows Notify Calendar.wav';           label = '★ 日程三连音 (Calendar)' },
    @{ file = 'Windows Notify Email.wav';              label = '★ 柔和邮件音 (Email)' },
    @{ file = 'Windows Message Nudge.wav';             label = '★ 轻柔气泡音 (Message Nudge)' },
    @{ file = 'Windows Unlock.wav';                    label = '★ 优雅解锁音 (Unlock)' },
    @{ file = 'Windows Proximity Notification.wav';    label = '★ 现代清脆音 (Proximity)' },
    @{ file = 'chimes.wav';                            label = '★ 清脆风铃音 (Chimes)' },
    @{ file = 'tada.wav';                              label = '★ 经典完成音 (Tada)' },
    @{ file = 'Windows Print complete.wav';            label = '★ 打印完成音 (Print Complete)' }
)

$soundItems = New-Object System.Collections.ArrayList
$seenFiles = @{}

foreach ($r in $recommended) {
    $full = Join-Path 'C:\Windows\Media' $r.file
    if (Test-Path -LiteralPath $full) {
        [void]$soundItems.Add([PSCustomObject]@{ Label = $r.label; Path = $full })
        $seenFiles[$r.file.ToLowerInvariant()] = $true
    }
}

Get-ChildItem 'C:\Windows\Media\*.wav' -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object {
    $key = $_.Name.ToLowerInvariant()
    if (-not $seenFiles.ContainsKey($key)) {
        [void]$soundItems.Add([PSCustomObject]@{ Label = $_.BaseName; Path = $_.FullName })
    }
}

# Colors & Fonts
$bgDark    = [System.Drawing.Color]::FromArgb(24, 24, 27)
$bgPanel   = [System.Drawing.Color]::FromArgb(34, 34, 40)
$bgAccent  = [System.Drawing.Color]::FromArgb(79, 140, 255)
$bgGreen   = [System.Drawing.Color]::FromArgb(34, 197, 94)
$bgMuted   = [System.Drawing.Color]::FromArgb(52, 52, 60)
$fgLight   = [System.Drawing.Color]::FromArgb(244, 244, 245)
$fgSub     = [System.Drawing.Color]::FromArgb(161, 161, 170)

$fontTitle = New-Object System.Drawing.Font('Microsoft YaHei UI', 12, [System.Drawing.FontStyle]::Bold)
$fontMain  = New-Object System.Drawing.Font('Microsoft YaHei UI', 9.5)
$fontSmall = New-Object System.Drawing.Font('Microsoft YaHei UI', 8.5)

# Main Form
$form = New-Object System.Windows.Forms.Form
$form.Text = 'Antigravity 提示音选择器'
$form.Size = New-Object System.Drawing.Size(540, 620)
$form.MinimumSize = New-Object System.Drawing.Size(500, 560)
$form.StartPosition = 'CenterScreen'
$form.BackColor = $bgDark
$form.ForeColor = $fgLight
$form.Font = $fontMain
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false

# Header
$lblTitle = New-Object System.Windows.Forms.Label
$lblTitle.Text = 'Antigravity 任务完成提示音'
$lblTitle.Font = $fontTitle
$lblTitle.ForeColor = $fgLight
$lblTitle.Location = New-Object System.Drawing.Point(20, 16)
$lblTitle.AutoSize = $true
$form.Controls.Add($lblTitle)

$lblHint = New-Object System.Windows.Forms.Label
$lblHint.Text = '单击列表中的任意音效即可直接试听，也支持选择本地 .wav / .mp3 文件'
$lblHint.Font = $fontSmall
$lblHint.ForeColor = $fgSub
$lblHint.Location = New-Object System.Drawing.Point(20, 46)
$lblHint.AutoSize = $true
$form.Controls.Add($lblHint)

# Sound ListBox
$listBox = New-Object System.Windows.Forms.ListBox
$listBox.Location = New-Object System.Drawing.Point(20, 74)
$listBox.Size = New-Object System.Drawing.Size(484, 300)
$listBox.BackColor = $bgPanel
$listBox.ForeColor = $fgLight
$listBox.BorderStyle = 'FixedSingle'
$listBox.ItemHeight = 24
$listBox.Font = $fontMain
foreach ($item in $soundItems) {
    [void]$listBox.Items.Add($item.Label)
}
$form.Controls.Add($listBox)

# Current path display
$lblCurrent = New-Object System.Windows.Forms.Label
$lblCurrent.Text = "当前选择：$cfgSoundPath"
$lblCurrent.Font = $fontSmall
$lblCurrent.ForeColor = $fgSub
$lblCurrent.Location = New-Object System.Drawing.Point(20, 384)
$lblCurrent.Size = New-Object System.Drawing.Size(484, 22)
$lblCurrent.AutoEllipsis = $true
$form.Controls.Add($lblCurrent)

# Browse custom file + Preview + Stop buttons
function New-FlatButton($text, $x, $y, $w, $h, $bgColor) {
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $text
    $b.Location = New-Object System.Drawing.Point($x, $y)
    $b.Size = New-Object System.Drawing.Size($w, $h)
    $b.FlatStyle = 'Flat'
    $b.FlatAppearance.BorderSize = 0
    $b.BackColor = $bgColor
    $b.ForeColor = $fgLight
    $b.Cursor = [System.Windows.Forms.Cursors]::Hand
    return $b
}

$btnPlay   = New-FlatButton '▶ 试听' 20 412 96 34 $bgAccent
$btnStop   = New-FlatButton '■ 停止' 126 412 86 34 $bgMuted
$btnBrowse = New-FlatButton '📁 选择本地音频 (.wav / .mp3)' 222 412 282 34 $bgMuted
$form.Controls.Add($btnPlay)
$form.Controls.Add($btnStop)
$form.Controls.Add($btnBrowse)

# Volume & Mute row
$lblVol = New-Object System.Windows.Forms.Label
$lblVol.Text = "音量：$([int]($cfgVolume * 100))%"
$lblVol.Location = New-Object System.Drawing.Point(20, 464)
$lblVol.Size = New-Object System.Drawing.Size(85, 24)
$form.Controls.Add($lblVol)

$trackVol = New-Object System.Windows.Forms.TrackBar
$trackVol.Location = New-Object System.Drawing.Point(108, 456)
$trackVol.Size = New-Object System.Drawing.Size(210, 40)
$trackVol.Minimum = 0
$trackVol.Maximum = 100
$trackVol.TickFrequency = 10
$trackVol.Value = [Math]::Max(0, [Math]::Min(100, [int]($cfgVolume * 100)))
$trackVol.BackColor = $bgDark
$form.Controls.Add($trackVol)

$chkMute = New-Object System.Windows.Forms.CheckBox
$chkMute.Text = '静音（仅弹窗不响）'
$chkMute.Location = New-Object System.Drawing.Point(336, 462)
$chkMute.AutoSize = $true
$chkMute.ForeColor = $fgLight
$chkMute.Checked = (-not $cfgEnabled)
$form.Controls.Add($chkMute)

# Bottom action buttons
$btnTest = New-FlatButton '🔔 测试弹窗 + 声音' 20 510 232 40 $bgMuted
$btnSave = New-FlatButton '✓ 保存并立即生效' 264 510 240 40 $bgGreen
$form.Controls.Add($btnTest)
$form.Controls.Add($btnSave)

# Status label
$lblStatus = New-Object System.Windows.Forms.Label
$lblStatus.Text = '提示：点选任意条目自动试听，最后记得点“保存并立即生效”'
$lblStatus.Font = $fontSmall
$lblStatus.ForeColor = $fgSub
$lblStatus.Location = New-Object System.Drawing.Point(20, 558)
$lblStatus.Size = New-Object System.Drawing.Size(484, 22)
$form.Controls.Add($lblStatus)

# Shared MediaPlayer for snappy non-overlapping preview
$script:currentPath = $cfgSoundPath
$script:mp = New-Object System.Windows.Media.MediaPlayer
$script:suppressAutoPlay = $true

function Stop-Preview {
    try { $script:mp.Stop(); $script:mp.Close() } catch {}
}

function Play-Preview([string]$filePath) {
    Stop-Preview
    if ([string]::IsNullOrWhiteSpace($filePath) -or -not (Test-Path -LiteralPath $filePath)) {
        $lblStatus.Text = '找不到该音频文件'
        $lblStatus.ForeColor = [System.Drawing.Color]::FromArgb(248, 113, 113)
        return
    }
    try {
        $script:mp.Volume = $trackVol.Value / 100.0
        $script:mp.Open([Uri]$filePath)
        $script:mp.Play()
        $lblStatus.Text = "正在播放：$([System.IO.Path]::GetFileName($filePath))"
        $lblStatus.ForeColor = $fgSub
    } catch {
        $lblStatus.Text = "播放失败：$($_.Exception.Message)"
        $lblStatus.ForeColor = [System.Drawing.Color]::FromArgb(248, 113, 113)
    }
}

# Preselect current sound if in list
for ($i = 0; $i -lt $soundItems.Count; $i++) {
    if ($soundItems[$i].Path.Equals($cfgSoundPath, [System.StringComparison]::OrdinalIgnoreCase)) {
        $listBox.SelectedIndex = $i
        break
    }
}
$script:suppressAutoPlay = $false

# Events
$listBox.Add_SelectedIndexChanged({
    if ($listBox.SelectedIndex -ge 0) {
        $script:currentPath = $soundItems[$listBox.SelectedIndex].Path
        $lblCurrent.Text = "当前选择：$($script:currentPath)"
        if (-not $script:suppressAutoPlay -and -not $chkMute.Checked) {
            Play-Preview $script:currentPath
        }
    }
})

$trackVol.Add_Scroll({
    $lblVol.Text = "音量：$($trackVol.Value)%"
    try { $script:mp.Volume = $trackVol.Value / 100.0 } catch {}
})

$btnPlay.Add_Click({
    Play-Preview $script:currentPath
})

$btnStop.Add_Click({
    Stop-Preview
    $lblStatus.Text = '已停止播放'
    $lblStatus.ForeColor = $fgSub
})

$btnBrowse.Add_Click({
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title = '选择自定义提示音文件'
    $dlg.Filter = '音频文件 (*.wav;*.mp3;*.m4a;*.wma)|*.wav;*.mp3;*.m4a;*.wma|所有文件 (*.*)|*.*'
    if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $script:suppressAutoPlay = $true
        $listBox.ClearSelected()
        $script:suppressAutoPlay = $false
        $script:currentPath = $dlg.FileName
        $lblCurrent.Text = "当前选择：$($script:currentPath)"
        if (-not $chkMute.Checked) {
            Play-Preview $script:currentPath
        }
    }
})

$btnTest.Add_Click({
    try {
        [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
        [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
        $toastXml = @"
<toast>
  <visual>
    <binding template="ToastGeneric">
      <text>任务已完成（测试）</text>
      <text>$([System.Security.SecurityElement]::Escape([System.IO.Path]::GetFileName($script:currentPath)))</text>
    </binding>
  </visual>
  <audio silent="true" />
</toast>
"@
        $xmlDoc = New-Object Windows.Data.Xml.Dom.XmlDocument
        $xmlDoc.LoadXml($toastXml)
        $toast = New-Object Windows.UI.Notifications.ToastNotification $xmlDoc
        $notifier = [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('Antigravity.TaskNotify')
        $notifier.Show($toast)
    } catch {}
    if (-not $chkMute.Checked) {
        Play-Preview $script:currentPath
    }
    $lblStatus.Text = '已发送测试弹窗！'
    $lblStatus.ForeColor = $bgAccent
})

$btnSave.Add_Click({
    try {
        $outObj = [ordered]@{
            enabled   = (-not $chkMute.Checked)
            soundPath = $script:currentPath
            volume    = [Math]::Round($trackVol.Value / 100.0, 2)
        }
        $json = $outObj | ConvertTo-Json -Depth 3
        [System.IO.File]::WriteAllText($cfgPath, $json, (New-Object System.Text.UTF8Encoding $false))
        $lblStatus.Text = '✓ 已保存并立即生效！下次任务完成就会使用这个提示音'
        $lblStatus.ForeColor = $bgGreen
    } catch {
        $lblStatus.Text = "保存失败：$($_.Exception.Message)"
        $lblStatus.ForeColor = [System.Drawing.Color]::FromArgb(248, 113, 113)
    }
})

$form.Add_Shown({
    try {
        [void][PickerWin32]::ShowWindow($form.Handle, 9)
        [void][PickerWin32]::SetForegroundWindow($form.Handle)
    } catch {}
    $form.TopMost = $true
    $form.Activate()
    $form.BringToFront()
    $form.TopMost = $false
})

$form.Add_FormClosing({
    Stop-Preview
})

[void]$form.ShowDialog()
