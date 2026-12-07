// AI Usage (Claude / Codex / Gemini) — Native macOS Menu Bar App
//
// Menu bar shows each service's most urgent remaining quota
// (5-hour window if available, otherwise weekly) with per-provider colors:
//     C 98% · X 92% · G 52%
// Clicking opens a popover with card-style progress gauges per service,
// reset countdowns, remaining reset credits (Codex), Antigravity extra groups,
// and a manual refresh button.
//
// Build (requires Xcode Command Line Tools):
//   swiftc -O -parse-as-library -framework AppKit -framework SwiftUI \
//       AIUsageApp.swift -o AIUsage

import AppKit
import Foundation
import SwiftUI

// MARK: - Constants

private let kCollectIntervalSeconds: TimeInterval = 300
private let kCollectTimeoutSeconds: TimeInterval = 180
private let kReadIntervalSeconds: TimeInterval = 30
private let kWakeRefreshDelaySeconds: TimeInterval = 5
private let kPopoverWidth: CGFloat = 332
private let kPopoverMaxHeight: CGFloat = 640
private let kBarWidth: CGFloat = 282

// MARK: - Data Models (matches ai_usage.py JSON)

struct UsageDocument: Codable {
    let updatedAt: String?
    let providers: [ProviderUsage]

    enum CodingKeys: String, CodingKey {
        case updatedAt = "updated_at"
        case providers
    }
}

struct ProviderUsage: Codable, Identifiable {
    let id: String
    let label: String
    let short: String
    let windows: [WindowUsage]
    let source: String?
    let error: String?
    let stale: Bool?
    let extraGroups: [ExtraGroup]?
    let resetCredits: ResetCredits?

    enum CodingKeys: String, CodingKey {
        case id, label, short, windows, source, error, stale
        case extraGroups = "extra_groups"
        case resetCredits = "reset_credits"
    }
}

struct WindowUsage: Codable, Identifiable {
    let kind: String
    let label: String
    let remainingPct: Double?
    let resetsAt: String?
    let resetText: String?
    let extraLabel: String?

    var id: String {
        "\(kind)-\(label)-\(extraLabel ?? "")"
    }

    enum CodingKeys: String, CodingKey {
        case kind, label
        case remainingPct = "remaining_pct"
        case resetsAt = "resets_at"
        case resetText = "reset_text"
        case extraLabel = "extra_label"
    }
}

struct ExtraGroup: Codable, Identifiable {
    let label: String
    let windows: [WindowUsage]

    var id: String { label }
}

struct ResetCredits: Codable {
    let available: Int?
    let applicable: Int?
    let stale: Bool?
}

// MARK: - Formatting & Level Helpers

enum QuotaLevel {
    case ok
    case warn
    case low
    case unknown

    static func from(pct: Double?) -> QuotaLevel {
        guard let pct = pct, !pct.isNaN else { return .unknown }
        if pct <= 20 { return .low }
        if pct <= 50 { return .warn }
        return .ok
    }

    /// Color for menu bar text (adapts to dark vs. light menu bar appearance).
    func menuBarNSColor(isDark: Bool) -> NSColor {
        if isDark {
            switch self {
            case .ok:      return NSColor(srgbRed: 0.431, green: 0.906, blue: 0.612, alpha: 1.0) // #6ee79c
            case .warn:    return NSColor(srgbRed: 1.000, green: 0.847, blue: 0.302, alpha: 1.0) // #ffd84d
            case .low:     return NSColor(srgbRed: 1.000, green: 0.482, blue: 0.447, alpha: 1.0) // #ff7b72
            case .unknown: return NSColor(srgbRed: 0.820, green: 0.835, blue: 0.859, alpha: 1.0) // #d1d5db
            }
        } else {
            switch self {
            case .ok:      return NSColor(srgbRed: 0.078, green: 0.424, blue: 0.263, alpha: 1.0) // #146c43
            case .warn:    return NSColor(srgbRed: 0.671, green: 0.314, blue: 0.000, alpha: 1.0) // #ab5000
            case .low:     return NSColor(srgbRed: 0.784, green: 0.118, blue: 0.118, alpha: 1.0) // #c81e1e
            case .unknown: return NSColor(srgbRed: 0.350, green: 0.380, blue: 0.430, alpha: 1.0)
            }
        }
    }

    /// Text color inside popup cards.
    func textColor(isDark: Bool) -> Color {
        if isDark {
            switch self {
            case .ok:      return Color(red: 0.431, green: 0.906, blue: 0.612) // #6ee79c
            case .warn:    return Color(red: 1.000, green: 0.847, blue: 0.302) // #ffd84d
            case .low:     return Color(red: 1.000, green: 0.482, blue: 0.447) // #ff7b72
            case .unknown: return Color(red: 0.780, green: 0.780, blue: 0.800) // #c7c7cc
            }
        } else {
            switch self {
            case .ok:      return Color(red: 0.078, green: 0.424, blue: 0.263) // #146c43
            case .warn:    return Color(red: 0.604, green: 0.306, blue: 0.000) // #9a4e00
            case .low:     return Color(red: 0.725, green: 0.110, blue: 0.110) // #b91c1c
            case .unknown: return Color(red: 0.294, green: 0.333, blue: 0.388) // #4b5563
            }
        }
    }

    /// Fill color for progress bars.
    func barFillColor(isDark: Bool) -> Color {
        if isDark {
            switch self {
            case .ok:      return Color(red: 0.290, green: 0.871, blue: 0.502) // #4ade80
            case .warn:    return Color(red: 0.980, green: 0.800, blue: 0.082) // #facc15
            case .low:     return Color(red: 0.973, green: 0.443, blue: 0.443) // #f87171
            case .unknown: return Color(red: 0.612, green: 0.639, blue: 0.686) // #9ca3af
            }
        } else {
            switch self {
            case .ok:      return Color(red: 0.086, green: 0.639, blue: 0.290) // #16a34a
            case .warn:    return Color(red: 0.851, green: 0.467, blue: 0.024) // #d97706
            case .low:     return Color(red: 0.863, green: 0.149, blue: 0.149) // #dc2626
            case .unknown: return Color(red: 0.420, green: 0.447, blue: 0.502) // #6b7280
            }
        }
    }

    /// Badge background color.
    func badgeBackground(isDark: Bool) -> Color {
        if isDark {
            return barFillColor(isDark: true)
        } else {
            switch self {
            case .ok:      return Color(red: 0.078, green: 0.424, blue: 0.263) // #146c43
            case .warn:    return Color(red: 0.706, green: 0.325, blue: 0.035) // #b45309
            case .low:     return Color(red: 0.784, green: 0.118, blue: 0.118) // #c81e1e
            case .unknown: return Color(red: 0.294, green: 0.333, blue: 0.388) // #4b5563
            }
        }
    }
}

private enum DateHelpers {
    private static let isoWithFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoNoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let localUpdatedFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM/dd HH:mm"
        return f
    }()

    static func parseISO(_ raw: String?) -> Date? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if let d = isoWithFrac.date(from: raw) { return d }
        if let d = isoNoFrac.date(from: raw) { return d }
        // Handle microsecond strings whose timezone has colon/no-colon variations
        let cleaned = raw.replacingOccurrences(
            of: #"\.\d+([+-]\d\d:\d\d|Z)$"#,
            with: "$1",
            options: .regularExpression
        )
        return isoNoFrac.date(from: cleaned)
    }

    static func formatUpdatedLocal(_ isoStr: String?) -> String {
        guard let isoStr = isoStr, !isoStr.isEmpty else { return "" }
        if let date = parseISO(isoStr) {
            return localUpdatedFormatter.string(from: date)
        }
        return String(isoStr.replacingOccurrences(of: "T", with: " ").prefix(19))
    }

    static func formatResetCountdown(resetsAt: String?, fallbackText: String?, now: Date) -> String? {
        if let date = parseISO(resetsAt) {
            let secs = Int(date.timeIntervalSince(now))
            if secs <= 0 {
                return "reset済みのはず"
            }
            if secs < 3600 {
                return "あと\(max(1, secs / 60))分でreset"
            }
            if secs < 86400 {
                let hours = secs / 3600
                let mins = (secs % 3600) / 60
                return "あと\(hours)時間\(mins)分でreset"
            }
            let days = secs / 86400
            let hours = (secs % 86400) / 3600
            return "あと\(days)日\(hours)時間でreset"
        }
        if let fb = fallbackText, !fb.isEmpty {
            return fb
        }
        return nil
    }
}

private func mainWindow(of provider: ProviderUsage) -> WindowUsage? {
    provider.windows.first(where: { $0.kind == "5h" })
        ?? provider.windows.first(where: { $0.kind == "weekly" })
}

private func sortWindows(_ wins: [WindowUsage]) -> [WindowUsage] {
    func rank(_ w: WindowUsage) -> Int {
        let scoped = (w.extraLabel?.isEmpty == false)
        if w.kind == "5h" { return scoped ? 1 : 0 }
        if w.kind == "weekly" { return scoped ? 3 : 2 }
        return 4
    }
    return wins.sorted { rank($0) < rank($1) }
}

// MARK: - Store (Collector Runner & Cache Reader)

final class UsageStore: ObservableObject {
    @Published var document: UsageDocument?
    @Published var isCollecting: Bool = false
    @Published var now: Date = Date()
    @Published var lastCollectorError: String?

    var onDocumentChanged: (() -> Void)?

    private var readTimer: Timer?
    private var collectTimer: Timer?
    private var wakeObserver: NSObjectProtocol?

    let cacheURL: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/ai-usage-panel/usage.json")
    }()

    init() {
        refreshFromCache()
        runCollector()
        startTimers()
        observeSystemWake()
    }

    deinit {
        readTimer?.invalidate()
        collectTimer?.invalidate()
        if let obs = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
    }

    private func startTimers() {
        readTimer = Timer.scheduledTimer(withTimeInterval: kReadIntervalSeconds, repeats: true) { [weak self] _ in
            self?.refreshFromCache()
        }
        collectTimer = Timer.scheduledTimer(withTimeInterval: kCollectIntervalSeconds, repeats: true) { [weak self] _ in
            self?.runCollector()
        }
    }

    private func observeSystemWake() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + kWakeRefreshDelaySeconds) {
                self?.runCollector()
            }
        }
    }

    func refreshFromCache() {
        now = Date()
        do {
            let data = try Data(contentsOf: cacheURL)
            let decoded = try JSONDecoder().decode(UsageDocument.self, from: data)
            document = decoded
        } catch {
            // Keep existing document if cache is temporarily unreadable or missing
        }
        onDocumentChanged?()
    }

    private func findCollectorScript() -> String? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let resPath = Bundle.main.resourcePath {
            candidates.append((resPath as NSString).appendingPathComponent("ai_usage.py"))
        }
        let sharePath = fm.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/share/ai-usage-panel/ai_usage.py").path
        candidates.append(sharePath)
        for path in candidates {
            if fm.isReadableFile(atPath: path) {
                return path
            }
        }
        return nil
    }

    private func findPythonExecutable() -> String? {
        let fm = FileManager.default
        let candidates = [
            "/opt/homebrew/bin/python3",
            "/usr/local/bin/python3",
            "/usr/bin/python3",
        ]
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    func runCollector() {
        guard !isCollecting else { return }
        guard let script = findCollectorScript() else {
            lastCollectorError = "ai_usage.py が見つかりません"
            return
        }
        guard let python = findPythonExecutable() else {
            lastCollectorError = "python3 が見つかりません"
            return
        }

        isCollecting = true
        lastCollectorError = nil

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: python)
        proc.arguments = [script, "--write-cache"]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice

        var env = ProcessInfo.processInfo.environment
        let extraPaths = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path,
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".antigravity/bin").path,
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin",
        ]
        let curPath = env["PATH"] ?? ""
        let merged = (curPath.split(separator: ":").map(String.init) + extraPaths)
            .reduce(into: [String]()) { acc, item in
                if !item.isEmpty && !acc.contains(item) { acc.append(item) }
            }
        env["PATH"] = merged.joined(separator: ":")
        proc.environment = env

        var completed = false
        let finishLock = NSLock()
        let markFinished: () -> Bool = {
            finishLock.lock()
            defer { finishLock.unlock() }
            if completed { return false }
            completed = true
            return true
        }

        proc.terminationHandler = { [weak self] _ in
            guard markFinished() else { return }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isCollecting = false
                self.refreshFromCache()
            }
        }

        do {
            try proc.run()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + kCollectTimeoutSeconds) { [weak self] in
                guard markFinished() else { return }
                if proc.isRunning {
                    proc.terminate()
                }
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.isCollecting = false
                    self.lastCollectorError = "収集がタイムアウトしました"
                    self.refreshFromCache()
                }
            }
        } catch {
            _ = markFinished()
            isCollecting = false
            lastCollectorError = "コレクタ起動失敗: \(error.localizedDescription)"
        }
    }
}

// MARK: - SwiftUI Popover Views

private struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct UsagePopoverView: View {
    @ObservedObject var store: UsageStore
    @Environment(\.colorScheme) private var colorScheme
    var onContentHeightChange: (CGFloat) -> Void
    var onQuit: () -> Void

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 8) {
                if let doc = store.document, !doc.providers.isEmpty {
                    ForEach(doc.providers) { provider in
                        ProviderCardView(provider: provider, now: store.now, isDark: isDark)
                    }

                    let updated = DateHelpers.formatUpdatedLocal(doc.updatedAt)
                    if !updated.isEmpty {
                        HStack {
                            Spacer()
                            Text("最終更新 \(updated)")
                                .font(.system(size: 10))
                                .foregroundColor(secondaryTextColor)
                        }
                        .padding(.top, 2)
                    }
                } else {
                    Text(store.lastCollectorError ?? "データなし（収集中…）")
                        .font(.system(size: 12))
                        .foregroundColor(secondaryTextColor)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .center)
                }

                Divider()
                    .padding(.vertical, 2)

                HStack(spacing: 8) {
                    Button(action: { store.runCollector() }) {
                        HStack(spacing: 5) {
                            if store.isCollecting {
                                ProgressView()
                                    .controlSize(.small)
                                    .scaleEffect(0.75)
                                Text("更新中…")
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("今すぐ更新")
                            }
                        }
                        .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.isCollecting)

                    Spacer()

                    Button(action: onQuit) {
                        Text("終了")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(secondaryTextColor)
                }
            }
            .padding(12)
            .background(
                GeometryReader { geo in
                    Color.clear.preference(key: ContentHeightKey.self, value: geo.size.height)
                }
            )
        }
        .frame(width: kPopoverWidth)
        .onPreferenceChange(ContentHeightKey.self) { height in
            onContentHeightChange(height)
        }
    }

    private var secondaryTextColor: Color {
        isDark
            ? Color(red: 0.820, green: 0.835, blue: 0.859)
            : Color(red: 0.294, green: 0.333, blue: 0.388)
    }
}

struct ProviderCardView: View {
    let provider: ProviderUsage
    let now: Date
    let isDark: Bool

    var body: some View {
        let sortedWins = sortWindows(provider.windows)
        let mainPct = mainWindow(of: provider)?.remainingPct
        let mainLevel = QuotaLevel.from(pct: mainPct)

        VStack(alignment: .leading, spacing: 8) {
            // Card header
            HStack(spacing: 8) {
                Text(provider.short.isEmpty ? "?" : provider.short)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(isDark ? Color(red: 0.067, green: 0.094, blue: 0.153) : .white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(mainLevel.badgeBackground(isDark: isDark))
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

                Text(provider.label)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(isDark
                        ? Color(red: 0.976, green: 0.980, blue: 0.984)
                        : Color(red: 0.067, green: 0.094, blue: 0.153))
                    .lineLimit(1)

                Spacer()

                if provider.stale == true {
                    Text("古い値")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(isDark
                            ? Color(red: 0.992, green: 0.878, blue: 0.278)
                            : Color(red: 0.573, green: 0.251, blue: 0.055))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(isDark
                            ? Color(red: 0.980, green: 0.800, blue: 0.082).opacity(0.22)
                            : Color(red: 0.996, green: 0.953, blue: 0.780))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .stroke(isDark
                                    ? Color(red: 0.980, green: 0.800, blue: 0.082).opacity(0.45)
                                    : Color(red: 0.961, green: 0.620, blue: 0.043),
                                    lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
            }

            // Main windows
            ForEach(sortedWins) { w in
                GaugeRowView(window: w, now: now, isDark: isDark)
            }

            // Reset credits (e.g. Codex)
            if let rc = provider.resetCredits, let available = rc.available {
                ResetCreditsRowView(rc: rc, available: available, isDark: isDark)
            }

            // Extra groups (e.g. Antigravity Claude/GPT models)
            ForEach(provider.extraGroups ?? []) { group in
                let gWins = sortWindows(group.windows)
                if !gWins.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Rectangle()
                            .fill(dividerColor)
                            .frame(height: 1)
                        Text(group.label)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(isDark
                                ? Color(red: 0.820, green: 0.835, blue: 0.859)
                                : Color(red: 0.216, green: 0.255, blue: 0.318))
                        ForEach(gWins) { w in
                            GaugeRowView(window: w, now: now, isDark: isDark)
                        }
                    }
                    .padding(.top, 2)
                }
            }

            // Error display when no windows available
            if sortedWins.isEmpty && (provider.extraGroups ?? []).isEmpty {
                let errMsg = String((provider.error ?? "データなし").prefix(140))
                Text("⚠ \(errMsg)")
                    .font(.system(size: 11))
                    .foregroundColor(isDark
                        ? Color(red: 0.988, green: 0.647, blue: 0.647)
                        : Color(red: 0.725, green: 0.110, blue: 0.110))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(cardBackground)
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(cardBorder, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var cardBackground: Color {
        isDark
            ? Color.white.opacity(0.08)
            : Color(red: 0.949, green: 0.957, blue: 0.969) // #f2f4f7
    }

    private var cardBorder: Color {
        isDark
            ? Color.white.opacity(0.16)
            : Color(red: 0.812, green: 0.835, blue: 0.875) // #cfd5df
    }

    private var dividerColor: Color {
        isDark
            ? Color.white.opacity(0.14)
            : Color(red: 0.812, green: 0.835, blue: 0.875)
    }
}

struct GaugeRowView: View {
    let window: WindowUsage
    let now: Date
    let isDark: Bool

    var body: some View {
        let clamped: Double? = window.remainingPct.flatMap { v in
            v.isNaN ? nil : max(0.0, min(100.0, v))
        }
        let level = QuotaLevel.from(pct: clamped)
        let titleText = (window.extraLabel?.isEmpty == false)
            ? "\(window.label)（\(window.extraLabel!)）"
            : window.label
        let pctText = clamped.map { "残り \(Int($0.rounded()))%" } ?? "--%"
        let resetText = DateHelpers.formatResetCountdown(
            resetsAt: window.resetsAt,
            fallbackText: window.resetText,
            now: now
        )

        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(titleText)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(isDark
                        ? Color(red: 0.953, green: 0.957, blue: 0.965)
                        : Color(red: 0.122, green: 0.161, blue: 0.216))
                Spacer()
                Text(pctText)
                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                    .foregroundColor(level.textColor(isDark: isDark))
            }

            // Progress bar track + fill
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(isDark
                        ? Color.white.opacity(0.22)
                        : Color(red: 0.820, green: 0.835, blue: 0.859))
                    .frame(width: kBarWidth, height: 8)

                if let c = clamped, c > 0 {
                    let rawPx = CGFloat(c / 100.0) * kBarWidth
                    let fillPx = max(6, min(kBarWidth, rawPx))
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(level.barFillColor(isDark: isDark))
                        .frame(width: fillPx, height: 8)
                }
            }

            if let resetText = resetText {
                HStack {
                    Spacer()
                    Text(resetText)
                        .font(.system(size: 10))
                        .foregroundColor(isDark
                            ? Color(red: 0.820, green: 0.835, blue: 0.859)
                            : Color(red: 0.294, green: 0.333, blue: 0.388))
                }
            }
        }
    }
}

struct ResetCreditsRowView: View {
    let rc: ResetCredits
    let available: Int
    let isDark: Bool

    var body: some View {
        let label = (rc.stale == true) ? "残りリセット回数（古い値）" : "残りリセット回数"
        let valueText: String = {
            var txt = "\(available)回"
            if let app = rc.applicable, app != available {
                txt += "（今使えるのは\(app)回）"
            }
            return txt
        }()
        let level: QuotaLevel = available > 0 ? .ok : .unknown

        VStack(spacing: 6) {
            Rectangle()
                .fill(isDark
                    ? Color.white.opacity(0.14)
                    : Color(red: 0.812, green: 0.835, blue: 0.875))
                .frame(height: 1)
            HStack(spacing: 8) {
                Text(label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(isDark
                        ? Color(red: 0.953, green: 0.957, blue: 0.965)
                        : Color(red: 0.122, green: 0.161, blue: 0.216))
                Spacer()
                Text(valueText)
                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                    .foregroundColor(level.textColor(isDark: isDark))
            }
        }
        .padding(.top, 2)
    }
}

// MARK: - AppKit Status Bar & Popover Controller

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var store: UsageStore!
    private var appearanceObservation: NSKeyValueObservation?
    private var globalClickMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        store = UsageStore()
        store.onDocumentChanged = { [weak self] in
            self?.updateStatusButtonTitle()
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(handleStatusButtonClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            appearanceObservation = button.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async {
                    self?.updateStatusButtonTitle()
                }
            }
        }

        popover = NSPopover()
        popover.contentSize = NSSize(width: kPopoverWidth, height: 420)
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        let rootView = UsagePopoverView(
            store: store,
            onContentHeightChange: { [weak self] measured in
                guard let self = self, measured > 40 else { return }
                let clamped = min(kPopoverMaxHeight, max(180, ceil(measured) + 4))
                if abs(self.popover.contentSize.height - clamped) > 1 {
                    self.popover.contentSize = NSSize(width: kPopoverWidth, height: clamped)
                }
            },
            onQuit: {
                NSApp.terminate(nil)
            }
        )
        popover.contentViewController = NSHostingController(rootView: rootView)

        updateStatusButtonTitle()
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopGlobalClickMonitor()
    }

    private func isStatusBarDark() -> Bool {
        guard let button = statusItem?.button else { return true }
        return button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private func updateStatusButtonTitle() {
        guard let button = statusItem?.button else { return }
        let isDark = isStatusBarDark()
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
        let sepColor = isDark
            ? NSColor(srgbRed: 0.612, green: 0.639, blue: 0.686, alpha: 0.85)
            : NSColor(srgbRed: 0.450, green: 0.480, blue: 0.530, alpha: 0.85)

        let order: [(id: String, short: String)] = [
            ("claude", "C"),
            ("codex", "X"),
            ("antigravity", "G"),
        ]
        let byId = Dictionary(uniqueKeysWithValues: (store.document?.providers ?? []).map { ($0.id, $0) })

        let title = NSMutableAttributedString()
        for (idx, item) in order.enumerated() {
            if idx > 0 {
                title.append(NSAttributedString(
                    string: " · ",
                    attributes: [.font: font, .foregroundColor: sepColor]
                ))
            }
            let p = byId[item.id]
            let pct = p.flatMap { mainWindow(of: $0)?.remainingPct }
            let staleMark = (p?.stale == true) ? "!" : ""
            let pctStr: String
            if let pct = pct, !pct.isNaN {
                pctStr = "\(Int(pct.rounded()))%"
            } else {
                pctStr = "--"
            }
            let color = QuotaLevel.from(pct: pct).menuBarNSColor(isDark: isDark)
            title.append(NSAttributedString(
                string: "\(item.short) \(pctStr)\(staleMark)",
                attributes: [.font: font, .foregroundColor: color]
            ))
        }

        button.attributedTitle = title
    }

    @objc private func handleStatusButtonClick(_ sender: Any?) {
        if let event = NSApp.currentEvent, event.type == .rightMouseUp {
            showContextMenu()
            return
        }
        togglePopover()
    }

    private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            closePopover()
        } else {
            store.refreshFromCache()
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            startGlobalClickMonitor()
        }
    }

    private func closePopover() {
        popover.performClose(nil)
        stopGlobalClickMonitor()
    }

    func popoverDidClose(_ notification: Notification) {
        stopGlobalClickMonitor()
    }

    private func startGlobalClickMonitor() {
        stopGlobalClickMonitor()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            if self?.popover.isShown == true {
                self?.closePopover()
            }
        }
    }

    private func stopGlobalClickMonitor() {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalClickMonitor = nil
        }
    }

    private func showContextMenu() {
        closePopover()
        let menu = NSMenu()
        let refreshItem = NSMenuItem(
            title: store.isCollecting ? "更新中…" : "今すぐ更新",
            action: #selector(menuRefresh),
            keyEquivalent: "r"
        )
        refreshItem.target = self
        refreshItem.isEnabled = !store.isCollecting
        menu.addItem(refreshItem)

        let openCacheItem = NSMenuItem(
            title: "キャッシュ JSON を Finder で表示",
            action: #selector(menuRevealCache),
            keyEquivalent: ""
        )
        openCacheItem.target = self
        menu.addItem(openCacheItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(
            title: "AI Usage を終了",
            action: #selector(menuQuit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func menuRefresh() {
        store.runCollector()
    }

    @objc private func menuRevealCache() {
        NSWorkspace.shared.activateFileViewerSelecting([store.cacheURL])
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }
}

// MARK: - Entry Point

@main
enum AIUsageMain {
    private static let delegate = AppDelegate()

    static func main() {
        let app = NSApplication.shared
        app.delegate = delegate
        app.run()
    }
}
