// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import Foundation
import RetroPlayCore

/// Low-latency native audio player for Cover Flow's scroll tick.
///
/// Preloads `CoverFlowTick.wav` once into an `AVAudioPCMBuffer` and plays it through a
/// lightweight `AVAudioEngine` (`AVAudioPlayerNode` -> `AVAudioUnitVarispeed` -> `mainMixerNode`)
/// using `.interrupts` so fast flicks never queue or stack into mush.
///
/// Always configures `AVAudioSession` as `.ambient` with `[.mixWithOthers]` (respecting the
/// hardware silent switch without ducking other audio), and stops immediately whenever a game
/// opens so it never competes with `AudioOutput`'s session configuration.
@MainActor
final class CoverFlowTickPlayer {
    static let resourceName = "CoverFlowTick"
    static let resourceExtension = "wav"
    private static let idleShutdownDelay: Duration = .seconds(2.5)

    private var gate = CoverFlow.TickGate()
    private var enabled = true
    private var inGame = false
    private var isAppActive = true

    private var buffer: AVAudioPCMBuffer?
    private var didAttemptLoad = false
    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var varispeed: AVAudioUnitVarispeed?
    private var idleStopTask: Task<Void, Never>?

    /// Updates playback guards; immediately stops the audio engine when muted, in game, or inactive.
    func updateState(enabled: Bool, inGame: Bool, active: Bool) {
        self.enabled = enabled
        self.inGame = inGame
        self.isAppActive = active
        if !canPlay {
            stopEngine()
        }
    }

    /// Seeds the tracked cover index without ticking (launch, filter switch, or list reload).
    func reset(to index: Int?) {
        gate.reset(to: index)
    }

    /// Prepares the audio engine as a swipe starts so the very first tick has minimal latency.
    func warmUp() {
        guard canPlay, ensureRunning() else { return }
        scheduleIdleShutdown()
    }

    /// Advances the tick gate to `index` and plays a tick if allowed.
    /// Returns `true` if a tick was scheduled.
    @discardableResult
    func indexChanged(to index: Int) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        guard let event = gate.advance(to: index, at: now, enabled: enabled && isAppActive, inGame: inGame) else {
            return false
        }
        play(rate: event.rate)
        return true
    }

    /// Stops the engine without deactivating `AVAudioSession` (so `AudioOutput` can claim it cleanly).
    func stopEngine() {
        idleStopTask?.cancel()
        idleStopTask = nil
        playerNode?.stop()
        engine?.stop()
    }

    // MARK: Private

    private var canPlay: Bool {
        enabled && !inGame && isAppActive
    }

    private func loadBufferIfNeeded() -> AVAudioPCMBuffer? {
        if let buffer { return buffer }
        guard !didAttemptLoad else { return nil }
        didAttemptLoad = true
        guard let url = Bundle.main.url(forResource: Self.resourceName, withExtension: Self.resourceExtension),
              let file = try? AVAudioFile(forReading: url),
              let pcm = AVAudioPCMBuffer(
                pcmFormat: file.processingFormat,
                frameCapacity: AVAudioFrameCount(file.length)
              )
        else {
            return nil
        }
        do {
            try file.read(into: pcm)
            self.buffer = pcm
            return pcm
        } catch {
            return nil
        }
    }

    private func configureAmbientSession() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        if session.category != .ambient || session.categoryOptions.contains(.duckOthers) {
            try? session.setCategory(.ambient, mode: .default, options: [])
        }
        try? session.setActive(true)
        #endif
    }

    private func buildGraph(format: AVAudioFormat) {
        tearDownGraph()
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let speed = AVAudioUnitVarispeed()
        engine.attach(player)
        engine.attach(speed)
        engine.connect(player, to: speed, format: format)
        engine.connect(speed, to: engine.mainMixerNode, format: format)
        self.engine = engine
        self.playerNode = player
        self.varispeed = speed
    }

    private func tearDownGraph() {
        playerNode?.stop()
        engine?.stop()
        if let playerNode { engine?.detach(playerNode) }
        if let varispeed { engine?.detach(varispeed) }
        self.playerNode = nil
        self.varispeed = nil
        self.engine = nil
    }

    @discardableResult
    private func ensureRunning() -> Bool {
        guard canPlay, let buffer = loadBufferIfNeeded() else { return false }
        if let engine, engine.isRunning {
            return true
        }
        configureAmbientSession()
        if engine == nil {
            buildGraph(format: buffer.format)
        }
        guard let engine else { return false }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            // Hardware route/sample-rate change can invalidate the graph; rebuild once.
            buildGraph(format: buffer.format)
            guard let rebuilt = self.engine else { return false }
            rebuilt.prepare()
            do {
                try rebuilt.start()
            } catch {
                return false
            }
        }
        return true
    }

    private func play(rate: Float) {
        guard let buffer = loadBufferIfNeeded(), ensureRunning(),
              let playerNode, let varispeed else { return }
        varispeed.rate = rate
        playerNode.scheduleBuffer(buffer, at: nil, options: .interrupts, completionHandler: nil)
        if !playerNode.isPlaying {
            playerNode.play()
        }
        scheduleIdleShutdown()
    }

    private func scheduleIdleShutdown() {
        idleStopTask?.cancel()
        idleStopTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.idleShutdownDelay)
            guard !Task.isCancelled else { return }
            self?.stopEngine()
        }
    }
}
