@preconcurrency import AVFoundation
import AppKit
@preconcurrency import Speech

enum VoiceAssistantIntent: Equatable {
    case open(String)
    case search(String)
    case playPause
    case volume(Int)
    case mute
    case home
}

enum VoiceCommandParser {
    static func parse(_ utterance: String) -> VoiceAssistantIntent? {
        let text = normalized(utterance)
        guard !text.isEmpty else { return nil }

        if ["pause", "reprends", "lecture", "play", "resume", "play pause"].contains(text) {
            return .playPause
        }
        if ["mute", "coupe le son", "coupe le volume", "silence"].contains(text) {
            return .mute
        }
        if ["accueil", "retour accueil", "retour a l'accueil", "home"].contains(text) { return .home }
        if ["monte le son", "augmente le volume", "volume plus", "volume up"].contains(text) {
            return .volume(6)
        }
        if ["baisse le son", "baisse le volume", "volume moins", "volume down"].contains(text) {
            return .volume(-6)
        }

        for prefix in ["recherche ", "chercher ", "search ", "find "] {
            if text.hasPrefix(prefix) {
                let query = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                return query.isEmpty ? nil : .search(query)
            }
        }
        for prefix in ["ouvre ", "ouvrir ", "lance ", "open ", "launch "] {
            if text.hasPrefix(prefix) {
                let app = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                return app.isEmpty ? nil : .open(app)
            }
        }
        return nil
    }

    static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "’", with: "'")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr_FR"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
    }
}

@MainActor
final class LocalVoiceAssistant {
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var timeout: Task<Void, Never>?
    private var generation = UUID()

    func start(onStatus: @escaping @MainActor @Sendable (String, Bool) -> Void,
               onTranscript: @escaping @MainActor @Sendable (String) -> Void) {
        stop()
        let token = UUID()
        generation = token
        onStatus(String(localized: "Checking voice permissions…"), true)
        Task { @MainActor [weak self] in
            guard let self, await speechAuthorization() == .authorized else {
                guard self?.generation == token else { return }
                onStatus(String(localized: "Allow speech recognition in System Settings to use voice commands."), false)
                return
            }
            guard self.generation == token else { return }
            guard await microphoneAuthorized() else {
                onStatus(String(localized: "Allow microphone access in System Settings to use voice commands."), false)
                return
            }
            guard self.generation == token else { return }
            guard let recognizer = SFSpeechRecognizer(locale: Locale.current),
                  recognizer.supportsOnDeviceRecognition else {
                onStatus(String(localized: "On-device speech recognition is unavailable for this language."), false)
                return
            }

            let engine = AVAudioEngine()
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.channelCount > 0 else {
                onStatus(String(localized: "No microphone input is available."), false)
                return
            }
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = false
            request.requiresOnDeviceRecognition = true
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                request.append(buffer)
            }
            self.engine = engine
            self.request = request
            do {
                try engine.start()
            } catch {
                self.stopCapture()
                onStatus(String(localized: "Could not start voice input: \(error.localizedDescription)"), false)
                return
            }

            onStatus(String(localized: "Listening…"), true)
            self.task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                if let result, result.isFinal {
                    let text = result.bestTranscription.formattedString
                    Task { @MainActor [weak self] in
                        guard let self, self.generation == token else { return }
                        self.generation = UUID()
                        self.stopCapture()
                        onStatus(String(localized: "Heard: \(text)"), false)
                        onTranscript(text)
                    }
                } else if let error {
                    Task { @MainActor [weak self] in
                        guard let self, self.generation == token else { return }
                        self.generation = UUID()
                        self.stopCapture()
                        onStatus(String(localized: "Voice recognition failed: \(error.localizedDescription)"), false)
                    }
                }
            }
            self.timeout = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(20))
                guard let self, self.generation == token else { return }
                self.generation = UUID()
                self.stopCapture()
                onStatus(String(localized: "Voice input timed out. Try again."), false)
            }
        }
    }

    func stop() {
        generation = UUID()
        stopCapture()
    }

    private func stopCapture() {
        timeout?.cancel()
        timeout = nil
        task?.cancel()
        task = nil
        request?.endAudio()
        request = nil
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            self.engine = nil
        }
    }

    private func speechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }

    private func microphoneAuthorized() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: true
        case .notDetermined:
            await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { continuation.resume(returning: $0) }
            }
        default: false
        }
    }
}

extension TVController {
    func toggleVoiceAssistant() {
        guard !voiceAssistantListening else {
            localVoiceAssistant.stop()
            voiceAssistantListening = false
            showToast(String(localized: "Voice input stopped."))
            return
        }
        voiceAssistantListening = true
        localVoiceAssistant.start { [weak self] message, listening in
            guard let self else { return }
            self.voiceAssistantListening = listening
            self.showToast(message)
        } onTranscript: { [weak self] transcript in
            self?.handleVoiceCommand(transcript)
        }
    }

    private func handleVoiceCommand(_ transcript: String) {
        guard let intent = VoiceCommandParser.parse(transcript) else {
            showToast(String(localized: "Try: open an app, search apps, change volume, or go home."))
            return
        }
        switch intent {
        case .open(let target):
            let name = VoiceCommandParser.normalized(target)
            guard let service = services.first(where: {
                VoiceCommandParser.normalized($0.name) == name || VoiceCommandParser.normalized($0.id) == name
            }) else {
                showToast(String(localized: "No app named \(target) is on the Home screen."))
                return
            }
            open(service)
        case .search(let query):
            if mode != .launcher || movies != nil { goHome() }
            sheets.closeDismissible()
            homeSearch = HomeSearch(query: query)
        case .playPause:
            handle(.playPause)
        case .volume(let delta):
            handle(.volume(delta))
        case .mute:
            handle(.mute)
        case .home:
            goHome()
        }
    }
}
