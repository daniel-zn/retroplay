// SPDX-License-Identifier: GPL-3.0-or-later
#if DEBUG
import Darwin
import SwiftUI
import UIKit
import RetroPlayCore

/// Debug builds only: how much the library does while it moves, for UI tests to compare (a
/// pull down in the grid and in Cover Flow). Frames that came late (the main thread busy past a
/// refresh), and how often the library's views were evaluated again. Shown to the tests as the
/// value of the `library.work` element, read every quarter second.
@MainActor
enum LibraryWorkProbe {
    static var library = 0
    static var coverFlow = 0
    static var carousel = 0
    static var coverBoxes = 0
    /// Covers read from disk (and decoded) by the cover cache.
    static var coverReads = 0
    /// Covers read ahead of time off the main thread (`CoverArtImageCache.prefetch`).
    static var coverPrefetches = 0

    /// Process physical memory footprint in megabytes.
    static var footprintMB: Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }
        guard result == KERN_SUCCESS else { return -1 }
        return Int(info.phys_footprint / (1024 * 1024))
    }

    static var summary: String {
        "frames=\(FramePacer.shared.frames) late=\(FramePacer.shared.late) library=\(library) "
            + "coverFlow=\(coverFlow) carousel=\(carousel) coverBoxes=\(coverBoxes) coverReads=\(coverReads) coverPrefetches=\(coverPrefetches) "
            + "memMB=\(footprintMB) "
            + "lostMS=\(Int(FramePacer.shared.lost * 1000)) \(Perf.summary)"
    }

    /// Counts the display's frames, and those that came more than half a refresh late.
    @MainActor
    final class FramePacer: NSObject {
        static let shared = FramePacer()
        private(set) var frames = 0
        private(set) var late = 0
        /// Seconds the late frames came later than due, in all.
        private(set) var lost: CFTimeInterval = 0
        private var link: CADisplayLink?
        private var last: CFTimeInterval = 0

        func start() {
            guard link == nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        @objc private func tick(_ link: CADisplayLink) {
            defer { last = link.timestamp }
            guard last > 0 else {
                // The first frame drawn with the library on screen: the launch time.
                if let start = Perf.processStart {
                    Perf.record("Launch", wallNS: UInt64(max(0, Date().timeIntervalSince(start)) * 1e9), cpuNS: 0)
                }
                return
            }
            frames += 1
            let gap = link.timestamp - last
            if gap > link.duration * 1.5 {
                late += 1
                lost += gap - link.duration
            }
        }
    }
}

extension View {
    /// The probe's numbers on an invisible element (`library.work`).
    func libraryWorkProbe() -> some View {
        overlay(alignment: .topLeading) {
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                Text(".")
                    .font(.system(size: 2))
                    .opacity(0.02)
                    .accessibilityIdentifier("library.work")
                    .accessibilityValue(LibraryWorkProbe.summary)
            }
            .allowsHitTesting(false)
            .onAppear { LibraryWorkProbe.FramePacer.shared.start() }
        }
    }
}
#endif
