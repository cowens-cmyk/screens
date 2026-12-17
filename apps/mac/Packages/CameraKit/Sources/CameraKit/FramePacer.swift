import Foundation

/// Evens out a camera's pictures. They are taken at a steady rate but come
/// over the network in bunches: a key frame is big and arrives late, then
/// the next ones hurry after it. Each picture is held just long enough to
/// go up at the pace it was taken, so a slow pan doesn't stutter.
struct FramePacer<Frame> {
    /// The most a picture is ever held: the feed stays close to live.
    static var longestHold: Double { 0.1 }
    /// How many pictures back it looks to learn how late they run (10 s).
    static var memory: Int { 300 }

    private var queue: [(due: Double, frame: Frame)] = []
    private var current: Frame?
    /// When each recent picture came, less when it was taken.
    private var offsets: [Double] = []
    private var taken = 0.0
    private var lastStamp: UInt32?

    /// `stamp` is the camera's own clock, 90,000 to the second.
    mutating func add(_ frame: Frame, stamp: UInt32, at now: Double) {
        if let lastStamp {
            let step = Double(Int32(bitPattern: stamp &- lastStamp)) / 90_000
            if step < 0 || step > 2 {
                // Its clock was set anew.
                offsets = []
                queue = []
            }
            taken += step
        }
        lastStamp = stamp
        offsets.append(now - taken)
        if offsets.count > Self.memory { offsets.removeFirst(offsets.count - Self.memory) }
        let soonest = offsets.min() ?? 0
        let hold = min((offsets.max() ?? 0) - soonest, Self.longestHold)
        let due = max(taken + soonest + hold, queue.last?.due ?? -.infinity)
        queue.append((due, frame))
        // Nobody is looking: keep the newest few, not a pile.
        if queue.count > 8 { current = queue.removeFirst().frame }
    }

    mutating func frame(at now: Double) -> Frame? {
        while let next = queue.first, next.due <= now {
            current = next.frame
            queue.removeFirst()
        }
        return current ?? queue.first?.frame
    }
}
