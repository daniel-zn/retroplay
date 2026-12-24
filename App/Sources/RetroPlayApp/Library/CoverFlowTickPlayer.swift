// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import Foundation
import os
import RetroPlayCore

/// Strictly confined to `CoverFlowTickPlayer.queue`.
protocol CoverFlowTickWorker: AnyObject, Sendable {
    func warmUp(isCurrent: () -> Bool)
    func play(rate: Float, isCurrent: () -> Bool)
    func stop()
}

/// Low-latency native audio player for Cover Flow's scroll tick.
///
/// Preloads `CoverFlowTick.wav` once into an `AVAudioPCMBuffer` and plays it through a
/// lightweight `AVAudioEngine` (`AVAudioPlayerNode` -> `AVAudioUnitVarispeed` -> `mainMixerNode`)
/// using `.interrupts` so fast flicks never queue or stack into mush. All session and engine
/// work runs on a dedicated serial queue so starting audio never stalls a swipe frame.
///
/// Always configures `AVAudioSession` as `.ambient` (respecting the hardware silent switch
/// without ducking other audio), and stops immediately whenever a game opens so it never
/// competes with `AudioOutput`'s session configuration.
@MainActor
final class CoverFlowTickPlayer {
    nonisolated static let resourceName = "CoverFlowTick"
    nonisolated static let resourceExtension = "wav"
    private static let idleShutdownDelay: Duration = .seconds(2.5)

    private var gate = CoverFlow.TickGate()
    private var enabled = true
    private var inGame = false
    private var isAppActive = true

    private let queue = DispatchQueue(label: "retroplay.coverflow.tick", qos: .userInteractive)
    private let generation = OSAllocatedUnfairLock(initialState: 0)
    private let worker: any CoverFlowTickWorker
    private var idleStopTask: Task<Void, Never>?

    init(worker: any CoverFlowTickWorker = AudioWorker()) {
        self.worker = worker
    }

    /// Updates playback guards; synchronously drains the audio queue when opening a game so
    /// nothing can touch `AVAudioSession` after this returns and `AudioOutput` takes over.
    func updateState(enabled: Bool, inGame: Bool, active: Bool) {
        self.enabled = enabled
        self.inGame = inGame
        self.isAppActive = active
        if !canPlay {
            stopEngine(wait: inGame)
        }
    }

    /// Seeds the tracked cover index without ticking (launch, filter switch, or list reload).
    func reset(to index: Int?) {
        gate.reset(to: index)
    }

    /// Prepares the audio engine off the main thread as a swipe starts so the first tick is fast.
    func warmUp() {
        guard canPlay else { return }
        let gen = generation.withLock { $0 }
        let lock = generation
        let worker = self.worker
        queue.async {
            worker.warmUp { lock.withLock { $0 } == gen }
        }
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
    /// Pass `wait: true` when opening a game to drain any in-flight warm-up or tick synchronously.
    func stopEngine(wait: Bool = false) {
        idleStopTask?.cancel()
        idleStopTask = nil
        generation.withLock { $0 &+= 1 }
        let worker = self.worker
        if wait {
            queue.sync { worker.stop() }
        } else {
            queue.async { worker.stop() }
        }
    }

    // MARK: Private

    private var canPlay: Bool {
        enabled && !inGame && isAppActive
    }

    private func play(rate: Float) {
        guard canPlay else { return }
        let gen = generation.withLock { $0 }
        let lock = generation
        let worker = self.worker
        queue.async {
            worker.play(rate: rate) { lock.withLock { $0 } == gen }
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

/// Strictly confined to `CoverFlowTickPlayer.queue`.
private final class AudioWorker: CoverFlowTickWorker, @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?
    private var didAttemptLoad = false
    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var varispeed: AVAudioUnitVarispeed?

    func warmUp(isCurrent: () -> Bool) {
        _ = ensureRunning(isCurrent: isCurrent)
    }

    func play(rate: Float, isCurrent: () -> Bool) {
        guard let buffer = ensureRunning(isCurrent: isCurrent),
              isCurrent(),
              let playerNode, let varispeed else { return }
        varispeed.rate = rate
        playerNode.scheduleBuffer(buffer, at: nil, options: .interrupts, completionHandler: nil)
        if !playerNode.isPlaying {
            playerNode.play()
        }
    }

    func stop() {
        playerNode?.stop()
        engine?.stop()
    }

    private func loadBufferIfNeeded() -> AVAudioPCMBuffer? {
        if let buffer { return buffer }
        guard !didAttemptLoad else { return nil }
        didAttemptLoad = true
        guard let url = Bundle.main.url(
                forResource: CoverFlowTickPlayer.resourceName,
                withExtension: CoverFlowTickPlayer.resourceExtension
              ),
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

    private func ensureRunning(isCurrent: () -> Bool) -> AVAudioPCMBuffer? {
        guard isCurrent(), let buffer = loadBufferIfNeeded() else { return nil }
        if let engine, engine.isRunning {
            return buffer
        }
        guard isCurrent() else { return nil }
        configureAmbientSession()
        guard isCurrent() else { return nil }
        if engine == nil {
            buildGraph(format: buffer.format)
        }
        guard let engine, isCurrent() else { return nil }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            // Hardware route/sample-rate change can invalidate the graph; rebuild once.
            guard isCurrent() else { return nil }
            buildGraph(format: buffer.format)
            guard let rebuilt = self.engine, isCurrent() else { return nil }
            rebuilt.prepare()
            do {
                try rebuilt.start()
            } catch {
                return nil
            }
        }
        return buffer
    }
}
