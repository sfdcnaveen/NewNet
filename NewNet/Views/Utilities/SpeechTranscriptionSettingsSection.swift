import AppKit
import SwiftUI

struct SpeechTranscriptionSettingsSection: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var speechService: SpeechTranscriptionService
    @ObservedObject private var modelManager: SpeechModelManager
    @ObservedObject private var permissionsManager = PermissionsManager.shared

    @Environment(\.colorScheme) private var colorScheme

    init(settings: AppSettings, speechService: SpeechTranscriptionService) {
        self.settings = settings
        self.speechService = speechService
        self._modelManager = ObservedObject(wrappedValue: speechService.modelManager)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.medium) {
            HStack(spacing: DesignTokens.Spacing.medium) {
                Image(systemName: "waveform")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DesignTokens.Colors.adaptiveAccent(for: colorScheme))
                    .accessibilityHidden(true)

                Text("Audio Transcription")
                    .font(.subheadline.weight(.semibold))

                Spacer()

                Toggle("", isOn: transcriptionEnabledBinding)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityLabel("Enable Audio Transcription")
            }

            if settings.speechTranscriptionEnabled {
                if !modelManager.isModelReady {
                    Divider()
                        .opacity(0.35)

                    modelDownloadBlock
                }

                Divider()
                    .opacity(0.35)

                keepModelReadyRow

                if modelManager.isModelReady {
                    if modelManager.runtimeLoadState.isLoading {
                        Divider()
                            .opacity(0.35)

                        HStack(spacing: DesignTokens.Spacing.small) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Loading model…")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    } else if case .failed(let message) = modelManager.runtimeLoadState {
                        Divider()
                            .opacity(0.35)

                        Text(message)
                            .font(.caption2)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if !speechService.audioRecorder.authorizationStatus.isAuthorized {
                    Divider()
                        .opacity(0.35)

                    microphonePermissionRow
                }

                if !permissionsManager.isAccessibilityGranted {
                    Divider()
                        .opacity(0.35)

                    accessibilityPermissionRow
                }
            } else if modelManager.isModelReady {
                Divider()
                    .opacity(0.35)

                HStack(spacing: DesignTokens.Spacing.small) {
                    Text(modelManager.spec.displayName)
                        .font(.caption.weight(.medium))

                    Spacer()

                    Button("Delete", role: .destructive) {
                        modelManager.deleteModel()
                    }
                    .buttonStyle(LiquidGlassButtonStyle(tint: .red, cornerRadius: DesignTokens.Radius.chip))
                    .controlSize(.small)
                    .accessibilityLabel("Delete Whisper Large v3 Turbo model")
                }
            }
        }
        .padding(DesignTokens.Spacing.medium)
        .liquidGlassCard(cornerRadius: DesignTokens.Radius.medium)
        .onAppear {
            modelManager.refreshModelStateFromDiskAsync()
            speechService.audioRecorder.refreshAuthorizationStatus()
            _ = permissionsManager.refresh(prompt: false)
        }
    }

    private var transcriptionEnabledBinding: Binding<Bool> {
        Binding(
            get: { settings.speechTranscriptionEnabled },
            set: { newValue in
                settings.speechTranscriptionEnabled = newValue
                if newValue {
                    settings.resetSpeechShortcutToDefault()
                    modelManager.refreshModelStateFromDiskAsync()
                }
            }
        )
    }

    // MARK: - Keep Model Ready

    private var keepModelReadyRow: some View {
        HStack(spacing: DesignTokens.Spacing.medium) {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                Text("Keep Model Ready")
                    .font(.caption.weight(.medium))
                Text("Faster dictation.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Toggle("", isOn: $settings.speechKeepModelReady)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel("Keep Model Ready")
        }
    }

    // MARK: - Model Download

    @ViewBuilder
    private var modelDownloadBlock: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
            HStack(spacing: DesignTokens.Spacing.small) {
                Text(modelManager.spec.displayName)
                    .font(.caption.weight(.medium))

                Spacer()

                modelActionControl
            }

            if case .downloading(let progress) = modelManager.modelState {
                HStack(spacing: DesignTokens.Spacing.small) {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.caption2.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            } else if case .preparing = modelManager.modelState {
                HStack(spacing: DesignTokens.Spacing.small) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Preparing…")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else if case .failed(let message) = modelManager.modelState {
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var modelActionControl: some View {
        switch modelManager.modelState {
        case .notDownloaded:
            Button("Download") {
                modelManager.downloadModel()
            }
            .buttonStyle(LiquidGlassButtonStyle(tint: .accentColor, isProminent: true, cornerRadius: DesignTokens.Radius.chip))
            .controlSize(.small)
            .accessibilityLabel("Download Whisper Large v3 Turbo model")
        case .downloading, .preparing:
            Button("Cancel") {
                modelManager.cancelDownload()
            }
            .buttonStyle(LiquidGlassButtonStyle(cornerRadius: DesignTokens.Radius.chip))
            .controlSize(.small)
            .accessibilityLabel("Cancel model download")
        case .ready:
            EmptyView()
        case .failed:
            Button("Retry") {
                modelManager.downloadModel()
            }
            .buttonStyle(LiquidGlassButtonStyle(tint: .accentColor, isProminent: true, cornerRadius: DesignTokens.Radius.chip))
            .controlSize(.small)
            .accessibilityLabel("Retry model download")
        }
    }

    // MARK: - Missing Permissions (Only shown when not granted)

    private var microphonePermissionRow: some View {
        HStack {
            Text("Microphone Access")
                .font(.caption.weight(.medium))
            Spacer()
            Button(speechService.audioRecorder.authorizationStatus == .notDetermined ? "Grant" : "Open Settings") {
                Task { @MainActor in
                    if speechService.audioRecorder.authorizationStatus == .notDetermined {
                        _ = await speechService.audioRecorder.requestMicrophonePermission()
                    } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            .buttonStyle(LiquidGlassButtonStyle(tint: .accentColor, cornerRadius: DesignTokens.Radius.chip))
            .controlSize(.small)
        }
    }

    private var accessibilityPermissionRow: some View {
        HStack {
            Text("Accessibility Access")
                .font(.caption.weight(.medium))
            Spacer()
            Button("Grant") {
                permissionsManager.requestAccessibility()
            }
            .buttonStyle(LiquidGlassButtonStyle(tint: .accentColor, cornerRadius: DesignTokens.Radius.chip))
            .controlSize(.small)
        }
    }
}
