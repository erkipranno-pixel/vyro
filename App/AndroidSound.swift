// Plays the sound an Android phone sends: plain 16-bit stereo at 48 kHz.
import AudioToolbox
import Foundation

/// Feeds the Mac's current output device, keeping the delay short.
nonisolated final class AndroidSound: @unchecked Sendable {
    private static let millisecond = 48 * 4  // Bytes.
    /// Waiting sound beyond this is skipped: the phone's clock runs a little faster than the Mac's,
    /// or the connection stalled and then caught up.
    private let most = 300 * millisecond
    /// Silence added when nothing is waiting, so small delays on the way aren't heard as clicks.
    /// It grows when sound runs out and slowly shrinks again, to suit the connection.
    private var cushion: Int
    private let smallest: Int
    private var calm = 0  // Seconds without running out.

    private let lock = NSLock()
    private var queue: AudioQueueRef?
    private var waiting = 0  // Bytes given to macOS and not played yet.
    private var leastWaiting = Int.max, pieces = 0
    private var gaps = 0, skipped = 0, loudest = 0, received = 0
    private let debug = ProcessInfo.processInfo.environment["VYRO_DEBUG"] != nil

    /// Wi-Fi is less even than a cable, so it gets more time to spare.
    init?(muted: Bool, wireless: Bool = false) {
        smallest = (wireless ? 100 : 40) * Self.millisecond
        cushion = smallest
        var format = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2,
            mBitsPerChannel: 16, mReserved: 0)
        let played = DispatchQueue(label: "VYRO.android.sound", qos: .userInteractive)
        let status = AudioQueueNewOutputWithDispatchQueue(&queue, &format, 0, played) { [weak self] queue, buffer in
            let size = Int(buffer.pointee.mAudioDataByteSize)
            AudioQueueFreeBuffer(queue, buffer)
            if let self { self.lock.withLock { self.waiting -= size } }
        }
        guard status == noErr, let queue else { return nil }
        setMuted(muted)
        guard AudioQueueStart(queue, nil) == noErr else { return nil }  // deinit cleans up.
    }

    deinit { if let queue { AudioQueueDispose(queue, true) } }

    func setMuted(_ muted: Bool) {
        if let queue { AudioQueueSetParameter(queue, kAudioQueueParam_Volume, muted ? 0 : 1) }
    }

    func play(_ sound: [UInt8]) {
        let usable = sound.count & ~3  // Whole stereo samples.
        guard usable > 0 else { return }
        if debug { note(sound) }
        let now = lock.withLock { waiting }
        guard now + usable <= most else { skipped += 1; return }
        leastWaiting = min(leastWaiting, now)
        pieces += 1
        if pieces == 50 {  // About a second.
            // If this much is always waiting, the delay is longer than it needs to be.
            let spare = leastWaiting > cushion + 10 * Self.millisecond
            calm += 1
            if calm == 30 {
                cushion = max(smallest, cushion - 10 * Self.millisecond)
                calm = 0
            }
            leastWaiting = .max
            pieces = 0
            if spare { skipped += 1; return }
        }
        if now == 0 {
            gaps += 1
            if gaps > 1 { cushion = min(cushion + 30 * Self.millisecond, most / 2) }  // Not for the start.
            calm = 0
            add([UInt8](repeating: 0, count: cushion)[...])
        }
        add(sound[..<usable])
    }

    /// Milliseconds of sound waiting to be played.
    var delay: Int { lock.withLock { waiting } / 192 }

    private func add(_ bytes: ArraySlice<UInt8>) {
        var buffer: AudioQueueBufferRef?
        guard let queue, AudioQueueAllocateBuffer(queue, UInt32(bytes.count), &buffer) == noErr, let buffer else { return }
        bytes.withUnsafeBytes { buffer.pointee.mAudioData.copyMemory(from: $0.baseAddress!, byteCount: bytes.count) }
        buffer.pointee.mAudioDataByteSize = UInt32(bytes.count)
        lock.withLock { waiting += bytes.count }
        if AudioQueueEnqueueBuffer(queue, buffer, 0, nil) != noErr {
            lock.withLock { waiting -= bytes.count }
            AudioQueueFreeBuffer(queue, buffer)
        }
    }

    /// For testing: how loud the sound is and how well it keeps up, about every three seconds.
    private func note(_ sound: [UInt8]) {
        for i in stride(from: 0, to: sound.count - 1, by: 2) {
            loudest = max(loudest, abs(Int(Int16(truncatingIfNeeded: Int(sound[i]) | Int(sound[i + 1]) << 8))))
        }
        received += sound.count
        guard received >= 48_000 * 4 * 3 else { return }
        var volume: Float32 = -1
        if let queue { AudioQueueGetParameter(queue, kAudioQueueParam_Volume, &volume) }
        let line = "android sound: loudest \(loudest), volume \(volume), \(delay) ms waiting, \(gaps) gaps, \(skipped) skipped\n"
        FileHandle.standardError.write(Data(line.utf8))
        loudest = 0
        received = 0
    }
}
