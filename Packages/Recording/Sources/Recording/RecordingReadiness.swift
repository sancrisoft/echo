//
//  RecordingReadiness.swift
//  Recording
//
//  Whether a recording can start, and if not, why — as one value every surface
//  that can start one reads to disable its Record and say what it is waiting
//  for.
//
//  A product owner's decision (2026-10-02) that reverses a behavior v1
//  defended: "recording never waits for a model" (discovery §7). Recording now
//  waits for the transcription model, because a meeting captured with nothing
//  on disk to transcribe it is audio the user cannot read. The summary model
//  never gates: the welcome screen's "Record without notes" is a transcript
//  without a summary, and the notes follow once that model arrives.
//
//  One exception, approved by the product owner on 2026-12-02: a Mac that has
//  transcribed meetings before may record while the model is fetched
//  (`fetchingReplacement`). An update that changes the model deletes the old
//  one at launch, and without this a user with a meeting starting would wait
//  out a 630 MB download. What such a recording captures stays pending, and
//  is transcribed the moment the model lands. A first install still waits.
//
//  Its own vocabulary rather than `ParakeetModelState`: the surfaces that read
//  it sit above this package and below nothing that knows the model, and what
//  they need is the reason in the artboard's terms, not the model's internals.
//

import ModelDelivery
import Transcription

public enum RecordingReadiness: Equatable, Sendable {

    /// The transcription model is on disk.
    case ready

    /// Not on disk and not being fetched yet — before the launch fetch runs,
    /// or while it waits out a recording or a pass.
    case waitingToDownload

    /// Being fetched; the fraction is the model's own, clamped and forward
    /// only, never a guess.
    case downloading(Double)

    /// The fetch failed, with the reason it failed for. The user's Retry runs
    /// it again (`RecordingSession.retryTranscriptionModel()`).
    case downloadFailed(String)

    /// Not on disk and being fetched — the fraction, or nil while the fetch
    /// waits to start — on a Mac that has transcribed meetings before, so
    /// recording may start anyway (the exception in the header). The models
    /// panel draws it as the fetch it is; nothing else holds Record back.
    case fetchingReplacement(Double?)

    /// The model's files are on disk.
    public var isReady: Bool { self == .ready }

    /// Whether a recording may start: the model is on disk, or it is being
    /// fetched for a Mac that has transcribed before.
    public var allowsRecording: Bool {
        switch self {
        case .ready, .fetchingReplacement: return true
        case .waitingToDownload, .downloading, .downloadFailed: return false
        }
    }

    /// The fetch's whole percent while it runs, `nil` otherwise: from the one
    /// clamp, rounded down so it never claims 100 before the files are
    /// verified.
    public var downloadPercent: Int? {
        switch self {
        case .downloading(let fraction), .fetchingReplacement(let fraction?):
            return DownloadProgress(fraction: fraction).percent
        case .ready, .waitingToDownload, .downloadFailed, .fetchingReplacement(nil):
            return nil
        }
    }

    /// Why a recording cannot start, as every surface that offers one says it
    /// beside its held-back Record: the models artboard's row label and state
    /// ("Transcription · Waiting to download", "Transcription · 41%"), or the
    /// fetch's own reason. Approved by the product owner, 2026-10-02. `nil`
    /// once nothing is in the way.
    ///
    /// Here rather than with any one surface, because the island's faces, the
    /// menu and the window's title bar all say it, and one sentence said three
    /// ways is three sentences.
    public var waitingFor: String? {
        let state: String
        switch self {
        case .ready, .fetchingReplacement: return nil
        case .waitingToDownload: state = "Waiting to download"
        case .downloading:
            // Written the way the English interface writes it whatever the
            // Mac's region.
            state = "\(downloadPercent ?? 0)%"
        case .downloadFailed(let reason): state = reason
        }
        return "Transcription · \(state)"
    }

    /// The readiness the model's own state amounts to. `hasTranscribedBefore`
    /// is whether this Mac's library holds a meeting a model transcribed —
    /// what turns a fetch into a `fetchingReplacement`. A failed fetch gates
    /// either way: nothing is on its way.
    init(_ state: ParakeetModelState, hasTranscribedBefore: Bool = false) {
        switch state {
        case .ready: self = .ready
        case .absent: self = hasTranscribedBefore ? .fetchingReplacement(nil) : .waitingToDownload
        case .downloading(let fraction):
            self = hasTranscribedBefore ? .fetchingReplacement(fraction) : .downloading(fraction)
        case .failed(let reason): self = .downloadFailed(reason)
        }
    }
}

/// Why `RecordingSession.start` refused to begin.
public enum RecordingRefusal: Equatable, Sendable {
    /// The transcription model is not on disk; the readiness says why.
    case transcriptionModelNotReady(RecordingReadiness)
}
