# 1063：代码和云端检查通过，实机视觉验收未完成，已恢复 1061

源码提交：c8e49daebf2b3730449d9722d6adfe0594c98318。
分支：codex/claude-weekly-pace-20261205。
候选版本：0.9.11 build 1063，macOS arm64。
完整检查运行：47424924106，全部通过。
打包运行：47428947035，macOS 成功；不等待 Windows 包。
第一次打包 47424924058 被上游漂移检查拦截；重试沿用 1062 已审阅的 Agent Speed 固定版本 a94a67fcc78e5d8eea5f82d8d5e737bccf994e2c，未改依赖源码。

## 修改与测试

ClaudeWeeklyPacePlan 只要求有效周额度，短窗口改成 activeFiveHourWindow 可选字段；缺失、到期、重置时间为空或百分比非法时只显示短窗口空状态。独立菜单栏面板和主界面文本摘要都已处理。等待状态同时清除旧无障碍说明。
新增四项测试覆盖活跃、到期、缺失/不完整短窗口、缺失/到期周数据。Swift XCTest 执行 2728 项，38 项既有跳过，0 失败；另有 Swift Testing 702 项通过。
日志：/Users/huyiyang/AI agent/Codex/_keep/projects/codex-token-dashboard-worktrees/claude-weekly-pace-20261205/artifacts/acceptance-1063/checks/swift-check-logs-47424924106/swift-tests.log。

## 安装和回滚

已确认 1061 备份存在：/Users/huyiyang/AI agent/Codex/_keep/projects/codex-token-dashboard-worktrees/claude-weekly-pace-20261205/artifacts/acceptance-1062/install-validation/backup-1061/Codex Token Bar.app。
候选清单四个文件摘要均通过脚本验证，来源 SHA 一致；安装后的 CFBundleVersion 为 1063，codesign --verify --deep --strict 通过；成功启动 PID 80352。
实际状态为 Claude Desktop 周用量 23%，没有进行中的短窗口。新程序的无障碍树已出现“Claude   23%  ↓1.5窗”，不再是等待状态。
但菜单栏图标拥挤，真实截图中小条不可见。cua-driver 将 AXMenuExtra 错当普通应用菜单，click 报 path segment not found；press_key 和指定 AXPress 报 element_outside_target_window。没有取得展开面板截图，不能用无障碍文字替代视觉验收。
未通过完整安装验收，已退出 1063、恢复原始备份 1061 并重新启动。最终安装 build 1061。
1063 保存在 /Users/huyiyang/AI agent/Codex/_keep/projects/codex-token-dashboard-worktrees/claude-weekly-pace-20261205/artifacts/acceptance-1063/install-validation/unaccepted-1063.app，可直接重新安装继续验收。云端原包在 /Users/huyiyang/AI agent/Codex/_keep/projects/codex-token-dashboard-worktrees/claude-weekly-pace-20261205/artifacts/acceptance-1063/candidate-macos/。
DMG SHA256：108e4530380610eca2022368d288968c86634e3d3b1eecc206f1c97c1abff853。

## 截图和手算

唯一最终桌面证据：/Users/huyiyang/AI agent/Codex/_keep/projects/codex-token-dashboard-worktrees/claude-weekly-pace-20261205/artifacts/acceptance-1063/install-validation/desktop-1063-unaccepted.png，截图 2026-12-05 06:15:06 +08:00；它未显示 Claude 小条，也不是展开面板，不能作为要求的两张验收截图。
周开始沿用已核实本地缓存：2026-12-02 10:59:59 UTC，目标 2026-12-08 10:59:59 UTC，重置 2026-12-09 10:59:59 UTC；实际 23%，每满额窗口 12%。
截图时手算应到 41.147184%，落后 1.512265 个窗口，剩余 6.416667 个窗口，每天 1.817151 个。显示取整应为“应到 41%，落后 1.5，剩余 6.4 窗，每天 1.8 个”，今天追赶建议 ceil(落后)=2 个。
无障碍标签的落后 1.5 与手算一致；其余面板数字未取得，不能宣称界面一致。

## 与设计稿对照

稿：/private/tmp/claude-501/-Users-huyiyang-studio-view/2fc678f6-b0a8-4709-8a6a-b0ca4baa5778/scratchpad/pace-mock.html。
代码保留菜单小条、标题、12% 分格周条、应到线/斜纹、七天圆点、三个数字块。相对设计稿的已有实现差异：原生字体更紧凑，加入账号来源与缓存时间；缺历史数据用空心圆而不虚构实心用量；当前短窗口改为空状态是本次明确要求。以上仅源码对照，真实视觉逐项验收尚待完成。

## 下一步

无需重新构建。重新安装本目录 unaccepted-1063.app，解决系统菜单栏图标遮挡并用其他可用的原生 GUI 路径打开菜单额外项，取得完整小条和展开面板两张真实截图。按截图当时数据重新计算、逐项对照设计；通过后保留1063，否则继续保留1061。不要伪造额度、改系统时间或发额外 Claude 请求启动窗口。
