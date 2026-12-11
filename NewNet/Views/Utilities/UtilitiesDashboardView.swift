import AppKit
import SwiftUI

struct UtilitiesDashboardView: View {
    @ObservedObject var coordinator: UtilitiesCoordinator
    @ObservedObject var settings: AppSettings
    var onOpenSettings: (() -> Void)?

    @ObservedObject private var keepAwake: KeepAwakeService
    @ObservedObject private var scrollInverter: ScrollInverterService
    @ObservedObject private var finderCutPaste: FinderCutPasteService
    @ObservedObject private var quitOnClose: QuitOnCloseService
    @ObservedObject private var speechTranscription: SpeechTranscriptionService
    @ObservedObject private var speechModelManager: SpeechModelManager
    @ObservedObject private var permissionsManager = PermissionsManager.shared

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copiedTranscript = false

    init(coordinator: UtilitiesCoordinator, settings: AppSettings, onOpenSettings: (() -> Void)? = nil) {
        self.coordinator = coordinator
        self.settings = settings
        self.onOpenSettings = onOpenSettings
        self._keepAwake = ObservedObject(wrappedValue: coordinator.keepAwake)
        self._scrollInverter = ObservedObject(wrappedValue: coordinator.scrollInverter)
        self._finderCutPaste = ObservedObject(wrappedValue: coordinator.finderCutPaste)
        self._quitOnClose = ObservedObject(wrappedValue: coordinator.quitOnClose)
        self._speechTranscription = ObservedObject(wrappedValue: coordinator.speechTranscription)
        self._speechModelManager = ObservedObject(wrappedValue: coordinator.speechTranscription.modelManager)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Section Header
            HStack {
                Text("macOS Utilities")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let onOpenSettings = onOpenSettings {
                    Button {
                        onOpenSettings()
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Utilities Settings")
                    .help("Utilities Settings")
                }
            }

            // Accessibility permission banner (only visible if an enabled utility requires accessibility)
            if !permissionsManager.isAccessibilityGranted && anyAccessibilityFeatureEnabled {
                accessibilityStatusBanner
            }

            // Keep Awake Card
            keepAwakeCard

            // Speech-to-Text Card
            speechTranscriptionCard

            // Mouse Scroll Inverter Card
            scrollInverterCard

            // Finder Cut & Paste Card
            finderCutPasteCard

            // Quit on Close Card
            quitOnCloseCard
        }
        .padding(.vertical, 4)
    }

    private var anyAccessibilityFeatureEnabled: Bool {
        scrollInverter.isEnabled || finderCutPaste.isEnabled || quitOnClose.isEnabled || speechTranscription.isEnabled
    }

    // MARK: - Accessibility Status Banner

    private var accessibilityStatusBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.orange)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Accessibility Permission Required")
                        .font(.system(size: 11, weight: .semibold))
                    Text("Enable NewNet in System Settings to use gesture, mouse, and Finder tools.")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }

            HStack(spacing: 6) {
                Button {
                    permissionsManager.requestAccessibility()
                } label: {
                    Text("Open System Settings")
                        .font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(LiquidGlassButtonStyle(cornerRadius: DesignTokens.Radius.chip))

                Button {
                    withAnimation(reduceMotion ? nil : DesignTokens.Animation.transition) {
                        _ = permissionsManager.refresh(prompt: false)
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 9, weight: .semibold))
                        Text("Check Again")
                            .font(.system(size: 10, weight: .medium))
                    }
                }
                .buttonStyle(LiquidGlassButtonStyle(cornerRadius: DesignTokens.Radius.chip))
                .help("Re-query macOS Accessibility permissions")

                Spacer()

                Button {
                    SystemPermissionsHelper.restartApplication()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 9))
                        Text("Restart")
                            .font(.system(size: 10, weight: .medium))
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Restart NewNet if macOS requires a process relaunch to apply permissions")

                Button {
                    SystemPermissionsHelper.resetAccessibilityPermissions()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 9))
                        Text("Reset TCC")
                            .font(.system(size: 10, weight: .medium))
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Reset macOS TCC database entry for NewNet using tccutil")
            }
            .padding(.top, 2)
        }
        .padding(10)
        .liquidGlassCard(cornerRadius: DesignTokens.Radius.medium, tint: .orange)
    }

    // MARK: - Keep Awake Card

    private var keepAwakeCard: some View {
        let isAwake = keepAwake.isActive
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                ZStack {
                    Circle()
                        .fill(isAwake ? Color.orange.opacity(0.18) : Color.secondary.opacity(0.12))
                        .frame(width: 28, height: 28)
                    Image(systemName: isAwake ? "cup.and.saucer.fill" : "cup.and.saucer")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isAwake ? Color.orange : Color.secondary)
                }

                HStack(spacing: 6) {
                    Text("Keep Awake")
                        .font(.system(size: 13, weight: .semibold))

                    if isAwake {
                        Text(keepAwake.remainingTimeFormatted)
                            .font(.system(size: 10, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(colorScheme == .dark ? Color.black.opacity(0.9) : Color.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.orange))
                    }
                }

                Spacer()

                Button {
                    withAnimation(reduceMotion ? nil : DesignTokens.Animation.hover) {
                        keepAwake.toggle()
                    }
                } label: {
                    Image(systemName: isAwake ? "power" : "play.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isAwake ? Color.red : Color.primary)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(LiquidGlassButtonStyle(tint: isAwake ? .red : nil, isCircular: true))
                .accessibilityLabel(isAwake ? "Deactivate Keep Awake" : "Activate Keep Awake")
                .help(isAwake ? "Deactivate Keep Awake" : "Activate Keep Awake")
            }

            // Duration selector pills (additive when active countdown)
            HStack(spacing: 6) {
                let isTimed = isAwake && (keepAwake.remainingSeconds != nil)
                let durations: [(title: String, spoken: String, mins: Int)] = [
                    ("∞", "Indefinite", 0),
                    (isTimed ? "+15m" : "15m", "15 minutes", 15),
                    (isTimed ? "+30m" : "30m", "30 minutes", 30),
                    (isTimed ? "+1h" : "1h", "1 hour", 60),
                    (isTimed ? "+2h" : "2h", "2 hours", 120)
                ]

                ForEach(durations, id: \.mins) { item in
                    let isIndefiniteActive = isAwake && keepAwake.remainingSeconds == nil && item.mins == 0
                    Button {
                        withAnimation(reduceMotion ? nil : DesignTokens.Animation.transition) {
                            if item.mins == 0 {
                                keepAwake.activate(minutes: 0)
                            } else if isTimed {
                                keepAwake.addMinutes(item.mins)
                            } else {
                                keepAwake.activate(minutes: item.mins)
                            }
                        }
                    } label: {
                        Text(item.title)
                            .font(.system(size: 11, weight: isIndefiniteActive ? .semibold : .medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .liquidGlassPill(
                                tint: isIndefiniteActive ? Color.orange : nil,
                                isActive: isIndefiniteActive
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.mins == 0 ? item.spoken : (isTimed ? "Add \(item.spoken)" : "Keep awake for \(item.spoken)"))
                    .accessibilityAddTraits(isIndefiniteActive ? .isSelected : [])
                }

                Spacer()
            }

            Divider()
                .opacity(0.35)
                .padding(.vertical, 2)

            // Clamshell Keep Awake Toggle
            HStack {
                Text("Keep awake when lid is closed")
                    .font(.system(size: 11, weight: .medium))

                Spacer()

                Toggle("", isOn: $keepAwake.preventLidSleep)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityLabel("Keep awake when lid is closed")
            }
        }
        .padding(12)
        .liquidGlassCard()
    }

    // MARK: - Scroll Inverter Card

    private var scrollInverterCard: some View {
        let isRunning = scrollInverter.isRunning
        let accent = DesignTokens.Colors.adaptiveAccent(for: colorScheme)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                ZStack {
                    Circle()
                        .fill(isRunning ? accent.opacity(0.18) : Color.secondary.opacity(0.12))
                        .frame(width: 28, height: 28)
                    Image(systemName: "computermouse")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isRunning ? accent : Color.secondary)
                }

                Text("Inverse Mouse Scrolling")
                    .font(.system(size: 13, weight: .semibold))

                Spacer()

                Toggle("", isOn: $scrollInverter.isEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .accessibilityLabel("Inverse Mouse Scrolling")
            }

            if (scrollInverter.hasPermissionError || !permissionsManager.isAccessibilityGranted) && scrollInverter.isEnabled {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                    Text("Accessibility permission required")
                        .font(.system(size: 11))
                    Spacer()
                    Button("Grant") {
                        permissionsManager.requestAccessibility()
                    }
                    .buttonStyle(LiquidGlassButtonStyle())
                }
                .padding(.top, 4)
            }
        }
        .padding(12)
        .liquidGlassCard()
    }

    // MARK: - Finder Cut & Paste Card

    private var finderCutPasteCard: some View {
        let isRunning = finderCutPaste.isRunning
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                ZStack {
                    Circle()
                        .fill(isRunning ? Color.purple.opacity(0.18) : Color.secondary.opacity(0.12))
                        .frame(width: 28, height: 28)
                    Image(systemName: "scissors")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isRunning ? Color.purple : Color.secondary)
                }

                Text("Finder Cut & Paste")
                    .font(.system(size: 13, weight: .semibold))

                Spacer()

                Toggle("", isOn: $finderCutPaste.isEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .accessibilityLabel("Finder Cut & Paste")
            }

            if !finderCutPaste.markedURLs.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 11))
                        .foregroundStyle(.purple)
                    Text("\(finderCutPaste.markedURLs.count) item(s) marked for move in Finder")
                        .font(.system(size: 11, weight: .medium))
                    Spacer()
                }
                .padding(.top, 2)
            }

            if (finderCutPaste.hasPermissionError || !permissionsManager.isAccessibilityGranted) && finderCutPaste.isEnabled {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                    Text("Accessibility permission required")
                        .font(.system(size: 11))
                    Spacer()
                    Button("Grant") {
                        permissionsManager.requestAccessibility()
                    }
                    .buttonStyle(LiquidGlassButtonStyle())
                }
                .padding(.top, 4)
            }
        }
        .padding(12)
        .liquidGlassCard()
    }

    // MARK: - Quit on Close Card

    private var quitOnCloseCard: some View {
        let isEnabled = quitOnClose.isEnabled
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                ZStack {
                    Circle()
                        .fill(isEnabled ? Color.red.opacity(0.18) : Color.secondary.opacity(0.12))
                        .frame(width: 28, height: 28)
                    Image(systemName: "xmark.app")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isEnabled ? Color.red : Color.secondary)
                }

                Text("Quit on Close")
                    .font(.system(size: 13, weight: .semibold))

                Spacer()

                Toggle("", isOn: $quitOnClose.isEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .accessibilityLabel("Quit on Close")
            }

            if (quitOnClose.hasPermissionError || !permissionsManager.isAccessibilityGranted) && isEnabled {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                    Text("Accessibility permission required")
                        .font(.system(size: 11))
                    Spacer()
                    Button("Grant") {
                        permissionsManager.requestAccessibility()
                    }
                    .buttonStyle(LiquidGlassButtonStyle())
                }
                .padding(.top, 4)
            }
        }
        .padding(12)
        .liquidGlassCard()
    }

    // MARK: - Speech-to-Text Card

    private var speechTranscriptionCard: some View {
        let isRecording = speechTranscription.phase.isRecording
        let isLoadingModel = speechModelManager.runtimeLoadState.isLoading
        let isTranscribing = speechTranscription.phase.isTranscribing && !isLoadingModel
        let isReady = speechTranscription.isEnabled && speechModelManager.isModelReady

        let badgeColor: Color = if isRecording {
            .red
        } else if isLoadingModel {
            .orange
        } else if isTranscribing {
            .accentColor
        } else if isReady {
            .green
        } else if speechTranscription.isEnabled {
            .orange
        } else {
            .secondary
        }

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                ZStack {
                    Circle()
                        .fill(speechTranscription.isEnabled ? badgeColor.opacity(0.18) : Color.secondary.opacity(0.12))
                        .frame(width: 28, height: 28)
                    Image(systemName: isRecording ? "mic.fill" : "waveform")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(speechTranscription.isEnabled ? badgeColor : Color.secondary)
                }

                HStack(spacing: 6) {
                    Text("Speech-to-Text")
                        .font(.system(size: 13, weight: .semibold))

                    if isRecording {
                        Text("LISTENING")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.red))
                    } else if isLoadingModel {
                        Text("LOADING MODEL")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(colorScheme == .dark ? Color.black.opacity(0.9) : Color.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.orange))
                    } else if isTranscribing {
                        Text("TRANSCRIBING")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.accentColor))
                    }
                }

                Spacer()

                speechActionControl
            }

            if !speechTranscription.lastTranscript.isEmpty {
                HStack(spacing: 8) {
                    Text(speechTranscription.lastTranscript)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Button(copiedTranscript ? "Copied" : "Copy") {
                        speechTranscription.copyLastTranscript()
                        copiedTranscript = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                            copiedTranscript = false
                        }
                    }
                    .buttonStyle(LiquidGlassButtonStyle(cornerRadius: DesignTokens.Radius.chip))
                    .controlSize(.small)
                }
                .padding(.top, 2)
            }
        }
        .padding(12)
        .liquidGlassCard()
    }

    @ViewBuilder
    private var speechActionControl: some View {
        if !speechTranscription.isEnabled || !speechModelManager.isModelReady {
            Button("Settings") {
                onOpenSettings?()
            }
            .buttonStyle(LiquidGlassButtonStyle(cornerRadius: DesignTokens.Radius.chip))
            .controlSize(.small)
        } else if speechTranscription.phase.isTranscribing {
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel(
                    speechModelManager.runtimeLoadState.isLoading
                        ? "Loading speech model"
                        : "Transcribing speech"
                )
        } else {
            let isRecording = speechTranscription.phase.isRecording
            HStack(spacing: 6) {
                if speechModelManager.runtimeLoadState.isLoading && !isRecording {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Loading speech model")
                }

                Button {
                    speechTranscription.toggleTranscription()
                } label: {
                    Image(systemName: isRecording ? "stop.fill" : "mic.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isRecording ? Color.red : Color.primary)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(LiquidGlassButtonStyle(tint: isRecording ? .red : nil, isCircular: true))
                .help(isRecording ? "Stop dictation" : "Start dictation")
                .accessibilityLabel(isRecording ? "Stop speech transcription" : "Start speech transcription")
            }
        }
    }
}
