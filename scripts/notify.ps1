$ErrorActionPreference = 'SilentlyContinue'

try {
    [Console]::InputEncoding = [System.Text.Encoding]::UTF8
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
} catch {}

$rawInput = ''
try {
    if ([Console]::IsInputRedirected) {
        $rawInput = [Console]::In.ReadToEnd()
    }
} catch {}

$payload = $null
if (-not [string]::IsNullOrWhiteSpace($rawInput)) {
    try {
        $payload = $rawInput | ConvertFrom-Json
    } catch {}
}

function Load-NotifyConfig {
    param([string]$PluginRoot)
    $defaults = [PSCustomObject]@{
        uiMode                            = 'fluent-card'
        skipWhenActiveConversationFocused = $true
        skipWhenAnyAntigravityFocused     = $false
        smartReplyMode                    = $true
        alwaysShowReplyBox                = $true
        pinWhenNeedsReply                 = $true
        autoRetractSeconds                = 15
    }
    $cfgPath = Join-Path $PluginRoot 'notify-config.json'
    if (Test-Path -LiteralPath $cfgPath) {
        try {
            $loaded = [System.IO.File]::ReadAllText($cfgPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            if ($null -ne $loaded) {
                if (-not [string]::IsNullOrWhiteSpace($loaded.uiMode)) {
                    $m = ([string]$loaded.uiMode).ToLowerInvariant()
                    if ($m -eq 'fluent-card' -or $m -eq 'native-toast') {
                        $defaults.uiMode = $m
                    }
                }
                foreach ($prop in @('skipWhenActiveConversationFocused', 'skipWhenAnyAntigravityFocused', 'smartReplyMode', 'alwaysShowReplyBox', 'pinWhenNeedsReply')) {
                    if ($null -ne $loaded.$prop) {
                        $defaults.$prop = [bool]$loaded.$prop
                    }
                }
                if ($null -ne $loaded.autoRetractSeconds) {
                    $sec = [int]$loaded.autoRetractSeconds
                    if ($sec -ge 3 -and $sec -le 60) {
                        $defaults.autoRetractSeconds = $sec
                    }
                }
            }
        } catch {}
    }
    return $defaults
}

function Get-ForegroundWindowInfo {
    try {
        if (-not ('AgyWin32Fg' -as [type])) {
            Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class AgyWin32Fg {
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder sb, int maxCount);
    public static uint GetFgPid() {
        IntPtr h = GetForegroundWindow();
        if (h == IntPtr.Zero) return 0;
        uint pid;
        GetWindowThreadProcessId(h, out pid);
        return pid;
    }
    public static string GetFgTitle() {
        IntPtr h = GetForegroundWindow();
        if (h == IntPtr.Zero) return "";
        var sb = new StringBuilder(512);
        GetWindowText(h, sb, sb.Capacity);
        return sb.ToString();
    }
}
"@
        }
        $fgPid = [AgyWin32Fg]::GetFgPid()
        if ($fgPid -eq 0) { return $null }
        $proc = Get-Process -Id ([int]$fgPid) -ErrorAction SilentlyContinue
        $fgTitle = [AgyWin32Fg]::GetFgTitle()
        return [PSCustomObject]@{
            Pid         = [int]$fgPid
            ProcessName = if ($null -ne $proc) { [string]$proc.ProcessName } else { '' }
            Title       = if ($null -ne $fgTitle) { $fgTitle.Trim() } else { '' }
        }
    } catch {
        return $null
    }
}

function Test-ShouldSkipForForeground {
    param(
        [object]$NotifyCfg,
        [string]$ConvTitle
    )
    if (-not $NotifyCfg.skipWhenAnyAntigravityFocused -and -not $NotifyCfg.skipWhenActiveConversationFocused) {
        return $false
    }
    $fg = Get-ForegroundWindowInfo
    if ($null -eq $fg) { return $false }
    if ($fg.ProcessName -ne 'Antigravity') { return $false }

    if ($NotifyCfg.skipWhenAnyAntigravityFocused) {
        return $true
    }

    if ($NotifyCfg.skipWhenActiveConversationFocused -and -not [string]::IsNullOrWhiteSpace($ConvTitle) -and -not [string]::IsNullOrWhiteSpace($fg.Title)) {
        $rawWin = $fg.Title.Trim()
        $convT = $ConvTitle.Trim()
        $wasTrunc = ($rawWin -match '(\.\.\.|…)\s*$')

        # Antigravity truncates window title at ~25 chars + "...", e.g. "Wallpaper Engine 导入华为平板 -..."
        $winMain = $rawWin
        $sepIdx = $rawWin.IndexOf(' - ')
        if ($sepIdx -gt 0) {
            $winMain = $rawWin.Substring(0, $sepIdx).Trim()
        }

        $cleanMain = ($winMain -replace '(\.\.\.|…)+\s*$', '').Trim()
        if ($wasTrunc) { $cleanMain = ($cleanMain -replace '\s+[-—–]\s*$', '').Trim() }

        $cleanRaw = ($rawWin -replace '(\.\.\.|…)+\s*$', '').Trim()
        if ($wasTrunc) { $cleanRaw = ($cleanRaw -replace '\s+[-—–]\s*$', '').Trim() }

        if ($cleanMain.Equals($convT, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
        if ($cleanRaw.Equals($convT, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
        if ($rawWin.StartsWith("$convT - ", [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
        if ($wasTrunc -and $rawWin.StartsWith("$convT -", [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
        if ($wasTrunc -and $cleanMain.Length -ge 4 -and $convT.StartsWith($cleanMain, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
        if ($wasTrunc -and $cleanRaw.Length -ge 4 -and $convT.StartsWith($cleanRaw, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }

    return $false
}

function Decode-PbtxtString {
    param([string]$Raw)
    if ([string]::IsNullOrEmpty($Raw)) { return '' }
    $bytes = New-Object System.Collections.Generic.List[byte]
    $i = 0
    while ($i -lt $Raw.Length) {
        if ($Raw[$i] -eq '\' -and ($i + 1) -lt $Raw.Length) {
            $next = $Raw[$i + 1]
            if ($next -ge '0' -and $next -le '7' -and ($i + 3) -lt $Raw.Length) {
                $oct = $Raw.Substring($i + 1, 3)
                if ($oct -match '^[0-7]{3}$') {
                    $bytes.Add([Convert]::ToByte($oct, 8))
                    $i += 4
                    continue
                }
            }
            switch ($next) {
                'n' { $bytes.Add(10) }
                'r' { $bytes.Add(13) }
                't' { $bytes.Add(9) }
                '"' { $bytes.Add(34) }
                '\' { $bytes.Add(92) }
                default {
                    foreach ($b in [System.Text.Encoding]::UTF8.GetBytes([string]$next)) { $bytes.Add($b) }
                }
            }
            $i += 2
        } else {
            foreach ($b in [System.Text.Encoding]::UTF8.GetBytes([string]$Raw[$i])) { $bytes.Add($b) }
            $i += 1
        }
    }
    return [System.Text.Encoding]::UTF8.GetString($bytes.ToArray())
}

function Get-ConversationInfo {
    param(
        [string]$ConvId,
        [int]$HostPort = 0,
        [string]$HostToken = ''
    )
    $info = [PSCustomObject]@{
        Title      = ''
        IsSubagent = $false
        Tags       = @()
    }
    if ([string]::IsNullOrWhiteSpace($ConvId)) { return $info }

    # 1) Best path: ask running ToastReplyHost sidecar (it always holds valid LS_ADDRESS + CSRF_TOKEN!)
    if ($HostPort -gt 0 -and -not [string]::IsNullOrWhiteSpace($HostToken)) {
        try {
            $encId = [Uri]::EscapeDataString($ConvId)
            $req = [System.Net.HttpWebRequest]::Create("http://127.0.0.1:$HostPort/conv-info?convId=$encId")
            $req.Proxy = $null
            $req.Method = 'GET'
            $req.Timeout = 1500
            $req.Headers.Add('X-Toast-Token', $HostToken)
            $resp = $req.GetResponse()
            $reader = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
            $text = $reader.ReadToEnd()
            $reader.Close()
            $resp.Close()
            $dto = $text | ConvertFrom-Json
            if ($null -ne $dto -and $dto.ok) {
                $info.IsSubagent = [bool]$dto.isSubagent
                if (-not [string]::IsNullOrWhiteSpace($dto.title)) {
                    $info.Title = ([string]$dto.title).Trim()
                } elseif (-not [string]::IsNullOrWhiteSpace($dto.summary)) {
                    $info.Title = ([string]$dto.summary).Trim()
                }
                return $info
            }
        } catch {}
    }

    # 2) Direct env fallback if Stop hook has LS_ADDRESS + CSRF_TOKEN
    $rootId = $env:ANTIGRAVITY_ROOT_CONVERSATION_ID
    $envConvId = $env:ANTIGRAVITY_CONVERSATION_ID
    if (-not [string]::IsNullOrWhiteSpace($rootId) -and -not [string]::IsNullOrWhiteSpace($envConvId) -and $envConvId.Equals($ConvId, [System.StringComparison]::OrdinalIgnoreCase) -and -not $rootId.Equals($ConvId, [System.StringComparison]::OrdinalIgnoreCase)) {
        $info.IsSubagent = $true
    }

    $addr = $env:ANTIGRAVITY_LS_ADDRESS
    $token = $env:ANTIGRAVITY_CSRF_TOKEN
    if (-not [string]::IsNullOrWhiteSpace($addr) -and -not [string]::IsNullOrWhiteSpace($token)) {
        try {
            $safeAddr = $addr -replace '^localhost:', '127.0.0.1:'
            $json = (@{ conversationId = $ConvId } | ConvertTo-Json -Compress)
            $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
            $req = [System.Net.HttpWebRequest]::Create("http://$safeAddr/product.v1.ConversationService/GetConversation")
            $req.Proxy = $null
            $req.Method = 'POST'
            $req.ContentType = 'application/json'
            $req.Timeout = 1500
            $req.Headers.Add('Connect-Protocol-Version', '1')
            $req.Headers.Add('x-antigravity-csrf-token', $token)
            $req.ContentLength = $bytes.Length
            $stream = $req.GetRequestStream()
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Close()
            $resp = $req.GetResponse()
            $reader = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
            $text = $reader.ReadToEnd()
            $reader.Close()
            $resp.Close()
            $conv = $text | ConvertFrom-Json
            if ($null -ne $conv) {
                if ($null -ne $conv.metadata) {
                    $info.IsSubagent = (-not [string]::IsNullOrWhiteSpace($conv.metadata.parentConversationId))
                    if ($null -ne $conv.metadata.tags) {
                        $info.Tags = @($conv.metadata.tags)
                    }
                }
                if ($null -ne $conv.annotations -and -not [string]::IsNullOrWhiteSpace($conv.annotations.title)) {
                    $info.Title = ([string]$conv.annotations.title).Trim()
                } elseif ($null -ne $conv.state -and -not [string]::IsNullOrWhiteSpace($conv.state.summary)) {
                    $info.Title = ([string]$conv.state.summary).Trim()
                }
            }
        } catch {}
    }

    if ([string]::IsNullOrWhiteSpace($info.Title)) {
        try {
            $pbPath = Join-Path $env:USERPROFILE ".gemini\antigravity\annotations\$ConvId.pbtxt"
            if (Test-Path -LiteralPath $pbPath) {
                $pbText = [System.IO.File]::ReadAllText($pbPath, [System.Text.Encoding]::UTF8)
                if ($pbText -match 'title:\s*"((?:\\.|[^"\\])*)"') {
                    $decoded = (Decode-PbtxtString -Raw $Matches[1]).Trim()
                    if (-not [string]::IsNullOrWhiteSpace($decoded)) {
                        $info.Title = $decoded
                    }
                }
            }
        } catch {}
    }

    return $info
}

function Clean-InlineMarkdown {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return '' }
    # Convert [label](url) -> label
    $s = [regex]::Replace($Text, '\[([^\]]+)\]\([^\)]+\)', '$1')
    # Strip local file URIs completely, but shorten web URLs to clean host/path (e.g. example.com)
    $s = [regex]::Replace($s, 'file:///\S+', '')
    $s = [regex]::Replace($s, 'https?://([a-zA-Z0-9\.\-]+(?:/[^\s，,。；;）\)]{1,24})?)\S*', '$1')
    $s = $s -replace '\*\*|__|~~|`', ''
    $s = ([regex]::Replace($s, '\s+', ' ')).Trim()
    # Clean stray spaces before Chinese punctuation left behind after removing parentheticals
    $s = [regex]::Replace($s, '\s+([，。！？；：、])', '$1')
    return $s
}

function Trim-AtBoundary {
    param([string]$Text, [int]$MaxLen = 54)
    if ([string]::IsNullOrWhiteSpace($Text)) { return '' }
    $s = $Text.Trim()
    if ($s.Length -le $MaxLen) { return $s }

    # Prefer cutting at sentence punctuation or em-dash cleanly
    $sub = $s.Substring(0, $MaxLen)
    $m = [regex]::Match($sub, '^(.{14,}?[。！？；!?;])')
    if ($m.Success) {
        return $m.Groups[1].Value.Trim()
    }
    $mDash = [regex]::Match($sub, '^(.{14,}?)——')
    if ($mDash.Success) {
        return $mDash.Groups[1].Value.Trim()
    }
    $m2 = [regex]::Match($sub, '^(.{16,})[，,、：:\-\s]')
    if ($m2.Success) {
        return $m2.Groups[1].Value.TrimEnd('，', ',', '、', '：', ':', '-') + '…'
    }
    return $sub.TrimEnd() + '…'
}

function Get-LatestAssistantReplyRaw {
    param([string]$TranscriptPath, [string]$ConvId)

    $candidates = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($TranscriptPath)) {
        $candidates.Add($TranscriptPath)
    }
    if (-not [string]::IsNullOrWhiteSpace($ConvId)) {
        $fallbackPath = Join-Path $env:USERPROFILE ".gemini\antigravity\brain\$ConvId\.system_generated\logs\transcript.jsonl"
        if (-not $candidates.Contains($fallbackPath)) {
            $candidates.Add($fallbackPath)
        }
    }

    foreach ($path in $candidates) {
        if (-not (Test-Path -LiteralPath $path)) { continue }
        try {
            $lines = Get-Content -LiteralPath $path -Encoding UTF8 -Tail 200
            if ($null -eq $lines) { continue }
            $arr = @($lines)
            for ($i = $arr.Length - 1; $i -ge 0; $i--) {
                $line = $arr[$i]
                if ([string]::IsNullOrWhiteSpace($line)) { continue }
                if ($line -notmatch '"PLANNER_RESPONSE"') { continue }
                try {
                    $entry = $line | ConvertFrom-Json
                    if ($null -ne $entry -and $entry.type -eq 'PLANNER_RESPONSE' -and -not [string]::IsNullOrWhiteSpace($entry.content)) {
                        return [string]$entry.content
                    }
                } catch {}
            }
        } catch {}
    }

    return ''
}

function Test-ReplyNeedsUserInput {
    param(
        [string]$RawReply,
        [string]$Reason
    )
    if ($Reason -eq 'ERROR' -or $Reason -eq 'MAX_INVOCATIONS' -or $Reason -eq 'MAX_FORCED_INVOCATIONS' -or $Reason -eq 'MAX_TOKEN_BUDGET_EXCEEDED') {
        return $true
    }
    if ([string]::IsNullOrWhiteSpace($RawReply)) {
        return $false
    }

    $s = $RawReply -replace "`r`n", "`n"
    $s = [regex]::Replace($s, '```[\s\S]*?```', ' ')
    $s = [regex]::Replace($s, 'https?://\S+', ' ')
    $s = [regex]::Replace($s, 'file:///\S+', ' ')
    $s = $s.Trim()
    if ([string]::IsNullOrWhiteSpace($s)) { return $false }

    $tail = if ($s.Length -gt 240) { $s.Substring($s.Length - 240) } else { $s }
    $lastPara = ($tail -split "`n\s*`n")[-1].Trim()
    if ([string]::IsNullOrWhiteSpace($lastPara)) { $lastPara = $tail }

    $politeOnly = '(如果|如有).{0,14}(问题|需要|疑问).{0,10}(告诉我|跟我说|再说|联系|找我)|随时(告诉我|跟我说|说)|let me know if you need'

    # Check only the final 2 sentences of the closing paragraph to avoid mid-paragraph rhetorical false positives
    $tailSents = @([regex]::Split($lastPara, '(?<=[。！？!?])\s*') | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $checkSpan = if ($tailSents.Count -ge 2) { ($tailSents[-2..-1] -join ' ').Trim() } else { $lastPara }

    if ($checkSpan -match '[？\?]' -and -not ($checkSpan -match $politeOnly)) {
        return $true
    }

    $askPattern = '(要不要(我|继续|先|帮你|把|改|加|删|试)|是否需要(我|继续|帮你|现在|顺便)|需要我(继续|帮你|现在|顺便)|你希望|你期望|你更倾向|你想(先|要|用|怎么)|请确认|请告诉我|请提供|选哪(个|种)|哪种方案|可以继续吗|要继续吗|would you like|do you want me to|which option|which one|please confirm|shall i\b)'
    if ($checkSpan -match $askPattern -and -not ($checkSpan -match $politeOnly)) {
        return $true
    }

    return $false
}

function Compress-Parentheticals {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return '' }
    $s = $Text
    # Remove nested/long parenthetical asides that bloat toast previews
    for ($i = 0; $i -lt 2; $i++) {
        $s = [regex]::Replace($s, '（[^（）]{4,}）', ' ')
        $s = [regex]::Replace($s, '\([^()]{6,}\)', ' ')
    }
    $s = ([regex]::Replace($s, '\s+', ' ')).Trim()
    # Clean stray spaces before Chinese punctuation left behind after removing parentheticals
    $s = [regex]::Replace($s, '\s+([，。！？；：、])', '$1')
    return $s
}

function Format-CleanFullText {
    param([string]$RawReply, [int]$MaxLen = 8000)
    if ([string]::IsNullOrWhiteSpace($RawReply)) { return '' }
    $normalized = $RawReply -replace "`r`n", "`n"
    $outLines = New-Object System.Collections.Generic.List[string]
    $prevBlank = $false
    $inCodeBlock = $false

    foreach ($ln in ($normalized -split "`n")) {
        $trimmed = $ln.Trim()
        if ($trimmed -match '^```') {
            $inCodeBlock = -not $inCodeBlock
            if (-not $inCodeBlock -and -not $prevBlank -and $outLines.Count -gt 0) {
                $outLines.Add('')
                $prevBlank = $true
            }
            continue
        }

        if ($inCodeBlock) {
            # Preserve actual code lines intact inside expanded full-text view
            $outLines.Add('  ' + $ln.TrimEnd())
            $prevBlank = $false
            continue
        }

        if ([string]::IsNullOrWhiteSpace($trimmed)) {
            if (-not $prevBlank -and $outLines.Count -gt 0) {
                $outLines.Add('')
                $prevBlank = $true
            }
            continue
        }

        $prevBlank = $false
        $prefix = ''
        $t = $trimmed
        if ($t -match '^([-*+])\s+(.+)$') {
            $prefix = '• '
            $t = $Matches[2]
        } elseif ($t -match '^(\d+\.)\s+(.+)$') {
            $prefix = "$($Matches[1]) "
            $t = $Matches[2]
        } elseif ($t -match '^#{1,6}\s+(.+)$') {
            $t = $Matches[1]
        } elseif ($t -match '^>\s*(.+)$') {
            $t = $Matches[1]
        }
        $cleaned = Clean-InlineMarkdown -Text $t
        if (-not [string]::IsNullOrWhiteSpace($cleaned)) {
            $outLines.Add($prefix + $cleaned)
        }
    }

    $full = ($outLines -join "`n").Trim()
    if ($full.Length -gt $MaxLen) {
        $full = $full.Substring(0, $MaxLen).TrimEnd() + "`n…（内容较长，点击卡片标题可切回窗口查看完整版）"
    }
    return $full
}

function Build-ToastSummary {
    param(
        [string]$RawReply,
        [bool]$NeedsReply
    )
    $result = [PSCustomObject]@{
        Line1       = ''
        Line2       = ''
        Bullets     = @()
        Question    = ''
        FullText    = ''
        IsCondensed = $false
    }
    if ([string]::IsNullOrWhiteSpace($RawReply)) { return $result }

    $fullFormatted = Format-CleanFullText -RawReply $RawReply -MaxLen 8000
    $result.FullText = $fullFormatted

    # Short/Medium reply (<= 180 chars): show the COMPLETE formatted reply verbatim (zero truncation!)
    if ($fullFormatted.Length -le 180) {
        $result.Line1 = $fullFormatted
        $result.IsCondensed = $false
        return $result
    }

    $result.IsCondensed = $true
    $noCode = [regex]::Replace(($RawReply -replace "`r`n", "`n"), '```[\s\S]*?```', ' [代码] ')
    $lines = $noCode -split "`n"
    $bullets = New-Object System.Collections.Generic.List[string]
    $blocks = [regex]::Split($noCode.Trim(), "`n\s*`n")

    # Collect section headings (## / ###)
    $headings = New-Object System.Collections.Generic.List[string]
    foreach ($ln in $lines) {
        $t = $ln.Trim()
        if ($t -match '^#{2,4}\s+(.{2,44})$') {
            $h = (Clean-InlineMarkdown -Text $Matches[1]).Trim('：', ':', '。')
            if ($h.Length -ge 2 -and $h -notmatch '^(改动内容|功能特性|总结|说明|步骤|详情)$' -and -not $headings.Contains($h)) {
                $headings.Add($h)
            }
        }
    }

    # Collect structured bullets first so Line 1 knows whether detailed points follow
    $kvItems = New-Object System.Collections.Generic.List[string]
    $plainListItems = New-Object System.Collections.Generic.List[string]

    foreach ($ln in $lines) {
        $t = $ln.Trim()
        # Pattern A: "- **Label**：Value" or "1. **Label**：Value"
        if ($t -match '^(?:[-*+]|\d+\.)\s+\*\*([^*]{2,36})\*\*\s*[：:]\s*(.+)$') {
            $label = (Clean-InlineMarkdown -Text $Matches[1]).Trim('：', ':', '。', '，', ',')
            $val = Compress-Parentheticals -Text (Clean-InlineMarkdown -Text $Matches[2])
            if ($val -match '=\s*([^，,。；;]+)$') {
                $v2 = $Matches[1].Trim()
                if ($v2.Length -ge 2 -and $v2.Length -le 26) { $val = $v2 }
            }
            $valFirst = ($val -split '[。；;！!]')[0].Trim()
            if (-not [string]::IsNullOrWhiteSpace($valFirst)) { $val = $valFirst }

            if ($val -match '\d|http|\.com|\.cn|\.org|\.net|\.io|\.dev|\.json|\.ps1|\.cs' -and $val.Length -le 36) {
                $item = "$label：$val"
            } elseif ($label.Length -ge 9) {
                # Bold title is already a self-contained crisp summary (never chop half a sentence after it!)
                $item = $label
            } else {
                $item = "$label：" + (Trim-AtBoundary -Text $val -MaxLen 38)
            }
            if (-not $kvItems.Contains($item)) { $kvItems.Add($item) }
        }
        # Pattern B: "* Label：https://example.com" (unbolded key: value bullet)
        elseif ($t -match '^(?:[-*+]|\d+\.)\s+([^：:\s]{2,18})\s*[：:]\s*(.+)$') {
            $label = (Clean-InlineMarkdown -Text $Matches[1]).Trim()
            $val = Compress-Parentheticals -Text (Clean-InlineMarkdown -Text $Matches[2])
            $valFirst = ($val -split '[。；;！!]')[0].Trim()
            if (-not [string]::IsNullOrWhiteSpace($valFirst)) { $val = $valFirst }
            $item = Trim-AtBoundary -Text "$label：$val" -MaxLen 58
            if (-not $kvItems.Contains($item)) { $kvItems.Add($item) }
        }
        # Pattern C: "- **Bold point**" without colon
        elseif ($t -match '^(?:[-*+]|\d+\.)\s+\*\*([^*]{2,36})\*\*') {
            $b = (Clean-InlineMarkdown -Text $Matches[1]).Trim('：', ':', '。', '，', ',')
            if ($b.Length -ge 2 -and -not $plainListItems.Contains($b)) { $plainListItems.Add($b) }
        }
    }

    # Deduplicate redundant leading metric bullet
    if ($kvItems.Count -ge 2 -and $kvItems[0] -match '(\d+\s*轮)' -and $kvItems[1].Contains($Matches[1]) -and $kvItems[1].Length -gt $kvItems[0].Length) {
        $kvItems.RemoveAt(0)
    }

    # 1) Extract COMPLETE main conclusion sentence (NEVER chop mid-sentence!)
    $intro = ''
    if ($blocks.Count -gt 0) {
        $b0Lines = ($blocks[0] -split "`n") | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
        $firstProse = ($b0Lines | ForEach-Object { Clean-InlineMarkdown -Text ($_ -replace '^(#{1,6}|>)\s+', '') }) -join ' '
        $firstProse = Compress-Parentheticals -Text $firstProse
        $firstProse = ($firstProse -replace '^(哈哈+|嘿嘿+|好的|好嘞|没问题|收到|明白|了解|OK|ok)[，,！!。\s]*', '').Trim()
        # Strip trailing file-location lead-in clause ("，改动在 xxx：" / "，更新在 xxx：")
        $firstProse = ($firstProse -replace '[，,]\s*(改动在|更新在|修改在)[^。！？!?]{0,60}[：:]\s*$', '。').Trim()
        $firstProse = ($firstProse -replace '[：:]\s*$', '').Trim()
        $intro = $firstProse
    }

    $isMetaIntro = (
        [string]::IsNullOrWhiteSpace($intro) -or
        ($headings.Count -ge 1 -and (
            $intro -match '(看得清清楚楚|已经完美接上|翻到了来龙去脉|以下是|整理如下|总结如下|核对如下)' -or
            $intro.Length -lt 10
        ))
    )

    if ($isMetaIntro -and $headings.Count -ge 1) {
        $result.Line1 = $headings[0]
        for ($hi = 1; $hi -lt $headings.Count -and $bullets.Count -lt 4; $hi++) {
            $bullets.Add($headings[$hi])
        }
    } else {
        # Always pick a COMPLETE sentence (up to 88 chars) instead of chopping mid-thought!
        $sents = @([regex]::Split($intro, '(?<=[。！？!?])\s*') | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        if ($sents.Count -gt 0) {
            $s0 = $sents[0].Trim()
            # Clean trailing em-dash aside on very long first sentences (e.g. "...就行——也就三十来块钱...")
            if ($s0.Length -gt 48 -and $s0 -match '^(.{14,}?)——') {
                $s0 = $Matches[1].Trim()
            }
            # Only append sentence 2 if sentence 1 is very short AND the combined pair fits completely without chopping!
            if ($sents.Count -ge 2 -and $s0.Length -le 18 -and ($s0.Length + $sents[1].Length) -le 76) {
                $s1 = $sents[1].Trim()
                $result.Line1 = ($s0 + ' ' + $s1).Trim()
            } elseif ($s0.Length -le 88) {
                $result.Line1 = $s0
            } else {
                $result.Line1 = Trim-AtBoundary -Text $s0 -MaxLen 84
            }
        } else {
            $result.Line1 = Trim-AtBoundary -Text $intro -MaxLen 84
        }
    }

    # 2) Populate up to 4 complete bullets
    foreach ($it in $kvItems) {
        if ($bullets.Count -ge 4) { break }
        if ($it -ne $result.Line1 -and -not $result.Line1.Contains($it)) {
            $bullets.Add((Trim-AtBoundary -Text $it -MaxLen 64))
        }
    }
    if ($bullets.Count -eq 0) {
        foreach ($it in $plainListItems) {
            if ($bullets.Count -ge 4) { break }
            if ($it -ne $result.Line1) {
                $bullets.Add((Trim-AtBoundary -Text $it -MaxLen 64))
            }
        }
    }

    # 3) Closing action/next-step sentence if distinct and not polite fluff
    if ($blocks.Count -ge 3 -and $bullets.Count -lt 4) {
        $lastBlock = $blocks[$blocks.Count - 1].Trim()
        if ($lastBlock -notmatch '^(?:[-*+]|\d+\.)\s+') {
            $lastClean = Compress-Parentheticals -Text (Clean-InlineMarkdown -Text $lastBlock)
            $isPolite = ($lastClean -match '^(刚才已经|现在切到|你可以直接试|如果|如有|随时|欢迎|有问题)')
            if (-not $isPolite -and $lastClean.Length -ge 12 -and -not $result.Line1.Contains($lastClean)) {
                $lastLines = @($lastBlock -split "`n" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
                if ($lastLines.Count -ge 2 -and $lastLines[1].Trim() -match '^(?:[-*+]|\d+\.)\s+') {
                    # Skip numbered exception list blocks
                } else {
                    $actionLine = if ($lastLines.Count -ge 2 -and $lastLines[0] -match '[：:]\s*$') {
                        Compress-Parentheticals -Text (Clean-InlineMarkdown -Text $lastLines[1])
                    } else {
                        $lastClean
                    }
                    $firstActionSent = ([regex]::Split($actionLine, '(?<=[。！？!?])\s*'))[0].Trim()
                    if (-not [string]::IsNullOrWhiteSpace($firstActionSent)) {
                        $bullets.Add((Trim-AtBoundary -Text $firstActionSent -MaxLen 68))
                    }
                }
            }
        }
    }

    # 4) If NeedsReply, extract the COMPLETE pending question
    if ($NeedsReply) {
        $tailText = Clean-InlineMarkdown -Text $noCode
        $sentences = [regex]::Split($tailText, '(?<=[。！？!?])\s*')
        for ($i = $sentences.Length - 1; $i -ge 0; $i--) {
            $sent = $sentences[$i].Trim()
            if ([string]::IsNullOrWhiteSpace($sent)) { continue }
            if ($sent -match '[？\?]' -or $sent -match '(要不要(我|继续|先|帮你)|是否需要(我|继续|帮你)|需要我(继续|帮你)|你希望|你期望|请确认|请告诉我|请提供|选哪|哪种方案|继续吗|would you like|do you want|which one|please confirm)') {
                $qClean = Compress-Parentheticals -Text $sent
                $qShort = if ($qClean.Length -le 80) { $qClean } else { Trim-AtBoundary -Text $qClean -MaxLen 76 }
                if ($qShort -ne $result.Line1 -and -not $result.Line1.Contains($qShort)) {
                    $result.Question = $qShort
                }
                break
            }
        }
    }

    $result.Bullets = @($bullets)
    if ($bullets.Count -gt 0) {
        $result.Line2 = ($bullets | Select-Object -First 2) -join ' · '
    } elseif (-not [string]::IsNullOrWhiteSpace($result.Question)) {
        $result.Line2 = "待确认：$($result.Question)"
    }
    return $result
}

function Play-ConfiguredSound {
    param([string]$PluginRoot)
    $soundEnabled = $true
    $soundPath = 'C:\Windows\Media\Windows Notify Messaging.wav'
    $volume = 0.9

    $cfgPath = Join-Path $PluginRoot 'sound-config.json'
    if (Test-Path -LiteralPath $cfgPath) {
        try {
            $cfg = [System.IO.File]::ReadAllText($cfgPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            if ($null -ne $cfg.enabled) { $soundEnabled = [bool]$cfg.enabled }
            if (-not [string]::IsNullOrWhiteSpace($cfg.soundPath)) { $soundPath = [string]$cfg.soundPath }
            if ($null -ne $cfg.volume) { $volume = [double]$cfg.volume }
        } catch {}
    }

    if (-not $soundEnabled) { return }
    if (-not (Test-Path -LiteralPath $soundPath)) { return }

    $ext = [System.IO.Path]::GetExtension($soundPath).ToLowerInvariant()
    $fileLen = (Get-Item -LiteralPath $soundPath).Length

    # Fast path for standard short WAV files at normal/full volume
    if ($ext -eq '.wav' -and $fileLen -le 600000 -and $volume -ge 0.85) {
        try {
            $player = New-Object System.Media.SoundPlayer $soundPath
            $player.PlaySync()
            $player.Dispose()
            return
        } catch {}
    }

    # Async detached helper for MP3/M4A/WMA, custom volume, or longer audio files
    $helper = Join-Path $PluginRoot 'scripts\play-audio.ps1'
    if (Test-Path -LiteralPath $helper) {
        try {
            Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @(
                '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass',
                '-File', "`"$helper`"",
                '-Path', "`"$soundPath`"",
                '-Volume', "$volume"
            ) | Out-Null
        } catch {}
    }
}

$pluginRoot = Split-Path -Parent $PSScriptRoot
$notifyCfg = Load-NotifyConfig -PluginRoot $pluginRoot

$reason = ''
$lastPrompt = ''
$errText = ''
$convId = ''
$transcriptPath = ''
if ($null -ne $payload) {
    if ($payload.terminationReason) { $reason = [string]$payload.terminationReason }
    if ($payload.lastUserInput) { $lastPrompt = [string]$payload.lastUserInput }
    if ($payload.error) { $errText = [string]$payload.error }
    if ($payload.conversationId) { $convId = [string]$payload.conversationId }
    if ($payload.transcriptPath) { $transcriptPath = [string]$payload.transcriptPath }
}

# Skip popup if the user manually canceled the task
if ($reason -ne 'USER_CANCELED') {
    # Discover running ToastReplyHost sidecar FIRST so we can query authoritative conversation info (even when Stop hook lacks LS env vars)
    $replyHostRunning = $false
    $hostPort = 0
    $hostToken = ''
    try {
        $stateFile = Join-Path $pluginRoot 'sidecars\toast-reply\runtime-state.json'
        if (Test-Path -LiteralPath $stateFile) {
            $st = [System.IO.File]::ReadAllText($stateFile, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            if ($null -ne $st -and $st.pid) {
                $proc = Get-Process -Id ([int]$st.pid) -ErrorAction SilentlyContinue
                if ($null -ne $proc -and $proc.ProcessName -eq 'ToastReplyHost') {
                    $replyHostRunning = $true
                    if ($st.port) { $hostPort = [int]$st.port }
                    if ($st.token) { $hostToken = [string]$st.token }
                }
            }
        }
    } catch {}

    $convInfo = Get-ConversationInfo -ConvId $convId -HostPort $hostPort -HostToken $hostToken
    $convTitle = $convInfo.Title

    # Skip internal subagent / child conversations (e.g. browser/research subagents)
    # and skip if user is already focused on this exact conversation in Antigravity
    $skipFg = $convInfo.IsSubagent -or (Test-ShouldSkipForForeground -NotifyCfg $notifyCfg -ConvTitle $convTitle)
    if (-not $skipFg) {
        $rawReply = Get-LatestAssistantReplyRaw -TranscriptPath $transcriptPath -ConvId $convId
        $needsReply = Test-ReplyNeedsUserInput -RawReply $rawReply -Reason $reason
        $summary = Build-ToastSummary -RawReply $rawReply -NeedsReply $needsReply

        $baseTitle = if (-not [string]::IsNullOrWhiteSpace($convTitle)) { $convTitle } else { '任务已完成' }
        $title = "✅ $baseTitle"
        $line1 = '请返回窗口查看回复'
        $line2 = ''
        $bulletsOut = @()
        $questionOut = ''
        $fullTextOut = ''
        $isCondensedOut = $false

        if ($reason -eq 'ERROR') {
            $title = if (-not [string]::IsNullOrWhiteSpace($convTitle)) { "❌ 异常停止 · $convTitle" } else { '❌ 任务异常停止' }
            if (-not [string]::IsNullOrWhiteSpace($errText)) {
                $line1 = Trim-AtBoundary -Text (($errText -replace '\s+', ' ').Trim()) -MaxLen 84
            } else {
                $line1 = '执行过程中发生错误，可直接回复继续排查'
            }
        } elseif ($reason -eq 'MAX_INVOCATIONS' -or $reason -eq 'MAX_FORCED_INVOCATIONS' -or $reason -eq 'MAX_TOKEN_BUDGET_EXCEEDED') {
            $title = if (-not [string]::IsNullOrWhiteSpace($convTitle)) { "⏸️ 任务暂停 · $convTitle" } else { '⏸️ 任务已暂停' }
            $line1 = if (-not [string]::IsNullOrWhiteSpace($summary.Line1)) { $summary.Line1 } else { '已达到单轮执行上限' }
            $questionOut = '可直接输入回复继续执行'
            $line2 = $questionOut
            $fullTextOut = [string]$summary.FullText
            $isCondensedOut = [bool]$summary.IsCondensed
        } else {
            if ($needsReply) {
                $title = if (-not [string]::IsNullOrWhiteSpace($convTitle)) { "💬 $convTitle" } else { '💬 等待你的回复' }
            }
            if (-not [string]::IsNullOrWhiteSpace($summary.Line1)) {
                $line1 = $summary.Line1
                $line2 = $summary.Line2
                $bulletsOut = @($summary.Bullets)
                $questionOut = [string]$summary.Question
                $fullTextOut = [string]$summary.FullText
                $isCondensedOut = [bool]$summary.IsCondensed
            } elseif (-not [string]::IsNullOrWhiteSpace($lastPrompt)) {
                $line1 = Trim-AtBoundary -Text (($lastPrompt -replace '\s+', ' ').Trim()) -MaxLen 64
            }
        }

        $showReplyBox = $false
        if ($replyHostRunning -and -not [string]::IsNullOrWhiteSpace($convId)) {
            if ($notifyCfg.alwaysShowReplyBox -or -not $notifyCfg.smartReplyMode -or $needsReply) {
                $showReplyBox = $true
            }
        }

        $shownViaFluentCard = $false
        if ($notifyCfg.uiMode -eq 'fluent-card' -and $replyHostRunning -and $hostPort -gt 0 -and -not [string]::IsNullOrWhiteSpace($hostToken)) {
            try {
                $cardPayload = @{
                    convId            = $convId
                    convTitle         = $convTitle
                    title             = $title
                    line1             = $line1
                    line2             = $line2
                    bullets           = @($bulletsOut)
                    question          = $questionOut
                    fullText          = $fullTextOut
                    isCondensed       = [bool]$isCondensedOut
                    needsReply        = [bool]$needsReply
                    showReplyBox      = [bool]$showReplyBox
                    skipWhenActiveConversationFocused = [bool]$notifyCfg.skipWhenActiveConversationFocused
                    pinWhenNeedsReply = [bool]$notifyCfg.pinWhenNeedsReply
                    retractSeconds    = [int]$notifyCfg.autoRetractSeconds
                } | ConvertTo-Json -Compress -Depth 4
                $bytes = [System.Text.Encoding]::UTF8.GetBytes($cardPayload)
                $req = [System.Net.HttpWebRequest]::Create("http://127.0.0.1:$hostPort/show")
                $req.Proxy = $null
                $req.Method = 'POST'
                $req.ContentType = 'application/json; charset=utf-8'
                $req.Timeout = 1500
                $req.Headers.Add('X-Toast-Token', $hostToken)
                $req.ContentLength = $bytes.Length
                $stream = $req.GetRequestStream()
                $stream.Write($bytes, 0, $bytes.Length)
                $stream.Close()
                $resp = $req.GetResponse()
                $resp.Close()
                $shownViaFluentCard = $true
            } catch {}
        }

        if (-not $shownViaFluentCard) {
        try {
            [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
            [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null

            $safeTitle = [System.Security.SecurityElement]::Escape($title)
            $safeLine1 = [System.Security.SecurityElement]::Escape($line1)
            $safeLine2 = [System.Security.SecurityElement]::Escape($line2)
            $safeConvId = [System.Security.SecurityElement]::Escape([Uri]::EscapeDataString($convId))

            $toastAttrs = ''
            if (-not [string]::IsNullOrWhiteSpace($convId)) {
                $toastAttrs += " launch=`"action=open&amp;convId=$safeConvId`""
            }

            $isPinned = ($notifyCfg.pinWhenNeedsReply -and $needsReply)
            $retractSec = [int]$notifyCfg.autoRetractSeconds
            if ($isPinned) {
                # Needs user reply -> stay pinned until user replies or dismisses
                $toastAttrs += ' scenario="reminder"'
            } elseif ($retractSec -le 5) {
                $toastAttrs += ' duration="short"'
            } else {
                # Use duration="long" (~25s) and schedule exact retract at $retractSec if < 25s
                $toastAttrs += ' duration="long"'
            }

            $line2Xml = ''
            if (-not [string]::IsNullOrWhiteSpace($safeLine2)) {
                $line2Xml = "`n      <text>$safeLine2</text>"
            }

            $actionsXml = ''
            if ($showReplyBox) {
                $actionsXml = @"
  <actions>
    <input id="reply" type="text" placeHolderContent="回复 Antigravity..." />
    <action content="回复" activationType="background" arguments="action=reply&amp;convId=$safeConvId" hint-inputId="reply" />
  </actions>
"@
            }

            # Silent Toast XML so audio is played reliably via direct playback
            $toastXml = @"
<toast$toastAttrs>
  <visual>
    <binding template="ToastGeneric">
      <text>$safeTitle</text>
      <text>$safeLine1</text>$line2Xml
    </binding>
  </visual>
$actionsXml
  <audio silent="true" />
</toast>
"@

            $xmlDoc = New-Object Windows.Data.Xml.Dom.XmlDocument
            $xmlDoc.LoadXml($toastXml)
            $toast = New-Object Windows.UI.Notifications.ToastNotification $xmlDoc

            # Replace previous stale toast for the same conversation cleanly
            $toastTag = 'default'
            $toastGroup = 'antigravity'
            if (-not [string]::IsNullOrWhiteSpace($convId)) {
                $shortTag = ($convId -replace '[^a-zA-Z0-9]', '')
                if ($shortTag.Length -gt 16) { $shortTag = $shortTag.Substring(0, 16) }
                if ($shortTag.Length -gt 0) {
                    $toastTag = $shortTag
                }
            }
            try {
                $toast.Tag = $toastTag
                $toast.Group = $toastGroup
            } catch {}

            $appId = 'Antigravity.TaskNotify'
            $notifier = [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($appId)
            $notifier.Show($toast)

            # Schedule exact custom retract into Notification Center (e.g. 15s) when not pinned
            $nonce = [Guid]::NewGuid().ToString('N')
            $noncePath = Join-Path $env:TEMP ("agy-toast-" + $toastTag + ".nonce")
            try { [System.IO.File]::WriteAllText($noncePath, $nonce, [System.Text.Encoding]::UTF8) } catch {}

            if (-not $isPinned -and $retractSec -gt 5 -and $retractSec -lt 25) {
                $retractScript = Join-Path $pluginRoot 'scripts\retract-toast.ps1'
                if (Test-Path -LiteralPath $retractScript) {
                    $xmlTemp = Join-Path $env:TEMP ("agy-toast-" + $toastTag + "-" + $nonce + ".xml")
                    try {
                        [System.IO.File]::WriteAllText($xmlTemp, $toastXml, [System.Text.Encoding]::UTF8)
                        Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @(
                            '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass',
                            '-File', "`"$retractScript`"",
                            '-AppId', "`"$appId`"",
                            '-Tag', "`"$toastTag`"",
                            '-Group', "`"$toastGroup`"",
                            '-Nonce', "`"$nonce`"",
                            '-NoncePath', "`"$noncePath`"",
                            '-XmlPath', "`"$xmlTemp`"",
                            '-DelaySeconds', "$retractSec"
                        ) | Out-Null
                    } catch {}
                }
            }
        } catch {}
        }

        Play-ConfiguredSound -PluginRoot $pluginRoot
    }
}

# Always return valid Stop hook JSON allowing normal termination
[Console]::Out.WriteLine('{"decision":"allow"}')
exit 0
