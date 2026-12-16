// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import XCTest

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
}
