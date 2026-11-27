import AppKit
import AVFoundation
import Combine
import CodexMeterCore
import SwiftUI
import UserNotifications

private enum AppRuntime {
    static let environment = ProcessInfo.processInfo.environment
    static let mode = RuntimeMode.resolved(environment: environment)
    static let timeFormatter = QuotaTimeFormatter(
        calendar: .current,
        locale: Locale(identifier: "zh_CN")
    )

    static func quotaProvider() -> any QuotaProviding {
        let local = CompositeQuotaProvider(homeDirectory: homeDirectory)
        guard mode == .production else { return local }
        return OnDemandQuotaProvider(local: local, live: AppServerQuotaClient())
    }

    static let homeDirectory: URL = {
        guard case .diagnostics = mode,
              let override = environment["CODEX_METER_DIAGNOSTICS_HOME"]?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !override.isEmpty else {
            return FileManager.default.homeDirectoryForCurrentUser
        }
        return URL(fileURLWithPath: override, isDirectory: true).standardizedFileURL
    }()
}

@main
struct CodexMeterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

private enum PanelMetrics {
    static let cardWidth: CGFloat = 360
    static func cardHeight(for snapshot: QuotaSnapshot) -> CGFloat {
        snapshot.showsSecondaryQuota ? 220 : 170
    }
    static let windowPadding: CGFloat = 14
    static let width: CGFloat = cardWidth + windowPadding * 2
    static func height(for snapshot: QuotaSnapshot) -> CGFloat {
        cardHeight(for: snapshot) + windowPadding * 2
    }
    static let verticalGap: CGFloat = 14
    static let screenPadding: CGFloat = 8
}

private final class StatusPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let quotaStore = QuotaStore(
        runtimeMode: AppRuntime.mode,
        provider: AppRuntime.quotaProvider()
    )
    private var statusItem: NSStatusItem?
    private var panelWindow: NSPanel?
    private var outsideClickMonitor: Any?
    private var snapshotCancellable: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        configureStatusItem()
        configurePanelWindow()
        configureWakeRefreshObservers()
        quotaStore.start()

        snapshotCancellable = Publishers.CombineLatest3(
            quotaStore.$snapshot,
            quotaStore.$referenceDate,
            quotaStore.$statusItemDisplayMode
        ).sink { [weak self] snapshot, referenceDate, displayMode in
            self?.updateStatusItem(
                with: snapshot,
                referenceDate: referenceDate,
                displayMode: displayMode
            )
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        stopOutsideClickMonitor()
        snapshotCancellable?.cancel()
        snapshotCancellable = nil
        quotaStore.stop()
        if case .diagnostics = AppRuntime.mode,
           let suiteName = AppRuntime.mode.preferencesSuiteName {
            AppRuntime.mode.makeUserDefaults().removePersistentDomain(forName: suiteName)
        }
    }

    private func configureStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item

        guard let button = item.button else { return }
        button.target = self
        button.action = #selector(togglePanelFromStatusItem)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.imagePosition = .imageOnly
        button.setAccessibilityIdentifier(CodexMeterAccessibilityID.statusItem)
        updateStatusItem(
            with: quotaStore.snapshot,
            referenceDate: quotaStore.referenceDate,
            displayMode: quotaStore.statusItemDisplayMode
        )
    }

    private func configurePanelWindow() {
        let panel = StatusPanel(
            contentRect: NSRect(x: 0, y: 0, width: PanelMetrics.width, height: PanelMetrics.height(for: quotaStore.snapshot)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentViewController = NSHostingController(
            rootView: StatusPanelView(store: quotaStore)
        )
        self.panelWindow = panel
    }

    private func configureWakeRefreshObservers() {
        let notificationCenter = NSWorkspace.shared.notificationCenter
        notificationCenter.addObserver(
            self,
            selector: #selector(refreshAfterSleepOrUnlock),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        notificationCenter.addObserver(
            self,
            selector: #selector(refreshAfterSleepOrUnlock),
            name: NSWorkspace.screensDidWakeNotification,
            object: nil
        )
        notificationCenter.addObserver(
            self,
            selector: #selector(refreshAfterSleepOrUnlock),
            name: NSWorkspace.sessionDidBecomeActiveNotification,
            object: nil
        )
    }

    private func updateStatusItem(
        with snapshot: QuotaSnapshot,
        referenceDate: Date,
        displayMode: StatusItemDisplayMode
    ) {
        updatePanelSize(for: snapshot)
        guard let statusItem, let button = statusItem.button else { return }
        let presentation = StatusItemPresentation.make(
            snapshot: snapshot,
            referenceDate: referenceDate,
            formatter: AppRuntime.timeFormatter,
            displayMode: displayMode
        )
        let image = makeStatusImage(
            title: presentation.title,
            textColor: snapshot.tagTextColor,
            backgroundColor: snapshot.tagBackgroundColor
        )
        button.image = image
        button.toolTip = presentation.tooltip
        button.setAccessibilityLabel(presentation.accessibilityLabel)
        statusItem.length = image.size.width
    }

    private func updatePanelSize(for snapshot: QuotaSnapshot) {
        guard let panelWindow else { return }
        let height = PanelMetrics.height(for: snapshot)
        guard panelWindow.frame.height != height else { return }
        var frame = panelWindow.frame
        frame.origin.y += frame.height - height
        frame.size.height = height
        panelWindow.setFrame(frame, display: true)
        if panelWindow.isVisible, let button = statusItem?.button {
            positionPanel(relativeTo: button)
        }
    }

    private func togglePanel() {
        guard let button = statusItem?.button, let panelWindow else { return }

        if panelWindow.isVisible {
            closePanel()
        } else {
            quotaStore.refreshDisplayDate()
            positionPanel(relativeTo: button)
            NSApp.activate(ignoringOtherApps: true)
            panelWindow.makeKeyAndOrderFront(nil)
            startOutsideClickMonitor()
            quotaStore.refresh(trigger: .manual)
        }
    }

    @objc private func togglePanelFromStatusItem() {
        togglePanel()
    }

    private func makeStatusImage(title: String, textColor: NSColor, backgroundColor: NSColor) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        let attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: font,
                .foregroundColor: textColor,
                .kern: -0.2
            ]
        )
        let horizontalPadding: CGFloat = 5
        let width = ceil(attributedTitle.size().width + horizontalPadding * 2)
        let size = NSSize(width: width, height: NSStatusBar.system.thickness)
        return NSImage(size: size, flipped: false) { rect in
            let tagRect = NSRect(
                x: 0,
                y: floor((rect.height - 17) / 2),
                width: rect.width,
                height: 17
            )
            backgroundColor.setFill()
            NSBezierPath(roundedRect: tagRect, xRadius: 5, yRadius: 5).fill()
            let titleSize = attributedTitle.size()
            attributedTitle.draw(in: NSRect(
                x: horizontalPadding,
                y: floor((rect.height - titleSize.height) / 2),
                width: titleSize.width,
                height: titleSize.height
            ))
            return true
        }
    }

    private func closePanel() {
        panelWindow?.orderOut(nil)
        stopOutsideClickMonitor()
    }

    private func positionPanel(relativeTo anchorView: NSView) {
        guard let window = anchorView.window else { return }
        let anchorRectInWindow = anchorView.convert(anchorView.bounds, to: nil)
        let anchorRect = window.convertToScreen(anchorRectInWindow)
        let visibleFrame = (window.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        let proposedX = anchorRect.midX - PanelMetrics.width / 2
        let x = min(
            max(proposedX, visibleFrame.minX + PanelMetrics.screenPadding),
            visibleFrame.maxX - PanelMetrics.width - PanelMetrics.screenPadding
        )
        let y = anchorRect.minY - PanelMetrics.height(for: quotaStore.snapshot) - PanelMetrics.verticalGap
        panelWindow?.setFrame(
            NSRect(x: x, y: y, width: PanelMetrics.width, height: PanelMetrics.height(for: quotaStore.snapshot)),
            display: true
        )
    }

    private func startOutsideClickMonitor() {
        stopOutsideClickMonitor()
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                self?.closePanel()
            }
        }
    }

    private func stopOutsideClickMonitor() {
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
    }

    @objc private func refreshAfterSleepOrUnlock(_ notification: Notification) {
        quotaStore.refresh(trigger: .wake)
    }
}

struct StatusPanelView: View {
    @ObservedObject var store: QuotaStore

    var body: some View {
        ZStack {
            ZStack {
                PanelGlassBackground()

                VStack(alignment: .leading, spacing: 12) {
                    header
                    quotaOverview
                }
                .padding(18)
            }
            .frame(width: PanelMetrics.cardWidth, height: PanelMetrics.cardHeight(for: store.snapshot))
            .padding(PanelMetrics.windowPadding)
        }
        .frame(width: PanelMetrics.width, height: PanelMetrics.height(for: store.snapshot))
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(store.isRefreshing ? "正在刷新额度…" : store.refreshError.map { "实时查询失败 · \($0)" }
                 ?? "\(store.snapshot.sourceName) · \(store.snapshot.statusText(referenceDate: store.referenceDate, formatter: AppRuntime.timeFormatter))")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(store.snapshot.statusColor)
                .lineLimit(1)
                .help(store.refreshError ?? "点击刷新可查询当前额度")

            Spacer()

            RefreshIconButton(isRefreshing: store.isRefreshing) {
                store.refresh(trigger: .manual)
            }

            MoreActionsMenu(store: store)
        }
    }

    private var quotaOverview: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.snapshot.percentText)
                        .font(.system(size: 42, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    HStack(spacing: 6) {
                        Text(store.snapshot.primaryQuotaLabel)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                        if let plan = store.snapshot.planDisplayName {
                            Text(plan)
                                .font(.system(size: 10, weight: .semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.primary.opacity(0.07), in: Capsule())
                                .help("日志套餐：\(store.snapshot.planType ?? plan)")
                        }
                    }
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 3) {
                    Text(store.snapshot.shortResetText(referenceDate: store.referenceDate, formatter: AppRuntime.timeFormatter))
                        .font(.system(size: 23, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text(store.snapshot.resetClockText(referenceDate: store.referenceDate, formatter: AppRuntime.timeFormatter))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }

            QuotaProgressBar(percent: store.snapshot.displayRemainingPercent, tint: store.snapshot.tint)

            if store.snapshot.showsSecondaryQuota {
                Divider()
                    .padding(.vertical, 1)

                SecondaryQuotaRow(
                    title: "周额度",
                    percentText: store.snapshot.weeklyPercentText,
                    trailing: store.snapshot.weeklyResetDateText(referenceDate: store.referenceDate, formatter: AppRuntime.timeFormatter),
                    percent: store.snapshot.weeklyDisplayRemainingPercent,
                    tint: store.snapshot.weeklyTint
                )
            }
        }
        .padding(14)
        .notificationInsetSurface(cornerRadius: 12)
    }

}

struct PanelGlassBackground: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)

        ZStack {
            shape
                .fill(.ultraThinMaterial)

            shape
                .fill(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.64),
                            Color(red: 0.82, green: 0.94, blue: 1.0).opacity(0.48),
                            Color.white.opacity(0.30)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            Ellipse()
                .fill(
                    RadialGradient(
                        colors: [
                            Color.white.opacity(0.84),
                            Color(red: 0.90, green: 0.98, blue: 1.0).opacity(0.32),
                            Color.clear
                        ],
                        center: .center,
                        startRadius: 4,
                        endRadius: 82
                    )
                )
                .frame(width: 130, height: 150)
                .offset(x: 130, y: -56)
                .blur(radius: 4)

            shape
                .stroke(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.68),
                            Color.white.opacity(0.38),
                            Color(red: 0.42, green: 0.70, blue: 0.88).opacity(0.20)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )

            shape
                .stroke(Color.white.opacity(0.22), lineWidth: 0.7)
                .padding(1.2)
        }
        .clipShape(shape)
        .shadow(color: Color.black.opacity(0.12), radius: 18, x: 0, y: 10)
    }
}

private extension View {
    func notificationInsetSurface(cornerRadius: CGFloat) -> some View {
        background {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.white.opacity(0.28))
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(Color.white.opacity(0.28), lineWidth: 0.8)
        )
    }

    func glassSurface(cornerRadius: CGFloat) -> some View {
        background {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.12),
                            Color.white.opacity(0.028),
                            Color.white.opacity(0.006)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.20),
                            Color.white.opacity(0.05),
                            Color.white.opacity(0.012)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        )
    }

    func glassIconSurface(cornerRadius: CGFloat = 4, isPressed: Bool = false, isHovered: Bool = false) -> some View {
        background {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(isPressed ? 0.12 : (isHovered ? 0.54 : 0.40)),
                            Color.white.opacity(isPressed ? 0.04 : (isHovered ? 0.24 : 0.15)),
                            Color.black.opacity(isPressed ? 0.14 : 0.05)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(isPressed ? 0.22 : (isHovered ? 0.68 : 0.52)),
                            Color.white.opacity(isPressed ? 0.10 : (isHovered ? 0.42 : 0.30)),
                            Color.black.opacity(isPressed ? 0.20 : 0.08)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius - 1, style: .continuous)
                .stroke(Color.white.opacity(isPressed ? 0.04 : 0.10), lineWidth: 0.6)
                .padding(1.25)
        )
        .shadow(color: Color.white.opacity(isPressed ? 0.04 : (isHovered ? 0.16 : 0.08)), radius: 0, x: 0, y: -0.6)
        .shadow(color: Color.black.opacity(isPressed ? 0.06 : (isHovered ? 0.13 : 0.10)), radius: isPressed ? 1 : (isHovered ? 3 : 2), x: 0, y: isPressed ? 0.4 : (isHovered ? 1.6 : 1.2))
        .shadow(color: Color.black.opacity(isPressed ? 0.03 : (isHovered ? 0.07 : 0.05)), radius: isPressed ? 1 : (isHovered ? 5 : 3), x: 0, y: isPressed ? 0.8 : (isHovered ? 3 : 2))
        .offset(y: isPressed ? 0.75 : (isHovered ? -0.6 : 0))
        .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

}

struct RefreshIconButton: View {
    var isRefreshing = false
    let action: () -> Void
    @State private var isPressed = false
    @State private var isHovered = false

    var body: some View {
        Button {
            action()
        } label: {
            if isRefreshing {
                ProgressView().controlSize(.small).frame(width: 24, height: 24)
            } else {
                PanelIconFrame(systemImage: "arrow.clockwise", isPressed: isPressed, isHovered: isHovered)
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.08)) {
                isHovered = hovering
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    if isPressed == false {
                        withAnimation(.easeOut(duration: 0.035)) {
                            isPressed = true
                        }
                    }
                }
                .onEnded { _ in
                    withAnimation(.spring(response: 0.12, dampingFraction: 0.72)) {
                        isPressed = false
                    }
                }
        )
        .help(isRefreshing ? "正在查询，再次点击将补刷一次" : "联网查询当前额度")
        .accessibilityLabel(isRefreshing ? "额度刷新中，再次点击将补刷一次" : "刷新额度")
        .accessibilityIdentifier(CodexMeterAccessibilityID.refreshButton)
    }
}

struct PanelIconFrame: View {
    let systemImage: String
    var isPressed = false
    var isHovered = false

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 12, weight: .semibold))
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
            .foregroundStyle(.secondary)
            .glassIconSurface(isPressed: isPressed, isHovered: isHovered)
    }
}

struct MoreActionsMenu: View {
    @ObservedObject var store: QuotaStore
    @State private var isShowingActions = false
    @State private var isPressed = false
    @State private var isHovered = false
    
    var body: some View {
        Button {
            isShowingActions.toggle()
        } label: {
            PanelIconFrame(systemImage: "ellipsis", isPressed: isPressed || isShowingActions, isHovered: isHovered || isShowingActions)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.08)) {
                isHovered = hovering
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    if isPressed == false {
                        withAnimation(.easeOut(duration: 0.035)) {
                            isPressed = true
                        }
                    }
                }
                .onEnded { _ in
                    withAnimation(.spring(response: 0.12, dampingFraction: 0.72)) {
                        isPressed = false
                    }
                }
        )
        .popover(isPresented: $isShowingActions, arrowEdge: .top) {
            ActionsPopover(store: store)
                .frame(width: 224)
        }
        .help("更多")
        .accessibilityLabel("更多操作")
        .accessibilityIdentifier(CodexMeterAccessibilityID.moreButton)
    }
}

struct ActionsPopover: View {
    @ObservedObject var store: QuotaStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text("菜单栏显示")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)

                StatusItemDisplayModeButton(mode: .percentOnly, store: store)
                StatusItemDisplayModeButton(mode: .percentAndReset, store: store)
            }

            Divider()

            Button {
                store.toggleVoiceBroadcast()
            } label: {
                ActionMenuRow(
                    systemImage: store.voiceBroadcastEnabled ? "speaker.slash.fill" : "speaker.wave.2.fill",
                    title: store.voiceBroadcastEnabled ? "关闭播报" : "开启播报",
                    trailing: store.voiceBroadcastEnabled ? nil : "\(store.voiceBroadcastIntervalMinutes) 分钟"
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(store.voiceBroadcastEnabled ? "关闭语音播报" : "开启语音播报")
            .accessibilityIdentifier(CodexMeterAccessibilityID.voiceToggle)

            if store.voiceBroadcastEnabled {
                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    Text("播报间隔")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)

                    BroadcastIntervalButton(minutes: 1, store: store)
                    BroadcastIntervalButton(minutes: 5, store: store)
                    BroadcastIntervalButton(minutes: 10, store: store)
                }
            }

            Divider()

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                ActionMenuRow(systemImage: "power", title: "退出应用", trailing: nil)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("退出 Codex Meter")
            .accessibilityIdentifier(CodexMeterAccessibilityID.quitButton)
        }
        .padding(10)
        .background(PanelGlassBackground())
    }
}

struct StatusItemDisplayModeButton: View {
    let mode: StatusItemDisplayMode
    @ObservedObject var store: QuotaStore

    var body: some View {
        Button {
            store.setStatusItemDisplayMode(mode)
        } label: {
            ActionMenuRow(
                systemImage: store.statusItemDisplayMode == mode ? "checkmark.circle.fill" : "circle",
                title: mode == .percentOnly ? "仅显示额度" : "额度与恢复时间",
                trailing: nil
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mode == .percentOnly ? "菜单栏仅显示额度" : "菜单栏显示额度与恢复时间")
        .accessibilityIdentifier(
            mode == .percentOnly
                ? CodexMeterAccessibilityID.displayPercentOnly
                : CodexMeterAccessibilityID.displayPercentAndReset
        )
    }
}

struct BroadcastIntervalButton: View {
    let minutes: Int
    @ObservedObject var store: QuotaStore

    var body: some View {
        Button {
            store.setVoiceBroadcastInterval(minutes: minutes)
        } label: {
            ActionMenuRow(
                systemImage: store.voiceBroadcastIntervalMinutes == minutes ? "checkmark.circle.fill" : "circle",
                title: "\(minutes) 分钟",
                trailing: nil
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("播报间隔 \(minutes) 分钟")
        .accessibilityIdentifier(CodexMeterAccessibilityID.voiceInterval(minutes))
    }
}

struct ActionMenuRow: View {
    let systemImage: String
    let title: String
    let trailing: String?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 18)
            Text(title)
                .font(.system(size: 13, weight: .semibold))
            Spacer()
            if let trailing {
                Text(trailing)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .glassSurface(cornerRadius: 6)
    }
}

struct QuotaProgressBar: View {
    let percent: Int
    let tint: Color
    var height: CGFloat = 8

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: height / 2, style: .continuous)
                    .fill(.thinMaterial)
                    .overlay(Color(nsColor: .separatorColor).opacity(0.16))
                RoundedRectangle(cornerRadius: height / 2, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                tint.opacity(0.78),
                                tint
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: fillWidth(availableWidth: proxy.size.width))
                    .overlay(
                        RoundedRectangle(cornerRadius: height / 2, style: .continuous)
                            .stroke(Color.white.opacity(0.24), lineWidth: 0.6)
                    )
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }

    private func fillWidth(availableWidth: CGFloat) -> CGFloat {
        let normalized = min(max(Double(percent) / 100, 0), 1)
        guard normalized > 0 else { return 0 }
        return max(height, availableWidth * normalized)
    }
}

struct SecondaryQuotaRow: View {
    let title: String
    let percentText: String
    let trailing: String
    let percent: Int
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(percentText)
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text(trailing)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 86, alignment: .trailing)
            }

            QuotaProgressBar(percent: percent, tint: tint, height: 6)
        }
    }
}

@MainActor
private final class RuntimeDiagnostics: RefreshDiagnostics {
    private struct Snapshot: Codable, Sendable {
        var startedAt = Date()
        var updatedAt = Date()
        var refreshRequestCount = 0
        var refreshStartCount = 0
        var coalescedRequestCount = 0
        var scheduledCheckCount = 0
        var quotaChangedCount = 0
        var cacheHitCount = 0
        var cacheMissCount = 0
        var jsonlEnumeratedFileCount = 0
        var jsonlReadCount = 0
        var jsonlReadByteCount = 0
        var sqliteQueryCount = 0
        var freshCount = 0
        var staleCount = 0
        var expiredCount = 0
        var unavailableCount = 0
        var lastScheduledIntervalSeconds: Double?
    }

    private let outputURL: URL
    private let writerQueue = DispatchQueue(label: "com.codexmeter.diagnostics", qos: .utility)
    private var snapshot = Snapshot()

    init?(environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard let path = environment["CODEX_METER_DIAGNOSTICS_FILE"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let resolvedPath = url.resolvingSymlinksInPath().path
        guard resolvedPath.hasPrefix("/private/tmp/") || resolvedPath.hasPrefix("/tmp/") else {
            return nil
        }
        outputURL = url
    }

    func recordRequest(_ trigger: RefreshTrigger) {
        snapshot.refreshRequestCount += 1
        if trigger == .scheduled {
            snapshot.scheduledCheckCount += 1
        }
    }

    func recordStart() {
        snapshot.refreshStartCount += 1
    }

    func recordCoalescedRequest() {
        snapshot.coalescedRequestCount += 1
    }

    func recordCompletion(
        freshness: SnapshotFreshness,
        quotaChanged: Bool,
        accessMetrics: SourceAccessMetrics,
        scheduledInterval: TimeInterval
    ) {
        if quotaChanged {
            snapshot.quotaChangedCount += 1
        }
        snapshot.cacheHitCount += accessMetrics.cacheHitCount
        snapshot.cacheMissCount += accessMetrics.cacheMissCount
        snapshot.jsonlEnumeratedFileCount += accessMetrics.jsonlEnumeratedFileCount
        snapshot.jsonlReadCount += accessMetrics.jsonlReadCount
        snapshot.jsonlReadByteCount += accessMetrics.jsonlReadByteCount
        snapshot.sqliteQueryCount += accessMetrics.sqliteQueryCount
        switch freshness {
        case .fresh: snapshot.freshCount += 1
        case .stale: snapshot.staleCount += 1
        case .expired: snapshot.expiredCount += 1
        case .unavailable: snapshot.unavailableCount += 1
        }
        snapshot.lastScheduledIntervalSeconds = scheduledInterval
        snapshot.updatedAt = Date()
        let completedSnapshot = snapshot
        let outputURL = outputURL
        writerQueue.async {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            guard let data = try? encoder.encode(completedSnapshot) else { return }
            try? data.write(to: outputURL, options: .atomic)
        }
    }
}

@MainActor
private final class NoopRefreshDiagnostics: RefreshDiagnostics {
    func recordRequest(_ trigger: RefreshTrigger) {}
    func recordStart() {}
    func recordCoalescedRequest() {}
    func recordCompletion(
        freshness: SnapshotFreshness,
        quotaChanged: Bool,
        accessMetrics: SourceAccessMetrics,
        scheduledInterval: TimeInterval
    ) {}
}

@MainActor
private final class RunLoopOneShotScheduler: OneShotScheduling {
    private var timer: Timer?

    func schedule(
        after interval: TimeInterval,
        tolerance: TimeInterval,
        action: @escaping @MainActor () -> Void
    ) {
        cancel()
        let timer = Timer(timeInterval: interval, repeats: false) { _ in
            Task { @MainActor in action() }
        }
        timer.tolerance = tolerance
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
    }
}

@MainActor
private final class DispatchRefreshExecutor: RefreshExecuting {
    private let queue = DispatchQueue(label: "com.codexmeter.refresh", qos: .utility)

    func execute(
        provider: any QuotaProviding,
        at date: Date,
        completion: @escaping @MainActor @Sendable (QuotaRefreshResult) -> Void
    ) {
        queue.async {
            let result = provider.refresh(at: date)
            Task { @MainActor in completion(result) }
        }
    }
}

@MainActor
private final class AppRefreshSideEffects: RefreshSideEffecting {
    private let allowsUserSideEffects: Bool
    private let formatter: QuotaTimeFormatter
    private let speechSynthesizer = AVSpeechSynthesizer()
    private var notificationGate = QuotaNotificationGate()

    init(allowsUserSideEffects: Bool, formatter: QuotaTimeFormatter) {
        self.allowsUserSideEffects = allowsUserSideEffects
        self.formatter = formatter
    }

    func requestNotificationPermission() {
        guard allowsUserSideEffects else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func evaluateNotifications(for snapshot: QuotaSnapshot, referenceDate: Date) {
        guard allowsUserSideEffects,
              let announcement = notificationGate.announcement(for: snapshot, referenceDate: referenceDate, formatter: formatter) else { return }
        notify(level: announcement.level, title: announcement.title, body: announcement.body,
               referenceDate: referenceDate)
    }

    func speak(_ snapshot: QuotaSnapshot, referenceDate: Date) {
        guard allowsUserSideEffects, snapshot.freshness == .fresh else { return }
        let text = snapshot.speechText(referenceDate: referenceDate, formatter: formatter)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        utterance.rate = 0.48
        speechSynthesizer.stopSpeaking(at: .immediate)
        speechSynthesizer.speak(utterance)
    }

    func stopSpeaking() {
        speechSynthesizer.stopSpeaking(at: .immediate)
    }

    private func notify(level: Int, title: String, body: String, referenceDate: Date) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "codex-meter-\(level)-\(referenceDate.timeIntervalSince1970)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }
}

@MainActor
final class QuotaStore: ObservableObject {
    @Published var snapshot: QuotaSnapshot
    @Published var isRefreshing = false
    @Published var refreshError: String?
    @Published var referenceDate: Date
    @Published var voiceBroadcastEnabled = false
    @Published var voiceBroadcastIntervalMinutes: Int
    @Published var statusItemDisplayMode: StatusItemDisplayMode

    private var voiceTimer: Timer?
    private let preferences: UserDefaults
    private let coordinator: RefreshCoordinator
    private let displayClock: DisplayClock
    private let sideEffects: AppRefreshSideEffects
    private let displayModePreference: StatusItemDisplayModePreference

    init(
        runtimeMode: RuntimeMode,
        provider: any QuotaProviding,
        clock: any DateProviding = SystemDateProvider()
    ) {
        let preferences = runtimeMode.makeUserDefaults()
        let displayModePreference = StatusItemDisplayModePreference(defaults: preferences)
        let diagnostics: any RefreshDiagnostics = RuntimeDiagnostics() ?? NoopRefreshDiagnostics()
        let sideEffects = AppRefreshSideEffects(
            allowsUserSideEffects: runtimeMode.allowsUserSideEffects,
            formatter: AppRuntime.timeFormatter
        )
        let coordinator = RefreshCoordinator(
            provider: provider,
            clock: clock,
            cache: QuotaSnapshotCache(defaults: preferences),
            scheduler: RunLoopOneShotScheduler(),
            diagnostics: diagnostics,
            sideEffects: sideEffects,
            executor: DispatchRefreshExecutor()
        )
        let displayClock = DisplayClock(
            clock: clock,
            scheduler: RunLoopOneShotScheduler()
        )
        self.preferences = preferences
        self.coordinator = coordinator
        self.displayClock = displayClock
        self.sideEffects = sideEffects
        self.displayModePreference = displayModePreference
        self.snapshot = coordinator.snapshot
        self.referenceDate = displayClock.referenceDate
        self.statusItemDisplayMode = displayModePreference.load()
        let savedInterval = preferences.integer(forKey: CacheKey.voiceBroadcastIntervalMinutes)
        self.voiceBroadcastIntervalMinutes = Self.allowedVoiceBroadcastIntervals.contains(savedInterval) ? savedInterval : 1
        coordinator.onRefreshStateChange = { [weak self] isRefreshing, error in
            self?.isRefreshing = isRefreshing
            self?.refreshError = error
        }
        coordinator.onSnapshotChange = { [weak self] snapshot in
            self?.snapshot = snapshot
        }
        displayClock.onChange = { [weak self] date in
            self?.coordinator.refreshFreshness()
            self?.referenceDate = date
        }
    }

    func start() {
        sideEffects.requestNotificationPermission()
        displayClock.start()
        coordinator.start()
    }

    func refresh(trigger: RefreshTrigger) {
        coordinator.request(trigger)
    }

    func refreshDisplayDate() {
        displayClock.refreshNow()
    }

    func stop() {
        voiceTimer?.invalidate()
        voiceTimer = nil
        voiceBroadcastEnabled = false
        coordinator.stop()
        displayClock.stop()
        sideEffects.stopSpeaking()
    }

    func toggleVoiceBroadcast() {
        if voiceBroadcastEnabled {
            stopVoiceBroadcast()
        } else {
            startVoiceBroadcast()
        }
    }

    private func startVoiceBroadcast() {
        voiceBroadcastEnabled = true
        coordinator.requestVoiceBroadcast()
        scheduleVoiceTimer()
    }

    private func scheduleVoiceTimer() {
        voiceTimer?.invalidate()
        let interval = TimeInterval(voiceBroadcastIntervalMinutes * 60)
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.coordinator.requestVoiceBroadcast()
            }
        }
        timer.tolerance = min(interval * 0.1, 30)
        RunLoop.main.add(timer, forMode: .common)
        voiceTimer = timer
    }

    private func stopVoiceBroadcast() {
        voiceBroadcastEnabled = false
        voiceTimer?.invalidate()
        voiceTimer = nil
        sideEffects.stopSpeaking()
    }

    func setVoiceBroadcastInterval(minutes: Int) {
        guard Self.allowedVoiceBroadcastIntervals.contains(minutes) else { return }
        voiceBroadcastIntervalMinutes = minutes
        preferences.set(minutes, forKey: CacheKey.voiceBroadcastIntervalMinutes)
        if voiceBroadcastEnabled {
            scheduleVoiceTimer()
        }
    }

    func setStatusItemDisplayMode(_ mode: StatusItemDisplayMode) {
        guard statusItemDisplayMode != mode else { return }
        statusItemDisplayMode = mode
        displayModePreference.save(mode)
    }

    private static let allowedVoiceBroadcastIntervals = [1, 5, 10]
}

struct CompositeQuotaProvider: QuotaProviding {
    private let logProvider: CodexLogQuotaProvider
    private let realProvider: CodexSessionQuotaProvider

    init(homeDirectory: URL) {
        logProvider = CodexLogQuotaProvider(homeDirectory: homeDirectory)
        realProvider = CodexSessionQuotaProvider(homeDirectory: homeDirectory)
    }

    func refresh(at refreshAttemptAt: Date) -> QuotaRefreshResult {
        QuotaSourceBatch.resolve([
            logProvider.read(at: refreshAttemptAt),
            realProvider.read(at: refreshAttemptAt)
        ], at: refreshAttemptAt)
    }
}

struct CodexLogQuotaProvider {
    private let homeDirectory: URL
    private let reader = SQLiteQuotaReader()

    init(homeDirectory: URL) {
        self.homeDirectory = homeDirectory
    }

    func read(at refreshAttemptAt: Date) -> QuotaSourceBatch {
        let metricsBefore = reader.metrics
        let records = headerRateLimitRecords()
        return QuotaSourceBatch(records: records, source: .sqlite, sourceName: "Codex 日志",
                                accessMetrics: reader.metrics.delta(since: metricsBefore))
    }

    private func headerRateLimitRecords() -> [RateLimitRecord] {
        let databaseURL = homeDirectory
            .appendingPathComponent(".codex/logs_2.sqlite")

        let records = reader.records(
            databaseURL: databaseURL,
            sql: SQLiteQuotaQuery.recentAggregateHeaders
        )
        return records
    }

}

struct CodexSessionQuotaProvider {
    private let homeDirectory: URL
    private let metadata = FileSystemMetadataProvider()
    private let reader = SessionLogRecordReader()

    init(homeDirectory: URL) {
        self.homeDirectory = homeDirectory
    }

    func read(at refreshAttemptAt: Date) -> QuotaSourceBatch {
        let metricsBefore = reader.metrics
        let records = rateLimitRecords(now: refreshAttemptAt)
        return QuotaSourceBatch(records: records, source: .jsonl, sourceName: "Codex 会话",
                                accessMetrics: reader.metrics.delta(since: metricsBefore))
    }

    private func rateLimitRecords(now: Date) -> [RateLimitRecord] {
        let roots = [
            homeDirectory.appendingPathComponent(".codex/sessions"),
            homeDirectory.appendingPathComponent(".codex/archived_sessions")
        ]

        let scanResult = scanRecentJSONLFiles(under: roots)
        reader.recordEnumeration(fileCount: scanResult.files.count)
        reader.prune(
            keeping: scanResult.files.map(\.url),
            scanCompleted: scanResult.didComplete
        )

        let files = scanResult.files
            .sorted { $0.modifiedAt > $1.modifiedAt }
            .prefix(80)

        var records: [RateLimitRecord] = []
        for file in files {
            records.append(contentsOf: rateLimitRecords(in: file))
            if let newestRecord = records.map(\.dataUpdatedAt).max(),
               now.timeIntervalSince(newestRecord) < 15 * 60,
               file.modifiedAt < newestRecord.addingTimeInterval(-15 * 60) {
                break
            }
        }

        return records
    }

    private func scanRecentJSONLFiles(under roots: [URL]) -> SessionScanResult {
        var files: [SessionFile] = []
        var didComplete = true

        for root in roots {
            guard metadata.fileExists(at: root) else { continue }
            var encounteredError = false
            guard let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles],
                errorHandler: { _, _ in
                    encounteredError = true
                    return true
                }
            ) else {
                didComplete = false
                continue
            }

            for case let url as URL in enumerator {
                guard url.pathExtension == "jsonl",
                      let values = try? url.resourceValues(forKeys: [.isRegularFileKey]),
                      values.isRegularFile == true,
                      let signature = metadata.signature(for: url) else {
                    continue
                }
                files.append(SessionFile(url: url, signature: signature))
            }
            if encounteredError {
                didComplete = false
            }
        }

        return SessionScanResult(files: files, didComplete: didComplete)
    }

    private func rateLimitRecords(in file: SessionFile) -> [RateLimitRecord] {
        reader.records(for: SessionLogSource(url: file.url, signature: file.signature))
    }
}

private struct SessionFile {
    let url: URL
    let signature: FileSignature

    var modifiedAt: Date {
        signature.modifiedAt
    }
}

private struct SessionScanResult {
    let files: [SessionFile]
    let didComplete: Bool
}

extension QuotaSnapshot {
    var percentText: String {
        freshness == .unavailable ? "—" : "\(remainingPercent)%"
    }

    var weeklyPercentText: String {
        freshness == .unavailable ? "—" : "\(weeklyRemainingPercent)%"
    }

    var displayRemainingPercent: Int {
        freshness == .unavailable ? 0 : remainingPercent
    }

    var weeklyDisplayRemainingPercent: Int {
        freshness == .unavailable ? 0 : weeklyRemainingPercent
    }

    var usedPercent: Int {
        100 - remainingPercent
    }

    var weeklyUsedPercent: Int {
        100 - weeklyRemainingPercent
    }

    var tint: Color {
        switch freshness {
        case .fresh:
            return Self.tint(for: remainingPercent)
        case .stale:
            return .orange
        case .expired, .unavailable:
            return .secondary
        }
    }

    var tagBackgroundColor: NSColor {
        switch freshness {
        case .fresh:
            return Self.tagBackgroundColor(for: remainingPercent)
        case .stale:
            return NSColor(calibratedRed: 0.973, green: 0.820, blue: 0.520, alpha: 0.92)
        case .expired, .unavailable:
            return NSColor(calibratedWhite: 1, alpha: 0.36)
        }
    }

    var tagTextColor: NSColor {
        switch freshness {
        case .fresh:
            return Self.tagTextColor(for: remainingPercent)
        case .stale:
            return NSColor(calibratedRed: 0.290, green: 0.165, blue: 0.030, alpha: 1)
        case .expired, .unavailable:
            return .labelColor
        }
    }

    var weeklyTint: Color {
        switch freshness {
        case .fresh:
            return Self.tint(for: weeklyRemainingPercent)
        case .stale:
            return .orange
        case .expired, .unavailable:
            return .secondary
        }
    }

    private static func tint(for percent: Int) -> Color {
        switch QuotaVisualLevel(remainingPercent: percent) {
        case .low:
            return .red
        case .medium:
            return .yellow
        case .high:
            return .green
        }
    }

    private static func tagBackgroundColor(for percent: Int) -> NSColor {
        switch percent {
        case 0...20:
            return NSColor(calibratedRed: 1.0, green: 0.784, blue: 0.780, alpha: 0.92)
        case 21...45:
            return NSColor(calibratedRed: 0.973, green: 0.910, blue: 0.714, alpha: 0.92)
        default:
            return NSColor(calibratedRed: 0.722, green: 0.953, blue: 0.820, alpha: 0.92)
        }
    }

    private static func tagTextColor(for percent: Int) -> NSColor {
        switch percent {
        case 0...20:
            return NSColor(calibratedRed: 0.290, green: 0.071, blue: 0.075, alpha: 1)
        case 21...45:
            return NSColor(calibratedRed: 0.227, green: 0.176, blue: 0.043, alpha: 1)
        default:
            return NSColor(calibratedRed: 0.063, green: 0.247, blue: 0.157, alpha: 1)
        }
    }

    func resetText(referenceDate: Date, formatter: QuotaTimeFormatter) -> String {
        guard freshness != .unavailable else { return "暂无重置信息" }
        guard freshness != .expired else { return "已过期" }
        return formatter.relativeResetText(resetDate: resetDate, referenceDate: referenceDate)
    }

    func shortResetText(referenceDate: Date, formatter: QuotaTimeFormatter) -> String {
        guard freshness != .unavailable else { return "—" }
        guard freshness != .expired else { return "已过期" }
        return formatter.compactResetText(resetDate: resetDate, referenceDate: referenceDate)
    }

    func resetClockText(referenceDate: Date, formatter: QuotaTimeFormatter) -> String {
        guard freshness != .unavailable else { return "未同步" }
        guard freshness != .expired else { return "已过期" }
        return formatter.primaryAbsoluteText(resetDate: resetDate, referenceDate: referenceDate)
    }

    func statusText(referenceDate: Date, formatter: QuotaTimeFormatter) -> String {
        guard freshness != .unavailable, let dataUpdatedAt else { return "未同步" }
        let dataText = "数据于 \(formatter.dataTimestampText(dataDate: dataUpdatedAt, referenceDate: referenceDate))"
        switch freshness {
        case .fresh:
            return dataText
        case .stale:
            return "\(dataText) · 记录较旧"
        case .expired:
            return "\(dataText) · 已过期"
        case .unavailable:
            return "未同步"
        }
    }

    func weeklyResetDateText(referenceDate: Date, formatter: QuotaTimeFormatter) -> String {
        guard freshness != .unavailable else { return "—" }
        guard freshness != .expired else { return "已过期" }
        return formatter.weeklyAbsoluteText(resetDate: weeklyResetDate, referenceDate: referenceDate)
    }

    var primaryQuotaLabel: String {
        guard mainQuota != nil else { return "额度未同步" }
        let name = fiveHour != nil ? "5 小时" : "周额度"
        return freshness == .expired ? "\(name)上次记录" : "\(name)剩余"
    }

    var statusColor: Color {
        switch freshness {
        case .fresh:
            return .secondary
        case .stale:
            return .orange
        case .expired, .unavailable:
            return .red
        }
    }

}

private enum CacheKey {
    static let voiceBroadcastIntervalMinutes = "voiceBroadcast.intervalMinutes"
}
