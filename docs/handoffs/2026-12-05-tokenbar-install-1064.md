# 1064：Claude 周进度图形面板与本地自然日

## 改动

- IntegratedClientViews 和 MultiClientUsageViews 的 Claude Code / Desktop 都改用 ClaudeWeeklyPacePanelView。顶部 24pt 大字显示每天所需窗口数，直接比较日常每天 2 个窗口能否提前一天用完。
- ClaudeWeeklyPaceDailyDots 从原菜单栏面板提取，共享实心、半实心、空心圆点绘制；标注本机周几和日期，突出今天。窗口仍按每个约占周额度 12% 估算。
- Calendar.current 切自然日，结束日截断到官方重置时刻；本地重置时钟与剩余时间一起显示。七天滚动周期可能碰到八个日期，条带保留七列并始终包含今天；首个部分日期结束后移出。
- 历史只使用当前周期、同一来源的本地采样。优先用午夜前 20 分钟内的基线，否则用当天首末采样计算已记录增量。没有足够采样显示无记录，未来显示横线；不把多日缺口视为零或硬分配。

## 本机历史检查

只读查询 multi-client-usage.sqlite：12/03、12/04 没有 Claude 记录，12/02 只有一条旧周期记录；不能恢复完整每日窗口。12/05 周用量采样均为 23%，当天已记录增量为零。原始分日计数见 artifacts/acceptance-1064/history-sample-counts.json。

## 验证与安装

已安装 /Applications/Codex Token Bar.app，版本 0.9.11 build 1064，运行 PID 91992。codesign --verify --deep --strict 通过；release 打包资源检查和诊断导出检查通过。1063 原应用已备份到 artifacts/acceptance-1064/backup-1063.app，替换下来的原包另存为 replaced-1063.app。

swift test 最终退出码 0：主应用 XCTest 2705 项，37 跳过、零失败；Swift Testing 692 项、80 套件通过；其他辅助目标也通过。完整日志 swift-test.log。首轮旧测试 MultiClientQuotaAutodiscoveryTests 假定宿主未安装 CLI，导致断言失败；已改为按实际 detections 验证显示状态，不再依赖宿主环境，额度独立性断言仍保留。

实机截图 panel-installed-1064.png：已安装应用设置→多客户端用量→Claude Desktop，完整显示每天需 1.9 个窗口、每天 2 个可提前一天用完、剩余约 6.3 窗、周三 19:00 重置、七列日期、今天高亮、半实心历史增量、空心建议和两天无记录。截图时本地缓存已更新到周使用 24%。这不是离屏渲染。Code 当前 API 接入，无法用本机真实数据验证其周额度状态；两客户端复用同一组件。

GUI 通过 cua-driver 执行；设置页滚轮无效，最后以字段 focus + PageDown 定位成功。未修改系统权限、时钟或额度缓存，未主动请求 Claude。
