import AppKit
import SwiftUI

struct ClaudeWeeklyPaceAccount: Identifiable, Equatable {
    let client: String
    let label: String
    let snapshot: ClaudeLocalQuota

    var id: String { client + ":" + (snapshot.source ?? "local-statusline") }

    @MainActor static func available(in store: MultiClientUsageStore, now: Date, fullWindowPercent: Double) -> [Self] {
        [
            Self(client: "claudeCode", label: "Claude Code", snapshot: store.claudeQuota),
            Self(client: "claudeDesktop", label: "Claude Desktop", snapshot: store.claudeDesktopQuota)
        ]
        .filter { ClaudeWeeklyPacePlan(snapshot: $0.snapshot, now: now, fullWindowPercent: fullWindowPercent) != nil }
        .sorted { ($0.snapshot.capturedAt ?? .distantPast) > ($1.snapshot.capturedAt ?? .distantPast) }
    }

    @MainActor func history(in store: MultiClientUsageStore) -> ClientQuotaHistory? {
        let source = snapshot.source ?? "local-statusline"
        return store.quotaHistories.first {
            $0.client == client && $0.pool.isEmpty && ClientQuotaSourceIdentity.sameScope($0.source, source)
        }
    }
}

@MainActor
final class ClaudeWeeklyPaceMenuBarController: NSObject {
    static let shared = ClaudeWeeklyPaceMenuBarController()
    private let store = MultiClientUsageStore.shared
    private let historyConsumer = UUID()
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var clock: Timer?
    private var started = false

    private override init() {
        super.init()
        popover.behavior = .transient
        popover.animates = true
        popover.contentSize = NSSize(width: 392, height: 560)
        popover.contentViewController = NSHostingController(rootView: ClaudeWeeklyPacePopover(store: store))
    }

    func start() {
        guard !started else { return }
        started = true
        store.setQuotaHistoryDemand(.dashboard, consumer: historyConsumer)
        ensureStatusItem()
        refresh()
        clock = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        ensureStatusItem()
        guard let button = statusItem?.button else { return }
        let now = Date()
        let windowPercent = ClaudeWeeklyPacePlan.defaultFullWindowPercent
        guard let account = ClaudeWeeklyPaceAccount.available(in: store, now: now, fullWindowPercent: windowPercent).first,
              let plan = ClaudeWeeklyPacePlan(snapshot: account.snapshot, now: now, fullWindowPercent: windowPercent) else {
            button.attributedTitle = Self.titleWithoutReading
            button.toolTip = "Claude 周额度节奏：等待本地额度缓存"
            button.setAccessibilityLabel(button.toolTip)
            return
        }

        let delta = abs(plan.targetGapFullWindows)
        let deltaText = (plan.pace == .behind ? "↓" : "↑") + String(format: "%.1f窗", delta)
        let deltaColor: NSColor = plan.pace == .behind ? .systemOrange : .systemGreen
        let attributed = NSMutableAttributedString(string: "Claude ", attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.labelColor
        ])
        let attachment = NSTextAttachment()
        attachment.image = Self.miniGauge(used: plan.weeklyUsedPercent, target: plan.targetWeeklyUsedPercent,
                                         pace: plan.pace)
        attachment.bounds = CGRect(x: 0, y: -1, width: 62, height: 10)
        attributed.append(NSAttributedString(attachment: attachment))
        attributed.append(NSAttributedString(string: "  \(ClaudeWeeklyPaceText.percent(plan.weeklyUsedPercent))  ", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.labelColor
        ]))
        attributed.append(NSAttributedString(string: deltaText, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: deltaColor
        ]))
        button.attributedTitle = attributed
        button.toolTip = "\(account.label)：已用 \(ClaudeWeeklyPaceText.percent(plan.weeklyUsedPercent))；\(ClaudeWeeklyPaceText.paceLabel(plan.pace)) \(String(format: "%.1f", delta)) 个窗口"
        button.setAccessibilityLabel(button.toolTip)
    }

    private static let windowPercentKey = "claude.weeklyPace.fullWindowPercent"
    private static let titleWithoutReading = NSAttributedString(string: "Claude —", attributes: [
        .font: NSFont.systemFont(ofSize: 13, weight: .medium),
        .foregroundColor: NSColor.secondaryLabelColor
    ])

    private func ensureStatusItem() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        item.button?.sendAction(on: [.leftMouseUp])
        statusItem = item
    }

    @objc private func togglePopover() {
        guard let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            refresh()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    private static func miniGauge(used: Double, target: Double, pace: ClaudeWeeklyPacePlan.Pace) -> NSImage {
        let size = NSSize(width: 62, height: 10)
        let image = NSImage(size: size, flipped: false) { rect in
            let track = NSRect(x: 0, y: 1, width: rect.width, height: 8)
            NSColor.quaternaryLabelColor.setFill()
            NSBezierPath(roundedRect: track, xRadius: 4, yRadius: 4).fill()
            let fill = NSRect(x: 0, y: 1, width: rect.width * CGFloat(min(100, max(0, used)) / 100), height: 8)
            (pace == .behind ? NSColor.systemOrange : NSColor.systemGreen).setFill()
            NSBezierPath(roundedRect: fill, xRadius: 4, yRadius: 4).fill()
            NSColor.labelColor.setFill()
            let markerX = rect.width * CGFloat(min(100, max(0, target)) / 100)
            NSBezierPath(rect: NSRect(x: markerX - 1, y: 0, width: 2, height: 10)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}

private struct ClaudeWeeklyPacePopover: View {
    @ObservedObject var store: MultiClientUsageStore
    private let fullWindowPercent = ClaudeWeeklyPacePlan.defaultFullWindowPercent

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            let accounts = ClaudeWeeklyPaceAccount.available(in: store, now: timeline.date,
                                                              fullWindowPercent: fullWindowPercent)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(accounts) { account in
                        if let plan = ClaudeWeeklyPacePlan(snapshot: account.snapshot, now: timeline.date,
                                                          fullWindowPercent: fullWindowPercent) {
                            ClaudeWeeklyPaceAccountPanel(account: account, plan: plan,
                                history: account.history(in: store), store: store, now: timeline.date)
                        }
                    }
                    if accounts.isEmpty {
                        Label("等待 Claude 本地额度缓存", systemImage: "clock.arrow.circlepath")
                            .font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 100)
                    }
                }
                .padding(16)
            }
            .frame(width: 392, height: min(560, max(160, CGFloat(accounts.count) * 500)))
            .background(AppTheme.panelBackground)
        }
        .accessibilityIdentifier("claude-weekly-pace-popover")
    }
}

private struct ClaudeWeeklyPaceAccountPanel: View {
    let account: ClaudeWeeklyPaceAccount
    let plan: ClaudeWeeklyPacePlan
    let history: ClientQuotaHistory?
    let store: MultiClientUsageStore
    let now: Date

    private var targetDate: Date { plan.weeklyResetsAt.addingTimeInterval(-ClaudeWeeklyPacePlan.earlyFinishLeadTime) }
    private var days: [ClaudeWeeklyPaceDay] {
        ClaudeWeeklyPaceDay.build(plan: plan, history: history, now: now)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(account.label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            conclusion
            WeeklyPaceProgressBar(plan: plan)
            dailyDots
            metrics
            fiveHourWindow
            if account.snapshot.state == "available", let captured = account.snapshot.capturedAt {
                Text("本地缓存采样于 \(captured.formatted(date: .omitted, time: .shortened))")
                    .font(.system(size: 10)).foregroundStyle(.tertiary)
            }
        }
        .padding(13)
        .background(AppTheme.panelBackgroundAlt, in: RoundedRectangle(cornerRadius: 11))
        .accessibilityIdentifier("claude-weekly-pace-account-\(account.client)")
    }

    private var conclusion: some View {
        VStack(alignment: .leading, spacing: 4) {
            Group {
                switch plan.pace {
                case .behind:
                    (Text("落后 ").foregroundColor(.primary)
                     + Text("\(abs(plan.targetGapFullWindows), specifier: "%.1f") 个窗口").foregroundColor(AppTheme.accentAmber)
                     + Text(" · 今天再开 \(plan.suggestedAdditionalWindowsToday) 个").foregroundColor(.primary))
                case .onTrack:
                    (Text("正好").foregroundColor(AppTheme.accentGreen)
                     + Text(" · 按每天 \(dailyWindowTarget) 个即可").foregroundColor(.primary))
                case .ahead:
                    (Text("超前 \(abs(plan.targetGapFullWindows), specifier: "%.1f") 个窗口").foregroundColor(AppTheme.accentGreen)
                     + Text(" · 按每天 \(dailyWindowTarget) 个即可").foregroundColor(.primary))
                }
            }
            .font(.system(size: 17, weight: .semibold))
            .fixedSize(horizontal: false, vertical: true)
            Text("目标：\(targetDate.formatted(.dateTime.weekday(.abbreviated).hour(.twoDigits(amPM: .omitted)).minute())) 前用完（比重置提前 1 天）")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private var dailyWindowTarget: Int {
        Int(ceil(max(0, plan.requiredWindowsPerDayUntilTarget ?? 0)))
    }

    private var dailyDots: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("本周每天开了几个窗口").font(.system(size: 11)).foregroundStyle(.secondary)
            HStack(spacing: 3) {
                ForEach(days) { day in
                    VStack(spacing: 5) {
                        Text(day.isResetDay ? "重置" : day.isToday ? "今天" : weekday(day.date))
                            .font(.system(size: 9, weight: day.isToday ? .semibold : .regular))
                            .lineLimit(1).minimumScaleFactor(0.7)
                            .foregroundStyle(day.isToday ? AppTheme.textPrimary : .secondary)
                        HStack(spacing: 2) {
                            actualDots(for: day)
                        }.frame(height: 10)
                        HStack(spacing: 2) {
                            suggestedDots(for: day)
                        }.frame(height: 10)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 5)
                    .background(day.isToday ? AppTheme.selectedControlBackground : .clear,
                                in: RoundedRectangle(cornerRadius: 6))
                    .overlay {
                        if day.isToday {
                            RoundedRectangle(cornerRadius: 6).stroke(AppTheme.borderStrong, lineWidth: 1)
                        }
                    }
                }
            }
            HStack(spacing: 10) {
                Label("实心=已用窗口", systemImage: "circle.fill").foregroundStyle(AppTheme.accentGreen)
                Label("虚线=建议", systemImage: "circle.dashed").foregroundStyle(AppTheme.accentAmber)
            }.font(.system(size: 9)).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func actualDots(for day: ClaudeWeeklyPaceDay) -> some View {
        let full = min(day.fullWindowDots, 5)
        ForEach(0..<full, id: \.self) { _ in Circle().fill(AppTheme.accentGreen).frame(width: 8, height: 8) }
        if day.hasPartialWindowDot { HalfWindowDot().frame(width: 8, height: 8) }
        if day.fullWindowDots > full { Text("+\(day.fullWindowDots - full)").font(.system(size: 7)) }
        if day.actualWindows == nil { Circle().stroke(AppTheme.borderStrong, lineWidth: 1).frame(width: 8, height: 8) }
    }

    @ViewBuilder private func suggestedDots(for day: ClaudeWeeklyPaceDay) -> some View {
        let shown = min(day.suggestedWindows, 5)
        ForEach(0..<shown, id: \.self) { _ in Circle().strokeBorder(AppTheme.accentAmber, style: StrokeStyle(lineWidth: 1, dash: [2, 1]))
            .foregroundStyle(AppTheme.accentAmber).frame(width: 8, height: 8) }
        if day.suggestedWindows > shown { Text("+\(day.suggestedWindows - shown)").font(.system(size: 7)).foregroundStyle(AppTheme.accentAmber) }
    }

    private var metrics: some View {
        HStack(spacing: 7) {
            metric(value: String(format: "%.1f 窗", plan.remainingFullWindows), label: "剩余周额度 · \(ClaudeWeeklyPaceText.percent(plan.remainingWeeklyPercent))")
            metric(value: ClaudeWeeklyPaceText.countdown(targetDate.timeIntervalSince(now)), label: "距目标时间")
            metric(value: String(format: "每天 %.1f 个", plan.requiredWindowsPerDayUntilTarget ?? 0), label: "照此节奏用完")
        }
    }

    private func metric(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.system(size: 14, weight: .semibold, design: .rounded)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.75)
            Text(label).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(2)
        }
        .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
        .padding(.horizontal, 8).padding(.vertical, 7)
        .background(AppTheme.insetBackground, in: RoundedRectangle(cornerRadius: 8))
    }

    private var fiveHourWindow: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let window = plan.activeFiveHourWindow, let reset = window.resetsAt {
                HStack {
                    Text("当前 5 小时窗口").font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    Text("\(clockCountdown(reset.timeIntervalSince(now))) 后重置")
                        .font(.system(size: 10, weight: .medium, design: .rounded)).monospacedDigit()
                }
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(AppTheme.insetBackground)
                        Capsule().fill(AppTheme.accentBlue)
                            .frame(width: proxy.size.width * CGFloat(window.usedPercent / 100))
                    }
                }.frame(height: 8)
                Text("已用 \(ClaudeWeeklyPaceText.percent(window.usedPercent))")
                    .font(.system(size: 9)).foregroundStyle(.tertiary)
            } else {
                Text("当前 5 小时窗口").font(.system(size: 11)).foregroundStyle(.secondary)
                Text("当前没有进行中的 5 小时窗口")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
    }

    private func weekday(_ date: Date) -> String {
        let weekday = Calendar.current.component(.weekday, from: date)
        let symbols = Calendar.current.shortWeekdaySymbols
        return symbols.indices.contains(weekday - 1) ? symbols[weekday - 1] : "—"
    }

    private func clockCountdown(_ interval: TimeInterval) -> String {
        guard interval > 0 else { return "等待更新" }
        let totalMinutes = Int(interval / 60)
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        return "\(hours) 小时 \(minutes) 分钟"
    }
}

private struct WeeklyPaceProgressBar: View {
    let plan: ClaudeWeeklyPacePlan

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            GeometryReader { proxy in
                let width = proxy.size.width
                let actualX = width * CGFloat(plan.weeklyUsedPercent / 100)
                let targetX = width * CGFloat(plan.targetWeeklyUsedPercent / 100)
                let hatchStart = min(actualX, targetX)
                let hatchWidth = abs(targetX - actualX)
                let segmentCount = max(1, Int(ceil(100 / plan.fullWindowPercent)) - 1)
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 6).fill(AppTheme.insetBackground)
                        .frame(height: 26).offset(y: 21)
                    RoundedRectangle(cornerRadius: 6)
                        .fill(plan.pace == .behind ? AppTheme.accentAmber : AppTheme.accentGreen)
                        .frame(width: actualX, height: 26).offset(y: 21)
                    HatchGap().stroke(AppTheme.accentAmber.opacity(0.6), lineWidth: 1)
                        .frame(width: hatchWidth, height: 26)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .offset(x: hatchStart, y: 21)
                    ForEach(1...segmentCount, id: \.self) { segment in
                        Rectangle().fill(AppTheme.panelBackground.opacity(0.75))
                            .frame(width: 1, height: 26).offset(x: width * CGFloat(Double(segment) * plan.fullWindowPercent / 100), y: 21)
                    }
                    Text("此刻应到 \(ClaudeWeeklyPaceText.percent(plan.targetWeeklyUsedPercent))")
                        .font(.system(size: 9, weight: .medium)).fixedSize()
                        .position(x: min(max(targetX, 48), width - 48), y: 9)
                    Rectangle().fill(AppTheme.textPrimary).frame(width: 2, height: 35)
                        .position(x: targetX, y: 34)
                    Text("已用 \(ClaudeWeeklyPaceText.percent(plan.weeklyUsedPercent))")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(AppTheme.textPrimary)
                        .position(x: min(max(actualX / 2, 38), width - 38), y: 34)
                }
            }
            .frame(height: 50)
            HStack {
                Text("0")
                Spacer()
                Text("每格 = 1 个 5 小时窗口（\(ClaudeWeeklyPaceText.percent(plan.fullWindowPercent))）")
                Spacer()
                Text("100%")
            }
            .font(.system(size: 9)).foregroundStyle(.secondary)
        }
        .accessibilityIdentifier("claude-weekly-progress-bar")
    }
}

private struct HatchGap: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let stride: CGFloat = 7
        var start = -rect.height
        while start < rect.width {
            path.move(to: CGPoint(x: start, y: rect.height))
            path.addLine(to: CGPoint(x: start + rect.height, y: 0))
            start += stride
        }
        return path
    }
}

private struct HalfWindowDot: View {
    var body: some View {
        ZStack {
            Circle().fill(AppTheme.accentGreen)
                .overlay(alignment: .trailing) { AppTheme.panelBackgroundAlt.frame(width: 4) }
                .overlay { Circle().stroke(AppTheme.accentGreen, lineWidth: 1) }
                .clipShape(Circle())
        }
    }
}
