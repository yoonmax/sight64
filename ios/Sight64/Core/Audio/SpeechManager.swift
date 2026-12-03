@preconcurrency import AVFoundation
import Foundation
import Observation

public struct SpeechSettings: Sendable, Codable, Hashable {
    public var isMuted = false
    /// 0...1, mapped onto AVSpeechUtterance's supported range.
    public var rate: Float = 0.52
    public var volume: Float = 1
    public var voiceIdentifier: String?
    /// Speak a recommendation automatically when it arrives.
    public var autoSpeak = true
    /// Append a short evaluation ("White is better by 1.2 pawns").
    public var includeEvaluation = false
    public init() {}
}

/// Speaks recommendations — and only current ones.
///
/// Every utterance is tagged with the position state it belongs to. Before
/// speaking and on every state change the manager asks `isCurrent`; an
/// utterance for an outdated position is never started and is cut off if it
/// is already playing.
@MainActor
@Observable
public final class SpeechManager: NSObject {
    public var settings = SpeechSettings()
    public private(set) var isSpeaking = false
    public private(set) var lastSpoken: Recommendation?
    /// Request → first audio callback, in milliseconds (measured).
    public private(set) var lastInitiationLatency: Double?
    public private(set) var suppressedCount = 0

    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private var currentUtteranceState: UInt64?
    @ObservationIgnored private var requestTime: TimeInterval?
    @ObservationIgnored public var isCurrent: (Recommendation) -> Bool = { _ in true }

    public override init() {
        super.init()
        synthesizer.delegate = self
    }

    public static var availableVoices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en") }
            .sorted { ($0.quality.rawValue, $0.name) > ($1.quality.rawValue, $1.name) }
    }

    /// Speaks a recommendation if it is current and not already announced.
    /// `force` is used by "Repeat".
    public func announce(_ rec: Recommendation, force: Bool = false) {
        guard !settings.isMuted else { return }
        guard isCurrent(rec) else {
            suppressedCount += 1
            return
        }
        if !force, lastSpoken?.id == rec.id { return }  // no duplicate announcements
        var text = rec.spoken + "."
        if settings.includeEvaluation, let score = rec.score { text += " \(score.spokenDescription)." }
        speak(text, stateID: rec.stateID)
        lastSpoken = rec
    }

    /// Short status phrases ("Board not found") for eyes-free use.
    public func say(_ text: String) {
        guard !settings.isMuted else { return }
        speak(text, stateID: nil)
    }

    /// Call when the verified position changes: cuts off stale speech.
    public func positionChanged(to stateID: UInt64?) {
        if let playing = currentUtteranceState, playing != stateID {
            synthesizer.stopSpeaking(at: .immediate)
            suppressedCount += 1
        }
    }

    public func stop() { synthesizer.stopSpeaking(at: .immediate) }

    private func speak(_ text: String, stateID: UInt64?) {
        synthesizer.stopSpeaking(at: .immediate)
        let u = AVSpeechUtterance(string: text)
        let range = AVSpeechUtteranceMaximumSpeechRate - AVSpeechUtteranceMinimumSpeechRate
        u.rate = AVSpeechUtteranceMinimumSpeechRate + range * settings.rate
        u.volume = settings.volume
        u.prefersAssistiveTechnologySettings = true
        if let id = settings.voiceIdentifier, let voice = AVSpeechSynthesisVoice(identifier: id) {
            u.voice = voice
        } else {
            u.voice = AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
        }
        currentUtteranceState = stateID
        requestTime = ProcessInfo.processInfo.systemUptime
        AudioRouteManager.shared.prepareForSpeech()
        synthesizer.speak(u)
    }
}

extension SpeechManager: AVSpeechSynthesizerDelegate {
    nonisolated public func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let now = ProcessInfo.processInfo.systemUptime
        Task { @MainActor in
            self.isSpeaking = true
            if let t = self.requestTime { self.lastInitiationLatency = (now - t) * 1000 }
        }
    }

    nonisolated public func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.isSpeaking = false
            self.currentUtteranceState = nil
        }
    }

    nonisolated public func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.isSpeaking = false
            self.currentUtteranceState = nil
        }
    }
}
