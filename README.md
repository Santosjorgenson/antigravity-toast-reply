# Antigravity Toast Reply (`task-done-notify`)

<p align="center">
  <b>English</b> | <a href="./README_CN.md">简体中文</a>
</p>

A Windows 11 dark Fluent-style **task-completion notification & inline quick-reply plugin** for **Google Antigravity**.

When Antigravity finishes a turn, asks a follow-up question, or pauses due to an error in the background, a sleek non-focus-stealing Fluent card slides into the bottom-right corner. Read a structured summary (or expand the full reply in place) and reply directly with **`Enter` to send / `Shift+Enter` for newline** without switching windows.

## Preview

![Fluent quick-reply and pinned waiting-for-reply notification cards](assets/preview-cards.png)

<details open>
<summary>One-click "Expand Full Text" view for long replies</summary>

<p align="center">
  <img src="assets/preview-expanded.png" alt="Expanded full-text toast view" width="520" />
</p>

</details>

## Features

- **Inline Quick Reply (Zero Window Switching, No Focus Steal)**
  - Powered by Antigravity's official Plugin Sidecar architecture and `agentapi send-message --as-user` — replies are delivered directly into the originating conversation as normal user messages.
  - Supports **`Enter` to send** and **`Shift+Enter` for newline** (fully compatible with CJK/Pinyin IME composition so confirming IME candidates never misfires), plus `Esc` to dismiss.
  - Real delivery status (`Sending...` / `Sent` / inline error + `Retry`) with automatic draft preservation on failure and async process timeout handling.
- **Full Short Replies, Structured Long Summaries & In-Card Expansion**
  - **Short/medium replies (≤ 180 chars)**: displayed in full with zero truncation.
  - **Long replies (> 180 chars)**: distilled into a complete headline takeaway + up to 4 key bullet points + highlighted pending question, with a one-click **`展开全文 ▾` (Expand)** scrollable reader that preserves code blocks.
- **Smart Retract Timing & Focus Auto-Dismiss**
  - **Needs reply** (questions, confirmations, errors, or pauses): stays pinned until you reply or dismiss.
  - **Normal completion**: stays for 15 seconds (configurable) with a subtle bottom progress bar, automatically pausing while hovered, expanded, or typing.
  - **Foreground-aware**: skips popping when you are already viewing the exact same conversation, and automatically retracts within ~0.4s if you switch focus back to that conversation.
  - **Draft-safe card queue**: never evicts cards with unsent drafts or active sends, and seamlessly carries over unsent drafts if a new turn completes in the same conversation.
- **Subagent Noise Filtering**
  - The background sidecar verifies `parentConversationId` via `ConversationService/GetConversation` over `127.0.0.1`, silently suppressing internal browser/research subagent handoffs.
- **Custom Sound Picker & Native Toast Fallback**
  - Includes a dark-mode GUI sound selector (`scripts/pick-sound.ps1` / `选择提示音.vbs`) supporting Windows system sounds and local `.wav` / `.mp3` files with volume & mute controls.
  - Retains a full native Windows Toast + `INotificationActivationCallback` COM fallback (`"uiMode": "native-toast"` in `notify-config.json`).

## Architecture

```mermaid
flowchart LR
    A["Antigravity Stop Hook"] --> B["scripts/notify.ps1"]
    B -->|"GET /conv-info (Subagent filter + Title)"| C["ToastReplyHost.exe (Sidecar)"]
    C -->|"GetConversation (127.0.0.1)"| D["Antigravity Language Server"]
    B -->|"POST /show (Summary + Full Text)"| C
    C --> E["WPF Dark Fluent Overlay (No Focus Steal)"]
    E -->|"Enter Reply"| C
    C -->|"agentapi send-message --as-user"| D
```

## Quick Install (Windows 10 / 11)

No .NET SDK, Node.js, or external dependencies required — compiled locally using Windows' built-in `.NET Framework 4.x` compiler:

```powershell
git clone https://github.com/Santosjorgenson/antigravity-toast-reply.git
cd antigravity-toast-reply
powershell -ExecutionPolicy Bypass -File .\install.ps1
```

Or download the latest **Source code (zip)** from [Releases](https://github.com/Santosjorgenson/antigravity-toast-reply/releases), extract it, and run `install.ps1`.

After installation, make sure **"任务完成弹窗通知" (`task-done-notify`)** is enabled under **Plugins** in Antigravity.

### Security & Script Transparency

This repository ships **zero precompiled `.exe` binaries** — every line of source code is plain-text and auditable. Running `install.ps1` requires **no Administrator privileges** and makes **zero outbound network requests**. It only performs three local steps:

1. **Copy plugin files** into `%USERPROFILE%\.gemini\config\plugins\task-done-notify\` (preserving your existing `notify-config.json` and `sound-config.json` on upgrades).
2. **Compile locally** using Windows' built-in `C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe` to build `sidecars\toast-reply\ToastReplyHost.exe` from `ToastReplyHost.cs`.
3. **Register user-level notification keys** solely under `HKCU\Software\Classes\AppUserModelId\Antigravity.TaskNotify` and its corresponding `HKCU\Software\Classes\CLSID` entry. Deleting the plugin directory cleanly removes it.

## Configuration

### 1. Notification Behavior (`notify-config.json`)

```json
{
  "uiMode": "fluent-card",
  "skipWhenActiveConversationFocused": true,
  "skipWhenAnyAntigravityFocused": false,
  "smartReplyMode": true,
  "alwaysShowReplyBox": true,
  "pinWhenNeedsReply": true,
  "autoRetractSeconds": 15
}
```

| Field | Default | Description |
| :--- | :--- | :--- |
| `uiMode` | `"fluent-card"` | `"fluent-card"` for the custom WPF Fluent overlay (`Enter` send + expand full text); `"native-toast"` for native Windows Toast |
| `skipWhenActiveConversationFocused` | `true` | Skip popup when Antigravity is focused on the same conversation |
| `skipWhenAnyAntigravityFocused` | `false` | Set `true` to suppress all popups whenever Antigravity is in the foreground |
| `smartReplyMode` | `true` | Automatically detect whether the reply is waiting for user input |
| `alwaysShowReplyBox` | `true` | Always show the inline reply input box on notification cards |
| `pinWhenNeedsReply` | `true` | Keep card pinned until replied or dismissed when user input is needed |
| `autoRetractSeconds` | `15` | Auto-retract duration in seconds (`3`–`60`) for normal completion cards |

### 2. Custom Sounds (`sound-config.json`)

Double-click `选择提示音.vbs` (or run `scripts/pick-sound.ps1`) to preview Windows sounds or pick a custom `.wav` / `.mp3` file, adjust volume, or mute.

## Troubleshooting & Development

- Sidecar runtime logs: `sidecars/toast-reply/toast-reply.log`
- After editing `ToastReplyHost.cs`, rebuild and hot-restart the sidecar with:
  ```powershell
  powershell -ExecutionPolicy Bypass -File .\build.ps1
  ```

## License

[MIT](LICENSE)
