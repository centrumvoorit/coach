import FluidAudio
import Foundation

/// The language of the *meetings* being coached — transcription, signal
/// heuristics, nudges, and LLM output. Deliberately separate from the app's
/// UI language: a Dutch consultant may run Dutch meetings in an English UI.
enum MeetingLanguage: String, CaseIterable, Codable {
    case en, nl

    /// Fresh installs follow the Mac's language; everyone else can flip the
    /// Settings picker.
    static var systemDefault: MeetingLanguage {
        Locale.current.language.languageCode?.identifier == "nl" ? .nl : .en
    }

    /// Source of truth: the Settings choice, else the system language.
    static var stored: MeetingLanguage {
        UserDefaults.standard.string(forKey: "meetingLanguage")
            .flatMap(MeetingLanguage.init(rawValue:)) ?? .systemDefault
    }

    /// Per-session snapshot, re-read from `stored` at every session start —
    /// flipping the setting mid-call must not change engines underneath a
    /// running pipeline. Written on the main actor before any capture thread
    /// exists; reads happen during session setup only.
    nonisolated(unsafe) static var active: MeetingLanguage = .stored

    /// Which Parakeet model serves this language. English stays on v2 on
    /// purpose: FluidAudio's own guidance (and our 2026-06 benchmark in
    /// ParakeetTranscriber.swift) has v2 ahead of the multilingual v3 on
    /// long-form English. Dutch needs v3 — v2 is English-only.
    var asrVersion: AsrModelVersion { self == .nl ? .v3 : .v2 }

    /// Locale for the SFSpeechRecognizer fallback engine.
    var sfLocaleIdentifier: String { self == .nl ? "nl-NL" : "en-US" }

    /// Picker label, shown in its own language by convention.
    var displayName: String { self == .nl ? "Nederlands" : "English" }
}
