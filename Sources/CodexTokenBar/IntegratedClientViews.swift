import SwiftUI
import Charts

struct ClientScopePicker: View {
    @ObservedObject private var clients = MultiClientUsageStore.shared
    @AppStorage(ClientDisplayScope.key) private var scope = "codex"
    private var choices: [MultiClientUsagePreference] {
        clients.availablePreferences.filter { clients.displayClientIDs.contains($0.client.rawValue) }
    }
    var showsDiscovery = true
    var plainTabs = false
    init(showsDiscovery: Bool = true, plainTabs: Bool = false) {
        self.showsDiscovery = showsDiscovery
        self.plainTabs = plainTabs
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                HStack(spacing: plainTabs ? 20 : 2) {
                scopeButton("Codex", id: "codex")
                ForEach(choices.prefix(2)) { scopeButton($0.client.displayName, id: $0.client.rawValue) }
                if choices.count > 2 {
                    Menu("更多") { ForEach(choices.dropFirst(2)) { value in Button(value.client.displayName) { scope = value.client.rawValue } } }
                        .menuStyle(.borderlessButton).frame(width: 68)
                }
                scopeButton("汇总", id: "all")
                }.padding(plainTabs ? 0 : 3).background(plainTabs ? Color.clear : AppTheme.solidControlBackground, in: RoundedRectangle(cornerRadius: 8))
                Spacer()
                if ClientPreviewMode.simulated { Text("Codex / Claude 模拟数据").font(.caption.weight(.medium)).foregroundStyle(AppTheme.accentAmber) }
            }
            if showsDiscovery { MultiClientDiscoveryNotice() }
        }.frame(maxWidth: 980, alignment: .leading).task { clients.start() }
    }
    private func scopeButton(_ title: String, id: String) -> some View {
        Button { scope = id } label: {
            HStack(spacing: 6) {
                if id != "all" { Circle().fill(Color(nsColor: NSColor(clientHex: ClientBrand.hex(id)))).frame(width: 7, height: 7) }
                Text(title).font(.system(size: 12, weight: .medium))
            }.padding(.horizontal, plainTabs ? 0 : 12).frame(height: 29)
                .foregroundStyle(scope == id ? AppTheme.accentBlue : .primary)
                .background(!plainTabs && scope == id ? AppTheme.selectedControlBackground : .clear,
                    in: RoundedRectangle(cornerRadius: 6))
                .overlay(alignment: .bottom) {
                    if plainTabs && scope == id {
                        Capsule().fill(AppTheme.accentBlue).frame(height: 2)
                    }
                }
        }.buttonStyle(.plain).accessibilityAddTraits(scope == id ? .isSelected : [])
    }
}

struct ClientQuotaSettingsView: View {
    let codex: AccountQuotaSnapshot
    var quotaItems: [ClientQuotaItem]? = nil
    var showVisibility = true
    @ObservedObject private var clients = MultiClientUsageStore.shared
    @AppStorage(ClientQuotaSelection.key) private var selectionRaw = ""
    private var selection: ClientQuotaSelection { .decode(selectionRaw) }
    private var items: [ClientQuotaItem] {
        selection.arranged(quotaItems ?? ClientQuotaProjection.items(codex: codex,
            localReadings: clients.localQuotaReadings, includeFiveHour: selection.enabled.contains("codex:5h"), preview: ClientPreviewMode.simulated))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("额度填充颜色").font(.headline)
                Spacer()
                Button("恢复默认颜色") { var next = selection; next.colors = [:]; selectionRaw = next.encoded }.font(.caption)
            }
            ForEach(items) { item in
                HStack(spacing: 8) {
                    Circle().fill(Color(nsColor: NSColor(clientHex: item.brand))).frame(width: 7, height: 7)
                    if showVisibility {
                    Toggle(item.title, isOn: Binding(get: { selection.includes(item) }, set: { show in
                        var next = selection
                        if show { next.hidden.remove(item.id); next.enabled.insert(item.id) } else { next.hidden.insert(item.id); next.enabled.remove(item.id) }
                        selectionRaw = next.encoded
                    })).toggleStyle(.checkbox).font(.system(size: 11))
                    } else { Text(item.title).font(.system(size: 11)) }
                    Spacer(minLength: 0)
                    ColorPicker("填充", selection: Binding(get: { Color(nsColor: NSColor(clientHex: selection.colors[item.id] ?? item.fill)) }, set: { color in
                        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
                        var next = selection
                        next.colors[item.id] = String(format: "#%02X%02X%02X", Int(rgb.redComponent * 255), Int(rgb.greenComponent * 255), Int(rgb.blueComponent * 255))
                        selectionRaw = next.encoded
                    }), supportsOpacity: false).labelsHidden().help(item.title + "：自定义额度填充颜色")

                }
            }
            Text("范围跟随主页面；窗口百分比不相加。Claude 只读本地缓存，联网额度关闭。").font(.caption).foregroundStyle(.secondary)
        }
    }

}

struct ClientQuotaRings: View {
    @AppStorage(ClientQuotaSelection.key) private var selectionRaw = ""
    @AppStorage("claude.weeklyPace.fullWindowPercent") private var claudeFullWindowPercent = ClaudeWeeklyPacePlan.defaultFullWindowPercent
    @ObservedObject private var clients = MultiClientUsageStore.shared
    let items: [ClientQuotaItem]
    var body: some View {
        let items = self.items.filter(ClientQuotaSelection.decode(selectionRaw).includes)
        VStack(alignment: .leading, spacing: 14) {
            ForEach(["claudeCode", "claudeDesktop"].filter { client in items.contains(where: { $0.client == client }) }, id: \.self) { client in
                let isDesktop = client == "claudeDesktop"
                ClaudeWeeklyPaceTextView(label: isDesktop ? "Claude Desktop" : "Claude Code",
                    snapshot: isDesktop ? clients.claudeDesktopQuota : clients.claudeQuota,
                    fullWindowPercent: claudeFullWindowPercent)
                    .padding(.bottom, 2)
            }
            ForEach(items.map(\.client).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }, id: \.self) { client in
                VStack(alignment: .leading, spacing: 8) {
                    Label { Text(ClientDisplayScope.title(client)).font(.headline) } icon: {
                        Circle().fill(Color(nsColor: NSColor(clientHex: ClientBrand.hex(client)))).frame(width: 8, height: 8)
                    }
                    VStack(spacing: 8) {
                        ForEach(items.filter { $0.client == client }) { item in
                            ClientQuotaDetailCard(item: item,
                                fill: ClientQuotaSelection.decode(selectionRaw).colors[item.id] ?? item.fill)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Text(items.first { $0.client == client }?.source ?? "").font(.caption).foregroundStyle(.secondary)
                    if client == "claudeCode", items.filter({ $0.client == client }).allSatisfy({ $0.remaining == nil }) {
                        DisclosureGroup("查看接入说明") { Text(ClaudeCapturedQuotaProvider.setup).font(.caption).textSelection(.enabled) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if items.isEmpty { Text("所选客户端暂无本地额度读数").font(.caption).foregroundStyle(.secondary) }
            Text("各窗口独立，不合计额度").font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Every available window owns a full-width row. One or two Pro windows no
/// longer occupy a small intrinsic-width grid at the left of the detail panel.
struct ClientQuotaDetailCard: View {
    let item: ClientQuotaItem
    let fill: String
    var body: some View {
        HStack(spacing: 14) {
            if !item.id.hasSuffix(":api") {
                ClientQuotaDetailRing(item: item, fill: fill).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(item.id.hasSuffix(":api") ? "API 接入" : item.windowTitle + "额度")
                    .font(.system(size: 12, weight: .semibold))
                if !item.id.hasSuffix(":api") {
                    Text(item.resetsAt.map { "重置 " + $0.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)) } ?? "重置时间未知")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if !item.status.isEmpty { Text(item.status).font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.title + " 剩余 " + item.value)
        .accessibilityIdentifier("quota-detail-" + item.id)
    }
}

struct ClientQuotaDetailRing: View {
    let item: ClientQuotaItem
    let fill: String
    var body: some View {
        ZStack {
            Circle().stroke(.secondary.opacity(0.15), lineWidth: 5)
            Circle().trim(from: 0, to: (item.remaining ?? 0) / 100)
                .stroke(Color(nsColor: NSColor(clientHex: fill)), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90)).opacity((item.remaining ?? 0) > 0 ? 1 : 0)
            if let expected = item.expected {
                Rectangle().fill(.primary).frame(width: 2, height: 8).offset(y: -29).rotationEffect(.degrees(expected * 360))
            }
            VStack(spacing: 2) {
                Text(item.value).font(.system(size: 18, weight: .semibold, design: .rounded)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.5)
                Text(item.ringWindowLabel).font(.system(size: 9)).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.5)
            }.frame(width: 46)
        }.frame(width: 60, height: 60).padding(3)
    }
}

/// Two independent half tracks share a circular outline. Never draws an upper semicircle gauge.
struct ClientPairedQuotaRing: View {
    @AppStorage(ClientQuotaSelection.key) private var selectionRaw = ""
    let left: ClientQuotaItem
    let right: ClientQuotaItem?
    var body: some View {
        VStack(spacing: 5) {
            ZStack {
                MatchedStrokeMorphParticipant(ids: Set([left.id] + (right.map { [$0.id] } ?? [])), size: CGSize(width: ClientSidebarMetrics.ringSize, height: ClientSidebarMetrics.ringSize)) {
                    ZStack {
                        if let right {
                            Circle().trim(from: 0.006, to: 0.494).stroke(.white.opacity(0.15), lineWidth: 3).rotationEffect(.degrees(90))
                            half(left, rotation: 90)
                            Circle().trim(from: 0.006, to: 0.494).stroke(.white.opacity(0.15), lineWidth: 3).rotationEffect(.degrees(-90))
                            half(right, rotation: -90)
                        } else {
                            Circle().stroke(.white.opacity(0.15), lineWidth: 3)
                            Circle().trim(from: 0, to: (left.remaining ?? 0) / 100)
                                .stroke(Color(nsColor: NSColor(clientHex: ClientQuotaSelection.decode(selectionRaw).colors[left.id] ?? left.fill)), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                                .rotationEffect(.degrees(-90)).opacity((left.remaining ?? 0) > 0 ? 1 : 0)
                        }
                        if let expected = left.expected {
                            Rectangle().fill(.white).frame(width: 1.5, height: 7).offset(y: -ClientSidebarMetrics.ringSize / 2).rotationEffect(.degrees(right == nil ? expected * 360 : 180 + expected * 180))
                        }
                        if let expected = right?.expected {
                            Rectangle().fill(.white).frame(width: 1.5, height: 7).offset(y: -ClientSidebarMetrics.ringSize / 2).rotationEffect(.degrees(expected * 180))
                        }
                    }.frame(width: ClientSidebarMetrics.ringSize, height: ClientSidebarMetrics.ringSize)
                }
                // Only strokes participate in path replacement. Values stay in
                // the normal disclosure fade instead of waiting for handoff.
                if let right {
                    HStack(spacing: 1) {
                        pairedValue(left)
                        Rectangle().fill(.white.opacity(0.35)).frame(width: 1, height: 8)
                        pairedValue(right)
                    }
                } else {
                    Text(left.remaining == nil ? left.compactValue : left.value).font(.system(size: 14, weight: .medium, design: .rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                }
            }.frame(width: ClientSidebarMetrics.ringSize, height: ClientSidebarMetrics.ringSize)
                .anchorPreference(key: ClientQuotaMorphAnchors.self, value: .bounds) { anchor in
                    var values = ["ring:" + left.id: anchor]
                    if let right { values["ring:" + right.id] = anchor }
                    return values
                }
            VStack(spacing: 3) {
                if let pool = sharedWindowPool {
                    Text(pool).font(.system(size: 9))
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(nil).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(alignment: .top, spacing: 0) {
                    windowLabel(left)
                    if let right { windowLabel(right) }
                }
                if let right, right.client != left.client {
                    HStack(spacing: 2) { legend(left); legend(right) }
                } else { legend(left, linkedIDs: [left.id] + (right.map { [$0.id] } ?? [])) }
            }.frame(width: 68)
        }.frame(width: 74).padding(.vertical, 3).contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .help(([left] + (right.map { [$0] } ?? [])).map { $0.title + " · " + $0.accessibleValue + "\n" + $0.source }.joined(separator: "\n"))
            .accessibilityLabel(right.map { "左侧 \(left.title) \(left.accessibleValue)，右侧 \($0.title) \($0.accessibleValue)" } ?? "\(left.title) \(left.remaining == nil ? "" : "剩余 ")\(left.accessibleValue)，完整圆环")
    }
    private func half(_ item: ClientQuotaItem, rotation: Double) -> some View {
        Circle().trim(from: 0.006, to: 0.006 + 0.488 * (item.remaining ?? 0) / 100)
            .stroke(Color(nsColor: NSColor(clientHex: ClientQuotaSelection.decode(selectionRaw).colors[item.id] ?? item.fill)), style: StrokeStyle(lineWidth: 3, lineCap: .round))
            // Round only the moving progress tip. Fixed joins belong to the
            // half track; overlapping round caps there look like extra dots.
            .clipShape(ClientQuotaHalfJoinClip())
            .rotationEffect(.degrees(rotation)).opacity((item.remaining ?? 0) > 0 ? 1 : 0)
    }
    private func pairedValue(_ item: ClientQuotaItem) -> some View {
        // Each candidate reports its complete glyph width. Automatic text
        // scaling inside a 20pt frame can still produce a truncated number.
        ViewThatFits(in: .horizontal) {
            valueText(item.compactValue, size: 11)
            valueText(item.compactValue, size: 9)
            valueText(item.compactValue, size: 7)
            valueText(item.compactValue, size: 6)
        }.frame(width: 20)
    }
    private func valueText(_ value: String, size: CGFloat) -> some View {
        Text(value).font(.system(size: size, weight: .medium, design: .rounded))
            .monospacedDigit().fixedSize(horizontal: true, vertical: true)
    }
    // Keep the pool name once at the full label width instead of squeezing
    // "第三方模型 · 5h" into each 34pt half. Unrecognized labels wrap intact.
    private func windowParts(_ item: ClientQuotaItem) -> (pool: String?, period: String) {
        let parts = item.windowTitle.components(separatedBy: " · ")
        guard parts.count > 1, let period = parts.last,
              ["5h", "7d", "5小时", "7天"].contains(period) else {
            return (nil, item.windowTitle)
        }
        return (parts.dropLast().joined(separator: " · "),
                period == "5h" ? "5小时" : period == "7d" ? "7天" : period)
    }
    private var sharedWindowPool: String? {
        guard let pool = windowParts(left).pool else { return nil }
        if let right, right.client != left.client || windowParts(right).pool != pool { return nil }
        return pool
    }
    private func windowLabel(_ item: ClientQuotaItem) -> some View {
        Text(sharedWindowPool == nil ? item.windowTitle : windowParts(item).period).font(.system(size: 9))
            .foregroundStyle(Color(nsColor: NSColor(clientHex: ClientQuotaSelection.decode(selectionRaw).colors[item.id] ?? item.fill)))
            .lineLimit(nil).multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: right == nil ? 68 : 34)
    }
    private func legend(_ item: ClientQuotaItem, linkedIDs: [String]? = nil) -> some View {
        let ids = linkedIDs ?? [item.id]
        return HStack(spacing: 3) {
            MatchedStrokeMorphParticipant(ids: Set(ids.map { "marker:" + $0 }), size: CGSize(width: 5, height: 5)) {
                Circle().fill(Color(nsColor: NSColor(clientHex: item.brand))).frame(width: 5, height: 5)
            }.anchorPreference(key: ClientQuotaMorphAnchors.self, value: .bounds) { anchor in
                Dictionary(uniqueKeysWithValues: ids.map { ("marker:" + $0, anchor) })
            }
            Text(item.shortClientTitle).lineLimit(nil).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }.font(.system(size: 10)).foregroundStyle(.white.opacity(0.8))
    }
}

private struct ClientQuotaHalfJoinClip: Shape {
    func path(in rect: CGRect) -> Path {
        // A wide outline clips only the two butt-ended join planes, leaving
        // the curved edges and the moving round tip untouched.
        Circle().trim(from: 0.006, to: 0.494).path(in: rect)
            .strokedPath(StrokeStyle(lineWidth: 12, lineCap: .butt))
    }
}
