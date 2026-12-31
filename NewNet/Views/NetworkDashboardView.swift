import AppKit
import SwiftUI

struct NetworkDashboardView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var networkMonitor: NetworkSpeedMonitor
    @ObservedObject var speedTestService: SpeedTestService

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header
            HStack {
                Text("Network")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Label(networkMonitor.connectionStatus.title, systemImage: statusIcon)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(statusColor)
            }

            // Download & Upload metric cards with liquid glass specular highlights
            HStack(spacing: 10) {
                metric(title: "Download", value: ByteCountFormatter.compactSpeedString(for: networkMonitor.snapshot.downloadBytesPerSecond), icon: "arrow.down", tint: DesignTokens.Colors.adaptiveAccent(for: colorScheme))
                metric(title: "Upload", value: ByteCountFormatter.compactSpeedString(for: networkMonitor.snapshot.uploadBytesPerSecond), icon: "arrow.up", tint: .green)
            }

            // Interface Traffic & Graph Card
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DesignTokens.Colors.adaptiveAccent(for: colorScheme))
                    Text(networkMonitor.activeInterfaceName ?? "Active Interface")
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    Text(sessionUsageText)
                        .font(.system(size: 10, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                if !networkMonitor.history.isEmpty {
                    NetworkHistoryGraph(samples: networkMonitor.history)
                        .frame(height: 52)
                        .padding(.vertical, 2)
                        .accessibilityLabel("Recent network activity graph")
                }
            }
            .padding(12)
            .liquidGlassCard(cornerRadius: DesignTokens.Radius.medium)

            // Speed Test Card
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Internet Speed Test", systemImage: "gauge.with.needle")
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    if speedTestService.isRunning {
                        Button("Cancel") { speedTestService.cancel() }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.red)
                    } else {
                        Button(speedTestService.downloadMegabitsPerSecond == nil ? "Start Test" : "Test Again") {
                            speedTestService.start()
                        }
                        .buttonStyle(LiquidGlassButtonStyle(cornerRadius: DesignTokens.Radius.chip))
                        .font(.system(size: 11, weight: .medium))
                    }
                }

                if case .failed(let message) = speedTestService.phase {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.orange)
                            .accessibilityHidden(true)
                        Text(message)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                } else if speedTestService.latencyMilliseconds != nil
                            || speedTestService.downloadMegabitsPerSecond != nil
                            || speedTestService.uploadMegabitsPerSecond != nil {
                    HStack(spacing: 8) {
                        Text("↓\(speedTestService.downloadMegabitsPerSecond.map { "\(formatted($0, decimals: 1)) Mbps" } ?? "—")  ↑\(speedTestService.uploadMegabitsPerSecond.map { "\(formatted($0, decimals: 1)) Mbps" } ?? "—")")
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                        if let latency = speedTestService.latencyMilliseconds {
                            Text("•")
                                .foregroundStyle(.tertiary)
                            Text("\(formatted(latency, decimals: 0)) ms")
                                .font(.system(size: 10, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .transition(reduceMotion ? .identity : .opacity)
                }
            }
            .padding(12)
            .liquidGlassCard(cornerRadius: DesignTokens.Radius.medium)

            // Active Applications Section
            VStack(alignment: .leading, spacing: 8) {
                Toggle(
                    "Show active applications",
                    isOn: Binding(
                        get: { settings.showActiveApplications },
                        set: { settings.showActiveApplications = $0 }
                    )
                )
                .toggleStyle(.checkbox)
                .font(.system(size: 11))
                .onChange(of: settings.showActiveApplications) { _, enabled in
                    networkMonitor.setProcessMonitoringEnabled(enabled)
                }

                if settings.showActiveApplications {
                    if networkMonitor.processUsage.isEmpty {
                        Text(networkMonitor.processMonitoringMessage ?? "Measuring application network activity…")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(networkMonitor.processUsage) { process in
                            HStack(spacing: 8) {
                                ProcessIconView(processID: process.id, processName: process.name)
                                Text(process.name)
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                                Spacer()
                                Text("↓\(ByteCountFormatter.compactSpeedString(for: process.downloadBytesPerSecond)) ↑\(ByteCountFormatter.compactSpeedString(for: process.uploadBytesPerSecond))")
                                    .font(.system(size: 10))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .liquidGlassControl(cornerRadius: DesignTokens.Radius.small)
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
            .padding(12)
            .liquidGlassCard(cornerRadius: DesignTokens.Radius.medium)
        }
        .onAppear {
            networkMonitor.setProcessMonitoringEnabled(settings.showActiveApplications)
        }
        .onDisappear {
            networkMonitor.setProcessMonitoringEnabled(false)
        }
    }

    private var statusIcon: String {
        networkMonitor.connectionStatus == .connected ? "checkmark.circle.fill" : "exclamationmark.circle"
    }

    private var statusColor: Color {
        networkMonitor.connectionStatus == .connected ? .green : .secondary
    }

    private var sessionUsageText: String {
        "↓ \(ByteCountFormatter.compactFileSize(networkMonitor.usage.receivedBytes))  ↑ \(ByteCountFormatter.compactFileSize(networkMonitor.usage.sentBytes))"
    }

    private func metric(title: String, value: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(tint.opacity(0.16))
                    .frame(width: 28, height: 28)
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(tint)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .liquidGlassCard(cornerRadius: DesignTokens.Radius.medium, tint: tint.opacity(0.12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func formatted(_ value: Double, decimals: Int) -> String {
        let format: String
        switch decimals {
        case 0:
            format = "%.0f"
        case 1:
            format = "%.1f"
        case 2:
            format = "%.2f"
        default:
            format = "%.\(decimals)f"
        }

        return String(format: format, value)
    }
}

private struct ProcessIconView: View {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 64
        return cache
    }()

    let processID: pid_t
    let processName: String
    @State private var resolvedIcon: NSImage?

    private var cacheKey: String {
        "\(processID)-\(processName)"
    }

    var body: some View {
        let displayedIcon = resolvedIcon ?? Self.cache.object(forKey: cacheKey as NSString)
        Group {
            if let displayedIcon {
                Image(nsImage: displayedIcon)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
            } else {
                Image(systemName: "app.fill")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
        .task(id: cacheKey) {
            if let cached = Self.cache.object(forKey: cacheKey as NSString) {
                resolvedIcon = cached
                return
            }
            let icon = resolveProcessIcon()
            if let icon {
                Self.cache.setObject(icon, forKey: cacheKey as NSString)
            }
            resolvedIcon = icon
        }
    }

    private func resolveProcessIcon() -> NSImage? {
        guard let application = NSRunningApplication(processIdentifier: processID) else {
            return nil
        }

        if let icon = application.icon {
            return icon
        }

        if let bundleURL = application.bundleURL {
            return NSWorkspace.shared.icon(forFile: bundleURL.path)
        }

        guard let executableURL = application.executableURL else {
            return nil
        }

        var bundleURL = executableURL
        while bundleURL.path != "/" {
            if bundleURL.pathExtension == "app" {
                return NSWorkspace.shared.icon(forFile: bundleURL.path)
            }
            bundleURL.deleteLastPathComponent()
        }

        return nil
    }
}

private struct NetworkHistoryGraph: View {
    let samples: [NetworkHistorySample]
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Canvas { context, size in
            guard samples.count > 1 else { return }

            var maximum: Double = 1
            for sample in samples {
                maximum = max(maximum, sample.downloadBytesPerSecond, sample.uploadBytesPerSecond)
            }

            drawLine(
                context: &context,
                size: size,
                maximum: maximum,
                color: DesignTokens.Colors.adaptiveAccent(for: colorScheme),
                value: \.downloadBytesPerSecond
            )
            drawLine(
                context: &context,
                size: size,
                maximum: maximum,
                color: .green,
                value: \.uploadBytesPerSecond
            )
        }
    }

    private func drawLine(
        context: inout GraphicsContext,
        size: CGSize,
        maximum: Double,
        color: Color,
        value: KeyPath<NetworkHistorySample, Double>
    ) {
        var path = Path()
        let denominator = CGFloat(samples.count - 1)
        for index in samples.indices {
            let x = CGFloat(index) / denominator * size.width
            let y = size.height - CGFloat(samples[index][keyPath: value] / maximum) * size.height
            if index == samples.startIndex {
                path.move(to: CGPoint(x: x, y: y))
            } else {
                path.addLine(to: CGPoint(x: x, y: y))
            }
        }
        context.stroke(path, with: .color(color), lineWidth: 1.5)
    }
}
