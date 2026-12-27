# Antigravity Toast Reply (`task-done-notify`)

<p align="center">
  <a href="./README.md">English</a> | <b>简体中文</b>
</p>

Windows 11 深色 Fluent 风格的 **Antigravity 任务完成弹窗与快捷回复插件**。

当 Antigravity 在后台完成一轮任务、提问等待确认或遇到异常暂停时，自动在右下角弹出不抢焦点的 Fluent 卡片：展示精炼摘要、支持一键展开全文，并且可以直接在弹窗输入框里 **`Enter` 发送 / `Shift+Enter` 换行** 把回复发回对应对话继续执行。

## 效果预览

![弹窗快捷回复与常驻待回复卡片预览](assets/preview-cards.png)

<details open>
<summary>长回复一键「展开全文 ▾」预览</summary>

<p align="center">
  <img src="assets/preview-expanded.png" alt="展开全文视图预览" width="520" />
</p>

</details>

## 核心特性

- **弹窗内直发回复（不切窗口、不抢焦点）**
  - 基于 Antigravity 官方 Plugin Sidecar + `agentapi send-message --as-user`，消息直接作为你的正常回复送回对应对话。
  - 支持 **`Enter` 直接发送、`Shift+Enter` 换行**，完整兼容中文拼音输入法（选词回车不误发），按 `Esc` 收起。
  - 真实发送状态反馈（`发送中...` / `已发送` / 失败标红与 `重试`），失败或同对话新消息到来时自动无损保留草稿。
- **「要么全、要么概括」+ 一键展开全文**
  - **短/中回复（≤ 180 字）**：完整展示全文，一字不截断。
  - **长回复（> 180 字）**：自动提炼「完整主结论 + 最多 4 条要点 + 待确认问题」，保留关键数值、域名与下一步动作；左下角提供 **`展开全文 ▾` / `收起概括 ▴`**，可直接在弹窗内滚动阅读完整回复（保留代码块原文）。
- **智能停留节奏与焦点自动收起**
  - **需要你回复**（AI 提问、待确认，或报错/暂停）：卡片常驻右下角，直到你回复或手动关闭。
  - **普通任务完成**：停留 15 秒（可自定义）后平滑收起，底部带细进度条；鼠标悬停、展开全文或打字时自动暂停倒计时。
  - **同对话免打扰 + 切回自动收起**：已经停留在对应对话时不弹窗；弹窗出现后只要焦点切回对应对话，0.4 秒内自动收起，绝不挡住输入框。
- **彻底屏蔽内部子 Agent 误弹**
  - 由后台 Sidecar 通过 `ConversationService/GetConversation` 校验 `parentConversationId`，浏览器子 Agent / 搜索子任务等内部会话静默放行，不误弹英文汇报。
- **自定义提示音与原生 Toast 双模式**
  - 内置图形化提示音选择器（双击 `选择提示音.vbs` 即可试听系统音效或选择本地 `.wav`/`.mp3` 并调音量）。
  - 同时保留 Windows 原生 Toast COM 回调通道（可在 `notify-config.json` 中一键切换 `"uiMode": "native-toast"`）。

## 架构简图

```mermaid
flowchart LR
    A["Antigravity Stop Hook"] --> B["scripts/notify.ps1"]
    B -->|"GET /conv-info (过滤子Agent + 取标题)"| C["ToastReplyHost.exe (Sidecar)"]
    C -->|"GetConversation (127.0.0.1)"| D["Antigravity Language Server"]
    B -->|"POST /show (摘要 + 全文 + 状态)"| C
    C --> E["WPF 深色 Fluent 浮窗 (不抢焦点)"]
    E -->|"Enter 回复"| C
    C -->|"agentapi send-message --as-user"| D
```

## 快速安装（Windows 10 / 11）

无需安装 .NET SDK、Node.js 或第三方依赖，直接调用 Windows 系统自带的 `.NET Framework 4.x` 编译器现场编译：

```powershell
git clone https://github.com/Santosjorgenson/antigravity-toast-reply.git
cd antigravity-toast-reply
powershell -ExecutionPolicy Bypass -File .\install.ps1
```

也可以直接前往 [Releases](https://github.com/Santosjorgenson/antigravity-toast-reply/releases) 下载最新 `Source code (zip)` 解压后运行 `install.ps1`。

安装完成后，在 Antigravity 左侧 **Plugins** 页面确认「任务完成弹窗通知」处于开启状态即可自动生效。

### 安全性与脚本透明说明

仓库**不包含任何预编译二进制 `.exe`**，全部源码可读可审计。运行 `install.ps1` **无需管理员权限**，仅做以下 3 件事（全程 **0 联网请求**）：

1. **复制文件**：将本仓库插件文件复制到 `%USERPROFILE%\.gemini\config\plugins\task-done-notify\`（覆盖升级时自动保留你的 `notify-config.json` 和 `sound-config.json`）。
2. **本地编译**：调用 Windows 自带的 `C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe` 将 `sidecars\toast-reply\ToastReplyHost.cs` 编译为本地可执行文件。
3. **注册用户级通知标识**：仅在当前用户注册表（`HKCU\Software\Classes\AppUserModelId\Antigravity.TaskNotify` 与对应 `CLSID`）写入通知图标和回调路径，卸载时删除插件目录即可彻底移除。

## 配置说明

### 1. 弹窗行为：`notify-config.json`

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

| 字段 | 默认值 | 说明 |
| :--- | :--- | :--- |
| `uiMode` | `"fluent-card"` | `"fluent-card"` 使用自定义深色浮窗（支持 `Enter` 发送与展开全文）；`"native-toast"` 切回 Windows 原生通知 |
| `skipWhenActiveConversationFocused` | `true` | 当前窗口焦点正停留在同一对话时跳过弹窗 |
| `skipWhenAnyAntigravityFocused` | `false` | 设为 `true` 时，只要 Antigravity 在前台就一律不弹窗 |
| `smartReplyMode` | `true` | 智能判断 AI 回复是否需要用户回应 |
| `alwaysShowReplyBox` | `true` | 是否在所有弹窗底部始终保留回复输入框 |
| `pinWhenNeedsReply` | `true` | 需要回复时常驻不自动收起 |
| `autoRetractSeconds` | `15` | 普通完成弹窗自动收起秒数（支持 `3`–`60`） |

### 2. 提示音：`sound-config.json`

直接双击插件目录下的 `选择提示音.vbs`（或运行 `scripts/pick-sound.ps1`）即可可视化试听并保存提示音、音量或静音开关。

## 排错与日志

- Sidecar 运行日志位于：`sidecars/toast-reply/toast-reply.log`
- 修改 `ToastReplyHost.cs` 后可运行 `powershell -ExecutionPolicy Bypass -File .\build.ps1` 一键重新编译并热重启后台服务。

## License

[MIT](LICENSE)
