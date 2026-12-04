# 1063 已安装并运行；面板离屏验收通过，菜单栏小条实拍仍未通过

最终本机 /Applications/Codex Token Bar.app 为 0.9.11 build 1063，进程 43820；codesign --verify --deep --strict 通过。未退回 1061。源码仍为 c8e49da 的实现，本轮未修产品代码或重打包。

证据目录：/Users/huyiyang/AI agent/Codex/_keep/projects/codex-token-dashboard-worktrees/claude-weekly-pace-20261205/artifacts/acceptance-1063/final-validation/

- menubar-real-obstructed.png：真实桌面截图 revealed.png 的裁剪，小条被菜单栏布局遮住，不能作为合格的菜单栏验收图。
- panel-offscreen.png：离屏渲染图。render.swift 直接拼接现有 ClaudeWeeklyPaceAccountPanel、周节奏计算、主题、官方缓存读取源码，以 SwiftUI ImageRenderer 2× 渲染；不是已安装应用展开后的实拍。渲染传入 history=nil，所以圆点只验证无历史数据状态，不能证明本机历史数据的显示。缓存与周额度均由产品的真实只读代码读取，未造额度、未发 Claude 请求。
- real-data.json：该次渲染的采样时间、真实数据及产品计算结果。render.swift 为本机诊断产物，不属于发布源码。

## 独立手算

渲染时刻 2026-12-05 07:51:12 +08:00；缓存采样 07:03:01；实际周用量23%。官方重置 2026-12-09 19:00:00 +08:00（本次缓存是整点，比旧交接的18:59:59晚1秒）。开始12月2日19:00，目标12月8日19:00。

用 Python datetime 独立算，不调用产品算法：

- 应到 = 已过时间 / 6天 ×100 = 42.259259%，界面42%。
- 落后 = (42.259259−23)/12 = 1.604938窗，界面1.6。
- 剩余 = (100−23)/12 = 6.416667窗，界面6.4。
- 距目标3天11小时8分48秒；每天 = 6.416667 / 剩余天数 = 1.852149，界面1.9。
- 今天追赶 ceil(1.604938)=2，界面2。

渲染面板五项均一致；已安装应用无障碍标签也为23%、落后1.6。未声称已安装应用其余数字已实拍核实。

## 与设计稿逐项对照

在离屏图中确认标题、提前一天的目标说明、12%分格、实际填充、追赶斜纹、应到标记线、0/100刻度、7列日圆点、今天高亮、3个指标卡均存在，文字无裁切。布局更紧凑；增加Claude Desktop来源和缓存采样时间。颜色用原生主题，已用文字为深色；目标标注居中在线上方，而设计稿在线右侧。圆点图例另起一行，实用和建议分上下两行。无短窗口时显示“当前没有进行中的5小时窗口”，符合真实状态。

未验证实心/半实心历史圆点（诊断没有加载历史）；未取得常驻小条的合格实拍，也未取得真实展开面板截图，不能宣称全部视觉验收完成。

## 操作与清理

沿用此前留下的tokenbar_1063_verification临时诊断入口；修正其PID及Foundation对象JSON序列化，只投递菜单栏区域鼠标事件和AXPress，未操作微信。真实点击没有可靠展开Token Bar。未更改系统权限或签名。入口已移除，local.wechat.visual-bridge已kickstart恢复原实现，native_service.py对HEAD无差异。

为尝试解决隐藏，Token Bar偏好项“NSStatusItem Preferred Position Item-0”从11088改为250，仅该应用布局偏好；仍不能解决系统菜单栏遮挡。保留1063运行。
