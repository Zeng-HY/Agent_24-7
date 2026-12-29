import AppIntents
import Foundation
#if !WIDGET_EXTENSION
import TeleplyState
import UIKit
#endif

// The system keys of 遥应, for Control Center, the lock screen, the Action button, Shortcuts and Siri. None takes a parameter, so nothing
// ever has to be asked for first. The app and its extension both carry them, or the system could not open the app for them; they run in
// the app only. Each one is written out in full: the system reads titles and modes from the source while the app is built.

nonisolated struct OpenTeleplyIntent: AppIntent {
    static let title = LocalizedStringResource("打开遥应", table: "Controls")
    static let supportedModes: IntentModes = .foreground
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        QuickActionCoordinator.shared.submit("open")
        #endif
        return .result()
    }
}

nonisolated struct NewChatIntent: AppIntent {
    static let title = LocalizedStringResource("新建对话", table: "Controls")
    static let supportedModes: IntentModes = .foreground
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        QuickActionCoordinator.shared.submit("newChat")
        #endif
        return .result()
    }
}

nonisolated struct CameraAskIntent: AppIntent {
    static let title = LocalizedStringResource("拍照提问", table: "Controls")
    static let supportedModes: IntentModes = .foreground
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        QuickActionCoordinator.shared.submit("camera")
        #endif
        return .result()
    }
}

nonisolated struct PhotosAskIntent: AppIntent {
    static let title = LocalizedStringResource("发图提问", table: "Controls")
    static let supportedModes: IntentModes = .foreground
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        QuickActionCoordinator.shared.submit("photos")
        #endif
        return .result()
    }
}

nonisolated struct ResumeChatIntent: AppIntent {
    static let title = LocalizedStringResource("继续对话", table: "Controls")
    static let supportedModes: IntentModes = .foreground
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        QuickActionCoordinator.shared.submit("resume")
        #endif
        return .result()
    }
}

nonisolated struct PendingChatsIntent: AppIntent {
    static let title = LocalizedStringResource("待处理", table: "Controls")
    static let supportedModes: IntentModes = .foreground
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        QuickActionCoordinator.shared.submit("pending")
        #endif
        return .result()
    }
}

nonisolated struct RunningChatsIntent: AppIntent {
    static let title = LocalizedStringResource("进行中", table: "Controls")
    static let supportedModes: IntentModes = .foreground
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        QuickActionCoordinator.shared.submit("running")
        #endif
        return .result()
    }
}

/// 语音提问: one press to speak, the next to send, from wherever somebody is. The system starts the app for it behind the app in front, and
/// lets it use the microphone there as long as its card shows (VoiceAttributes). Where it does not, the app comes to the front.
nonisolated struct VoiceAskIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title = LocalizedStringResource("语音提问", table: "Controls")
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        if await KeyVoice.shared.press() == .front { await comeForward() }
        #endif
        return .result()
    }

    #if !WIDGET_EXTENSION
    @MainActor private func comeForward() async {
        let voice = KeyVoice.shared
        guard systemContext.currentMode.canContinueInForeground else { return voice.stranded() }
        do { try await continueInForeground(alwaysConfirm: false) } catch { return voice.stranded() }
        let latest = ContinuousClock.now + .seconds(4)
        while UIApplication.shared.applicationState != .active, ContinuousClock.now < latest {
            try? await Task.sleep(for: .milliseconds(50))
        }
        if await voice.goOn() == .front { voice.stranded() }
    }
    #endif
}

/// The gold button on the card. A card that is older than its question does nothing. (With the word nonisolated in front, as above, the
/// compiler refuses the parameter; it is that all the same, because the protocol is Sendable.)
struct FinishVoiceIntent: LiveActivityIntent {
    static let title = LocalizedStringResource("说完了，发送", table: "Controls")
    static let isDiscoverable = false
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(title: LocalizedStringResource("语音提问", table: "Controls")) var session: String

    init() {}
    init(session: String) { self.session = session }

    @MainActor func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        KeyVoice.shared.finish(session)
        #endif
        return .result()
    }
}

/// ✕ on the card.
struct CancelVoiceIntent: LiveActivityIntent {
    static let title = LocalizedStringResource("不要这段录音", table: "Controls")
    static let isDiscoverable = false
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(title: LocalizedStringResource("语音提问", table: "Controls")) var session: String

    init() {}
    init(session: String) { self.session = session }

    @MainActor func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        KeyVoice.shared.cancel(session)
        #endif
        return .result()
    }
}
