import AppKit
import Combine
import Foundation

@MainActor
final class UtilitiesCoordinator: ObservableObject {
    let keepAwake: KeepAwakeService
    let clipboardHistory: ClipboardHistoryService
    let screenshotMonitor: ScreenshotClipboardMonitor
    let quitOnClose: QuitOnCloseService
    let scrollInverter: ScrollInverterService
    let finderCutPaste: FinderCutPasteService
    let speechTranscription: SpeechTranscriptionService
    let settings: AppSettings

    private var cancellables: Set<AnyCancellable> = []

    init(settings: AppSettings, clipboardStorageURL: URL? = nil) {
        self.settings = settings
        self.keepAwake = KeepAwakeService()
        let history = ClipboardHistoryService(storageURL: clipboardStorageURL)
        self.clipboardHistory = history
        self.screenshotMonitor = ScreenshotClipboardMonitor { [weak history] url, image in
            history?.recordScreenshot(from: url, image: image)
        }
        self.quitOnClose = QuitOnCloseService()
        self.scrollInverter = ScrollInverterService()
        self.finderCutPaste = FinderCutPasteService()
        self.speechTranscription = SpeechTranscriptionService(settings: settings)

        bindSettings()

        let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil
        if !isTesting {
            updateScreenshotMonitoringState()
        }
    }

    private func bindSettings() {
        // Keep Awake
        keepAwake.preventLidSleep = settings.keepAwakePreventDisplaySleep

        settings.$keepAwakePreventDisplaySleep
            .receive(on: DispatchQueue.main)
            .sink { [weak self] val in
                self?.keepAwake.preventLidSleep = val
            }
            .store(in: &cancellables)

        keepAwake.$preventLidSleep
            .receive(on: DispatchQueue.main)
            .sink { [weak self] val in
                if self?.settings.keepAwakePreventDisplaySleep != val {
                    self?.settings.keepAwakePreventDisplaySleep = val
                }
            }
            .store(in: &cancellables)

        // Screenshot auto-copy to clipboard
        settings.$autoCopyScreenshotsToClipboard
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateScreenshotMonitoringState()
            }
            .store(in: &cancellables)

        settings.$clipboardHistoryEnabled
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateScreenshotMonitoringState()
            }
            .store(in: &cancellables)
    }

    private func updateScreenshotMonitoringState() {
        if settings.autoCopyScreenshotsToClipboard && settings.clipboardHistoryEnabled {
            screenshotMonitor.start()
        } else {
            screenshotMonitor.stop()
        }
    }
}
