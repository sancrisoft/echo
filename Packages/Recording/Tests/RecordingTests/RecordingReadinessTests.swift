//
//  RecordingReadinessTests.swift
//  RecordingTests
//
//  A recording waits for the transcription model — the product owner's
//  decision of 2026-10-02, reversing v1's "recording never waits for a model"
//  (discovery §7). The one door is `start`, which refuses with the reason; the
//  surfaces read `readiness`, which repeats what the model announces. The
//  summary model never gates.
//

import Audio
import EchoCore
import Foundation
import Synchronization
import Testing
import Transcription

@testable import Recording

@Suite("RecordingSession — waiting for the transcription model")
@MainActor
struct RecordingReadinessTests {

    struct Unreachable: Error {}

    /// Whether the fake model's files are on disk.
    final class Disk: Sendable {
        let holdsModel = Mutex(false)
    }

    /// A model with nothing on disk, whose fetch the test controls.
    private func absentModel(fetch: @escaping @Sendable () throws -> Void = {}) -> ParakeetModel {
        let disk = Disk()
        return ParakeetModel(
            modelsRoot: FileManager.default.temporaryDirectory.appending(path: "never-written-\(UUID().uuidString)"),
            modelsPresent: { disk.holdsModel.withLock { $0 } },
            downloader: { _ in
                try fetch()
                disk.holdsModel.withLock { $0 = true }
            })
    }

    @Test func withTheModelMissingStartRecordsNothingAndSaysWhy() async throws {
        let model = absentModel()
        try await withSession(transcriptionModel: model) { harness in
            let refusal = await harness.session.start()
            #expect(refusal == .transcriptionModelNotReady(.waitingToDownload))
            #expect(harness.session.phase == .idle)
            // Nothing was built, armed or asked: not even the permission
            // dialogs, which a recording that cannot start has no business
            // raising.
            #expect(harness.rig.microphones.isEmpty)
            #expect(harness.rig.systemCaptures.isEmpty)
            #expect(harness.rig.permissionPrimeCount == 0)
            #expect(harness.meetingFolders().isEmpty)
        }
    }

    @Test func withTheModelOnDiskStartRecordsAndRefusesNothing() async throws {
        try await withSession { harness in
            let refusal = await harness.session.start()
            #expect(refusal == nil)
            #expect(harness.session.phase.isRecording)
            await harness.session.stop()
        }
    }

    @Test func theGateIsTheDiskNotTheReading() async throws {
        // `readiness` reads as waiting until the launch has started following
        // the model; the door asks the model itself, so a reading that lags
        // never holds a start back.
        try await withSession { harness in
            #expect(harness.session.readiness == .waitingToDownload)
            #expect(await harness.session.start() == nil)
            await harness.session.stop()
        }
    }

    @Test func readinessFollowsTheModelOnceTheLaunchFetchesIt() async throws {
        let model = absentModel()
        try await withSession(transcriptionModel: model) { harness in
            await harness.session.prepareModels()
            await waitUntil("the model to read as ready") { harness.session.readiness == .ready }
            #expect(await harness.session.start() == nil)
            await harness.session.stop()
        }
    }

    @Test func aFailedFetchIsTheReasonAndRetryRunsItAgain() async throws {
        let attempts = Mutex(0)
        let model = absentModel(fetch: {
            let attempt = attempts.withLock { count -> Int in
                count += 1
                return count
            }
            if attempt == 1 { throw Unreachable() }
        })
        try await withSession(transcriptionModel: model) { harness in
            await harness.session.prepareModels()
            await waitUntil("the failure to reach readiness") {
                if case .downloadFailed = harness.session.readiness { return true }
                return false
            }
            guard case .transcriptionModelNotReady(.downloadFailed) = await harness.session.start() else {
                Issue.record("a failed fetch did not refuse with its reason")
                return
            }

            harness.session.retryTranscriptionModel()
            await waitUntil("the retry to make the model ready") { harness.session.readiness == .ready }
            #expect(attempts.withLock { $0 } == 2)
        }
    }

    @Test(
        "the model's states read as the artboard's",
        arguments: [
            (ParakeetModelState.absent, RecordingReadiness.waitingToDownload),
            (.downloading(0.41), .downloading(0.41)),
            (.failed("no network"), .downloadFailed("no network")),
            (.ready, .ready),
        ])
    func statesMap(state: ParakeetModelState, expected: RecordingReadiness) {
        #expect(RecordingReadiness(state) == expected)
        #expect(RecordingReadiness(state).isReady == (state == .ready))
    }

    @Test(
        "why, in the models artboard's words",
        arguments: [
            (RecordingReadiness.ready, nil),
            (.waitingToDownload, "Transcription · Waiting to download"),
            (.downloading(0.414), "Transcription · 41%"),
            (.downloading(1.2), "Transcription · 100%"),
            (.downloadFailed("No network."), "Transcription · No network."),
        ] as [(RecordingReadiness, String?)])
    func whyInWords(readiness: RecordingReadiness, expected: String?) {
        #expect(readiness.waitingFor == expected)
    }

    // MARK: - Recording while the model is fetched (2026-12-02)

    /// Holds a download until the test opens it, without a clock: what lets a
    /// test act while the model is still on its way.
    final class DownloadGate: Sendable {
        private let state = Mutex<(isOpen: Bool, waiters: [CheckedContinuation<Void, Never>])>((false, []))

        func wait() async {
            await withCheckedContinuation { continuation in
                let open = state.withLock { state -> Bool in
                    if state.isOpen { return true }
                    state.waiters.append(continuation)
                    return false
                }
                if open { continuation.resume() }
            }
        }

        func open() {
            let waiting = state.withLock { state -> [CheckedContinuation<Void, Never>] in
                state.isOpen = true
                defer { state.waiters = [] }
                return state.waiters
            }
            for continuation in waiting { continuation.resume() }
        }
    }

    /// A model with nothing on disk whose download waits for `gate`.
    private func modelFetchedThrough(_ gate: DownloadGate) -> ParakeetModel {
        let disk = Disk()
        return ParakeetModel(
            modelsRoot: FileManager.default.temporaryDirectory.appending(path: "never-written-\(UUID().uuidString)"),
            modelsPresent: { disk.holdsModel.withLock { $0 } },
            downloader: { _ in
                await gate.wait()
                disk.holdsModel.withLock { $0 = true }
            })
    }

    @Test func aMacThatHasTranscribedBeforeRecordsWhileTheModelIsFetched() async throws {
        let gate = DownloadGate()
        let final = [TranscriptSegment(channel: .microphone, speaker: .me, text: "after", start: 0, end: 1)]
        let pass = ScriptedPass([.modelUnavailable, .segments(final)])
        try await withSession(pass: pass, transcriptionModel: modelFetchedThrough(gate)) { harness in
            pass.releaseAll()
            harness.settings.setAutoGenerateSummaries(enabled: false)
            let earlier = try await plantTranscribedMeeting(in: harness, minutesAgo: 60, text: "before")

            // The launch: the old model is gone and the new one is on its way.
            let launch = Task { await harness.session.prepareModels() }
            await waitUntil("the fetch to be under way") {
                if case .fetchingReplacement = harness.session.readiness { return true }
                return false
            }
            #expect(harness.session.readiness.waitingFor == nil)
            #expect(harness.session.readiness.allowsRecording)

            // Recording starts anyway, and its pass waits for the model.
            #expect(await harness.session.start() == nil)
            try await harness.captureAudibleAudio()
            await harness.session.stop()
            await waitUntil("the stop pass to find no model") { pass.calls == 1 }
            await settle()
            let meeting = try #require(harness.library.metas.first { $0.id != earlier })
            #expect(harness.library.meta(for: meeting.id)?.transcriptProvenance == nil)
            #expect(harness.session.terminalFailureMeetingIDs.isEmpty)
            #expect(await harness.store.isPendingFinalization(meeting.id))

            // The model lands, and the meeting is transcribed without a Retry.
            gate.open()
            await waitUntil("the parked meeting to be transcribed") {
                harness.library.meta(for: meeting.id)?.transcriptProvenance?.source == .finalPass
            }
            #expect(pass.calls == 2)
            await launch.value
        }
    }

    @Test func aFirstInstallStillWaitsForTheModel() async throws {
        let gate = DownloadGate()
        try await withSession(transcriptionModel: modelFetchedThrough(gate)) { harness in
            let launch = Task { await harness.session.prepareModels() }
            await waitUntil("the fetch to be under way") {
                if case .downloading = harness.session.readiness { return true }
                return false
            }
            guard case .transcriptionModelNotReady(.downloading) = await harness.session.start() else {
                Issue.record("a first install started recording before the model was on disk")
                return
            }
            #expect(harness.rig.microphones.isEmpty)
            gate.open()
            await launch.value
        }
    }

    @Test(
        "on a Mac that has transcribed before, a fetch does not hold recording back",
        arguments: [
            (ParakeetModelState.absent, RecordingReadiness.fetchingReplacement(nil)),
            (.downloading(0.41), .fetchingReplacement(0.41)),
            (.failed("no network"), .downloadFailed("no network")),
            (.ready, .ready),
        ])
    func statesMapForAReturningMac(state: ParakeetModelState, expected: RecordingReadiness) {
        let readiness = RecordingReadiness(state, hasTranscribedBefore: true)
        #expect(readiness == expected)
        #expect(readiness.allowsRecording == (readiness.waitingFor == nil))
    }

    @Test func aReplacementFetchStillReportsItsProgress() {
        #expect(RecordingReadiness.fetchingReplacement(0.414).downloadPercent == 41)
        #expect(RecordingReadiness.fetchingReplacement(nil).downloadPercent == nil)
        #expect(!RecordingReadiness.fetchingReplacement(0.5).isReady)
        #expect(!RecordingReadiness.downloading(0.5).allowsRecording)
    }
}
