// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import os
import XCTest
@testable import RetroPlayApp

final class CoverFlowTickAssetTests: XCTestCase {
    /// The bundled CoverFlowTick.wav decodes cleanly to a short, subtle, click-free PCM buffer.
    func testBundledTickWavLoadsWithValidEnvelopeAndSubtleLevel() throws {
        let url = try XCTUnwrap(
            Bundle.main.url(forResource: "CoverFlowTick", withExtension: "wav"),
            "CoverFlowTick.wav missing from RetroPlay app bundle"
        )
        let file = try AVAudioFile(forReading: url)
        let frameCount = AVAudioFrameCount(file.length)
        XCTAssertGreaterThan(frameCount, 0)

        let duration = Double(frameCount) / file.processingFormat.sampleRate
        XCTAssertGreaterThanOrEqual(duration, 0.012, "tick too short to read as a pitched blip")
        XCTAssertLessThanOrEqual(duration, 0.040, "tick too long; risks smearing during fast flicks")

        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frameCount))
        try file.read(into: buffer)
        let channel = try XCTUnwrap(buffer.floatChannelData?[0])
        let samples = UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))

        var peak: Float = 0
        for sample in samples {
            let magnitude = abs(sample)
            if magnitude > peak { peak = magnitude }
        }
        // Subtle peak (~-14 dBFS = 0.20): audible without being loud or harsh.
        XCTAssertGreaterThan(peak, 0.05, "tick audio is unexpectedly silent")
        XCTAssertLessThanOrEqual(peak, 0.32, "tick audio peak is louder than -10 dBFS")

        // Raised-cosine edges keep the waveform click-free at both ends.
        XCTAssertEqual(samples.first ?? 1, 0, accuracy: 0.001)
        XCTAssertEqual(samples.last ?? 1, 0, accuracy: 0.001)
    }

    /// Opening a game waits for an in-flight warm-up so nothing touches the session after updateState returns.
    @MainActor
    func testOpeningGameDrainsInFlightWarmUpBeforeReturning() {
        assertDrainsInFlightWarmUp { $0.updateState(enabled: true, inGame: true, active: true) }
    }

    /// Launching from search calls `stopEngine(wait: true)` directly before `playGame` is set.
    @MainActor
    func testStopEngineWaitDrainsInFlightWarmUpBeforeGameOpens() {
        assertDrainsInFlightWarmUp { $0.stopEngine(wait: true) }
    }

    @MainActor
    private func assertDrainsInFlightWarmUp(stop: (CoverFlowTickPlayer) -> Void) {
        final class SlowSessionWorker: CoverFlowTickWorker, @unchecked Sendable {
            let enteredWarmUp = DispatchSemaphore(value: 0)
            let state = OSAllocatedUnfairLock(initialState: (returned: false, touchedAfterReturn: false, stopped: false))

            func warmUp(isCurrent: () -> Bool) {
                guard isCurrent() else { return }
                enteredWarmUp.signal()
                // Simulate AVAudioSession.setCategory / engine.start() after the isCurrent() check.
                Thread.sleep(forTimeInterval: 0.12)
                state.withLock {
                    if $0.returned { $0.touchedAfterReturn = true }
                }
            }

            func play(rate: Float, isCurrent: () -> Bool) {}

            func stop() {
                state.withLock { $0.stopped = true }
            }
        }

        let worker = SlowSessionWorker()
        let player = CoverFlowTickPlayer(worker: worker)
        player.warmUp()
        XCTAssertEqual(worker.enteredWarmUp.wait(timeout: .now() + 2), .success, "warmUp did not start")

        stop(player)
        worker.state.withLock { $0.returned = true }

        // Give an un-drained async warm-up time to finish and touch the session after return.
        Thread.sleep(forTimeInterval: 0.25)
        let result = worker.state.withLock { $0 }
        XCTAssertTrue(result.stopped, "worker.stop() must complete when opening a game")
        XCTAssertFalse(result.touchedAfterReturn, "warmUp touched the audio session after stopping returned")
    }
}
