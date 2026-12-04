# Codex Token Bar 现状梳理（2026-12-05）

## 当前安装与代码来源

`/Applications/Codex Token Bar.app` 已安装，Bundle ID `local.codex.token-bar`，版本 `0.9.11`、Build `1061`，arm64、macOS 14 起、ad-hoc 签名；主程序 SHA-256：`1fb24aa484c624859c99118f66343ae887e45550a73ccc5c42163a3a4d7ff52a`。检查时没有发现该 app 正在运行。公开的同版本正式发布在 2026-11-01，tag `v0.9.11` 指向 `25af234290b6410016d34b898682cca26c62e08a`；安装包 build 1061 晚于该发布，二进制哈希也没有来源清单与它绑定，因此不能把正式 tag 当成这份已安装候选的精确构建提交。安装候选很可能来自 11 月下旬的本地 Swift 分支；准确 SHA 未能从包元数据证实。

主仓库 `/Users/huyiyang/AI agent/Codex/_keep/projects/codex-token-dashboard` 当前在 `codex/cold-history-read-paths`、HEAD `e7b1dab30a6a6df76fd81c04d370193ab5e92bb5`，存在原有未提交资料（Windows 不完整扫描报告、HANDOFF、审计记录和维护交接文档），未改动它们。安装包含 Claude 本地采集 helper；已核对、含对应 Swift 实现的工作树为 `~/.codex/worktrees/f97f/codex-token-dashboard`（`codex/fix-sidebar-ring-joins-20261126`，HEAD `8fc9605b5dd172b2fdfa25f74768f0139adfd1d5`），本次功能从此版本派生独立分支。相对 `origin/main` 有 45 个本地分支已合并、24 个未合并；未合并包含 8 个明确 archive 分支、恢复/性能修复候选和 release-preflight，不能一概视为废弃。注册的 12 个 worktree 中有 3 个路径被 Git 标记为 prunable，另有近期缓存修复、迁移恢复和发布预检工作树。包 build 1061 与该 SHA 的直接构建凭据未找到，仍须在后续构建记录里补证。

## 目录、分支与迁移状态

- 主仓库同时维护 Swift/SwiftUI macOS 与 `tauri-app/` 的 Tauri/React/Rust Windows 实现；`codex/fix-windows-legacy-migration-recovery` 等分支记录既有里程碑，正式 `v0.9.11` 已是共同发布版本。`codex/cold-history-read-paths` 是专门的冷历史修复候选，不等于已安装 build 1061 的可证来源。
- 注册 worktree 包含主工作区、`~/.codex/worktrees/` 下多个并行修复/测试工作区，以及 `codex-token-dashboard-worktrees/release-preflight-20260921`。另有数个指向失效 gitdir 的 `runs/`/`scratch/` 旧 worktree 标记（Git 报 prunable）；先核实备份和未提交内容，再决定归档，不直接删除。
- 独立仓库 `codex-token-bar-windows-migration` 只有 `main@47945fd`：2026-06-18 的 SwiftCrossUI 可行性调研，结论是不宜替代 Tauri；它不是当前 Windows 产品分支，也没有未提交源码。Tauri 才是实际迁移路线，正式 `v0.9.11` 已有 Windows x64/ARM64 安装器与更新清单；当前未发现新的未发布 Windows 构建任务证据。
- Downloads 中 `codex-token-bar-tauri-vm-src` 与 `CodexTokenBarTauriSyncSource` 都是 6 月的无 Git 源码快照，Tauri 包仍为 `0.1.0`，比现在的正式产品落后；二者用途疑似同步副本，建议先比对后只保留一个可检索归档。`05_TokenBar.md` 是旧接手提示，已经与当前版本信息不一致。

## Claude 用量与本次实现边界

Token Bar 已有 Claude Code statusline 本地快照、Claude Desktop 本地历史/HTTP 缓存读取。Statusline 可含 5h/7d 用量和重置 epoch；Desktop 历史只有百分比，而已缓存的官方 `/usage` 响应还含重置时间。当前未发现受保护器提供的 OAuth 用量读取接口，因此没有读取/复制 OAuth 凭据或发 API 请求；直接解析了 Desktop 已缓存响应。本机样本在 2026-12-04 16:54 UTC（读取时约 29 分钟前）显示 5h 已用 12%、约 3 小时 26 分后重置，7d 已用 22%、约 4 天 17 小时后重置。按 12%/窗口计算：周剩 78%≈6.5 个窗口；提前一天用完的当前目标约 37.8%，实际落后 15.8%≈1.3 个窗口，今天建议再开 2 个，目标日前平均约 1.7 个/天。缓存盘找到 3 个符合路由的候选记录，最新仅覆盖 1 个组织，不能证明本机只有一个 Claude 账号；CLI 与 Desktop 保持独立显示，多账号完整枚举仍需受保护器提供隔离接口。

规划按配置常数“每个满额 5h 窗口占周额度 12%”（默认，可在设置改值）计算。目标线按 7 天周期前 6 天线性消耗至 100%；实时输出 5h/7d 用量与重置倒计时、周剩余百分比/折合窗口数、目标用量、实际差额及其窗口数、今天追赶建议和截至目标日的日均窗口数。示例（非本机实时值）：周已用 50%、距周重置 3 天，目标应已用 66.7%，落后 16.7%（约 1.4 窗口），周剩余折合 4.2 窗口，今天建议再开 2 个，接下来平均约 2.1 个/天。

## 清理建议（仅建议）

先以正式 tag 与对应 release ledger 作为发布事实源；在确认提交基线和未提交资料归属前，不动主工作区内容。把已合并分支、失效 worktree 登记、旧 Tauri 快照、旧接手提示列成候选清单，逐项比对唯一改动和备份后再归档；保留 Windows SwiftCrossUI 调研作历史决策依据。后续发布应在候选 app 中写入源码 SHA、build 号和构建来源，并将安装前备份路径记入 release ledger。
