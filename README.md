# Agent Island

> 据项目作者说明，Agent Island 这款软件完全由 `gpt-6.3-astra` 开发。

在 Mac 屏幕顶部查看 **Codex、Claude Code、Antigravity 和 DeepSeek Harness** 的本地任务。把鼠标移到灵动岛上，就能看到哪些会话在工作、哪些在等你确认、哪些刚刚完成。

| 分支 | 适合谁 | 功能 |
| --- | --- | --- |
| [`main`](../../tree/main) | 同时使用多种编程工具 | 四个来源、用量对比、额度、成本估算、Claude Code 命令审批 |
| [`personal`](../../tree/personal) | 只使用 Codex | Codex 任务分组、终端定位、完成提醒和 Token 统计 |

## 快速开始

需要 macOS 26 或更高版本、带 macOS 26 SDK 的 Xcode 或命令行工具，以及 Homebrew。进入仓库根目录后执行以下命令。

```sh
brew install zstd
./build.command
open "Agent Island.app"
```

构建脚本使用 Swift 编译当前 Mac 架构的应用，静态链接 zstd，并在本机临时签名。生成的 `Agent Island.app` 位于仓库根目录。应用在菜单栏运行，点击省略号可打开会话、查看用量、进入设置或退出。

切换版本前先退出正在运行的 Agent Island。在干净的工作区中执行 `git switch personal` 或 `git switch main`，再重新构建并打开。两个版本共用应用标识，一次只运行一个实例。

## 查看和恢复任务

- **展开与固定**　悬停或点击灵动岛查看任务。图钉可以保持面板展开，设置中可以关闭悬停。
- **待确认**　等待操作的任务排在前面。Claude 的审批流程需要单独启用，DeepSeek Harness 的确认在原客户端处理。
- **进行中**　按本轮开始时间排序。普通任务超过 10 分钟没有日志更新时显示「等待更新」，仍会继续监听。DeepSeek 的待确认状态可保留 30 分钟。
- **已完成**　完成提醒默认停留 4 秒。可折叠分组、移除单条记录或清除已完成列表。原始会话和统计数据都会保留。同一会话开始新一轮时，该条目会回到进行中。
- **查看历史**　任务列表每个会话显示一条最新状态。首次使用时，通常只加入最近一小时内完成的任务。用量统计会继续索引更早的记录。

### 数据来源与点击行为

只需安装自己使用的工具。应用根据本地目录识别来源，目录可读不代表客户端正在运行。

| 来源 | 默认读取位置 | 点击任务 |
| --- | --- | --- |
| <img src="Resources/codex.png" width="16" alt=""> Codex | `~/.codex/sessions`、`archived_sessions`、本地状态及历史数据库 | CLI 尝试选中 iTerm2 或系统终端的对应标签页。桌面会话通过 `codex://` 打开 |
| <img src="Resources/claude.png" width="16" alt=""> Claude Code | `~/.claude/projects` 下的 JSONL | 有待审批请求时进入审批面板，否则复制 `claude --resume <ID>` |
| <img src="Resources/gravity.png" width="16" alt=""> Antigravity | `~/.gemini/` 下的 `antigravity-cli`、`antigravity`、`antigravity-ide`，读取会话摘要数据库及可用的日志 | 复制 `agy --conversation <ID>` |
| <img src="Resources/deepseek.png" width="16" alt=""> DeepSeek Harness | `~/.dsh/sessions` 下的 `session[.vN].jsonl` 或 `.jsonl.zstd` | 复制 `dsh --profile tui --resume <ID>`，需已安装 TUI 配置 |

Codex 支持应用进程可见的 `CODEX_HOME`。终端定位会结合可用的文件归属、上次选择和启动时间判断。遇到多个候选时可以手动选取，右键任务可「重新选择终端」。首次切换标签页时，macOS 可能要求授予控制终端的自动化权限。若定位失败，应用会把 `codex resume <ID>` 写入系统剪贴板。

## 用量、额度和成本

点击列表左上的来源计数打开总览，再点任一来源查看详情。

- 总览可按近 1、7、30、365 天比较各工具的 Token 占比。详情展示会话数、模型、活跃天数、每日用量和热力图。热力图的「每周」为截至该日的滚动 7 天。
- 列表显示整个会话累计的 Token。Codex 会按累计量去重，并在可用时与本地数据库校准。部分历史用量只能按最后更新日归计。Antigravity 仅有摘要时可能缺少用量。
- 5 小时和每周额度依赖 Codex 日志里的有效额度窗口。缺失或过期时显示「—」或「暂无额度数据」。应用不会登录账号查询额度。
- 在设置中为每个来源填写输入、缓存命中、输出三项单价，单位为美元／百万 Token。填写完整后显示今日与近 30 天的成本估算。缓存写入按输入价估算，无法分类的 Token 不纳入估价。同一来源的多个模型共用单价，实际费用以服务商账单为准。

## 可选的 Claude Code 命令审批

1. 打开设置，在「Claude Code 命令审批」中点击「复制启动命令」。
2. 在项目终端检查并运行复制的命令。它通过 `claude --settings` 为本次启动添加 Bash 的 `PermissionRequest` 钩子，不改写全局 Claude 配置。
3. 出现请求时，先核对完整命令、工作目录和请求原因。点击面板使其获得焦点后，可用 ⌘ Return 允许一次、Esc 拒绝或 ⌘ D 暂挂。

暂挂、连接不可用或约 100 秒未处理时，由 Claude 继续处理。Agent Island 只返回本次决定，命令由 Claude 执行。移动应用或切换构建目录后需重新复制启动命令。

## 本地数据与隐私

Agent Island 直接读取本机记录，不需要 API 密钥。应用不向外部服务器上传会话、用量或审批内容。终端切换使用 macOS 自动化，Claude 审批通过当前用户的本机 Unix 套接字传递。

| 本地位置 | 保存内容 |
| --- | --- |
| `~/Library/Application Support/Agent Island/tasks-v2.plist` | 完整版任务摘要、会话标识、路径、完成与移除状态。首次启动可从专版的 `tasks-v1.plist` 迁移，此后分别保存 |
| `~/Library/Caches/local.agentisland.monitor/` | 可重新建立的用量缓存，完整版使用 `history-v3-*.plist` |
| macOS 应用偏好设置 | 显示选项、单价、终端关联等，部分选项与专版共用 |

屏幕共享时可开启「隐藏任务标题」。此选项只影响界面显示，主动打开审批详情仍会展示命令和目录。复制操作会覆盖系统剪贴板，剪贴板管理工具也可能留存内容。提交问题时请先隐去路径、任务名称、会话 ID 和命令中的敏感信息。

## 常见问题

**找不到任务**　确认客户端已在上表目录产生记录，点击面板左下角刷新。首次索引可能需要一些时间。未安装的工具不影响其他来源。非默认存储后端（例如 DeepSeek Harness 的可选 SQLite 后端）可能没有可读取的日志。

**终端没有跳转**　在「系统设置 → 隐私与安全性 → 自动化」检查终端授权。原标签页已关闭时，可在目标项目目录中检查并运行复制的恢复命令。

**数值与客户端不同**　核对时间范围、时区和单价。来源卡片及详情中的提示会标明缺失记录、日期估计和读取错误。客户端升级可能改变日志格式。
