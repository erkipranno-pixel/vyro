// Shows and controls an Android phone, on the cable or over Wi-Fi. scrcpy's component runs on the phone,
// with the rights Android gives a computer the owner allowed, and sends H.264 video and plain sound.
import AVFoundation

/// One connection to one phone: sets it up and reads video and sound on their own threads.
nonisolated final class AndroidSession: @unchecked Sendable {
    static let serverVersion = "5.1"  // The component refuses any other version.
    private let serial: String  // For Wi-Fi, its address.
    /// The phone this must prove to be. Set for Wi-Fi.
    private let claimed: TrustedAndroid?
    private let renderer: AVSampleBufferVideoRenderer
    /// All called on the main thread.
    private let onReady: @MainActor (String) -> Void
    private let onSize: @MainActor (CGSize) -> Void
    private let onEnd: @MainActor (String?) -> Void

    private let lock = NSLock()
    private var stopped = false
    private var video: Int32 = -1
    private var audio: Int32 = -1
    private var control: Int32 = -1
    private var muted: Bool
    private var sound: AndroidSound?
    private let listening = DispatchGroup()
    private let running = DispatchGroup()
    private var size = CGSize.zero
    private var server: Process?
    private let sending = DispatchQueue(label: "VYRO.android.control")

    init(serial: String, claimed: TrustedAndroid? = nil, renderer: AVSampleBufferVideoRenderer, muted: Bool, onReady: @escaping @MainActor (String) -> Void,
         onSize: @escaping @MainActor (CGSize) -> Void, onEnd: @escaping @MainActor (String?) -> Void) {
        self.serial = serial
        self.claimed = claimed
        self.renderer = renderer
        self.muted = muted
        self.onReady = onReady
        self.onSize = onSize
        self.onEnd = onEnd
    }

    func start() {
        running.enter()
        Thread.detachNewThread { [self] in
            defer { running.leave() }
            var problem: String?
            do { try run() } catch { problem = error.localizedDescription }
            let wasStopped = lock.withLock { stopped }
            finish()
            let onEnd = onEnd, message = problem
            if !wasStopped { Task { @MainActor in onEnd(message) } }
        }
    }

    /// Ends the connection. `onEnd` is not called.
    func stop() {
        lock.withLock {
            stopped = true
            if video >= 0 { shutdown(video, SHUT_RDWR) }  // Wakes the reading thread, which cleans up.
            if audio >= 0 { shutdown(audio, SHUT_RDWR) }
            if control >= 0 { shutdown(control, SHUT_RDWR) }
        }
    }

    /// For quitting: gives a stopped connection a moment to remove its traces.
    func waitUntilStopped() { _ = running.wait(timeout: .now() + 3) }

    func setMuted(_ value: Bool) {
        lock.withLock {
            muted = value
            sound?.setMuted(value)
        }
    }

    private func finish() {
        lock.withLock { if audio >= 0 { shutdown(audio, SHUT_RDWR) } }
        listening.wait()
        // After anything still being sent, so a closed socket's number is never reused under it.
        sending.sync {
            lock.withLock {
                if video >= 0 { close(video) }
                if audio >= 0 { close(audio) }
                if control >= 0 { close(control) }
                video = -1
                audio = -1
                control = -1
            }
        }
        server?.terminate()
        server = nil
        if claimed != nil { _ = AndroidTools.adb(["disconnect", serial], seconds: 3) }
    }

    // MARK: Connecting

    private func run() throws {
        guard let component = Bundle.main.resourceURL?.appending(path: "android/scrcpy-server"),
              FileManager.default.fileExists(atPath: component.path) else {
            throw ToolError("This copy of VYRO is missing its Android component.")
        }
        // A socket file only this user can open, rather than a port any program could reach.
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "vyro-" + UUID().uuidString.prefix(8), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appending(path: "s").path
        let id = String(format: "%08x", UInt32.random(in: 1...0x7FFF_FFFF))
        if claimed != nil { try connectWirelessly() }
        let onPhone = "/data/local/tmp/vyro-server-\(Self.serverVersion).jar"

        guard adb(["push", component.path, onPhone]).code == 0 else {
            throw ToolError("VYRO couldn’t copy its component to the phone.")
        }
        guard adb(["forward", "localfilesystem:\(path)", "localabstract:scrcpy_\(id)"]).code == 0 else {
            throw ToolError("VYRO couldn’t open a connection to the phone.")
        }
        defer { _ = adb(["forward", "--remove", "localfilesystem:\(path)"], seconds: 5) }
        // The clipboard stays private: only what the user types is sent.
        let task = AndroidTools.process(["-s", serial, "shell", "CLASSPATH=\(onPhone)", "app_process", "/",
                                         "com.genymobile.scrcpy.Server", Self.serverVersion, "scid=\(id)",
                                         "log_level=warn", "tunnel_forward=true", "audio_codec=raw",
                                         "clipboard_autosync=false", "max_size=1920", "max_fps=60"])
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        server = task

        // The connection opens at once; a first zero byte means the phone's side is really there.
        for _ in 0..<60 where video < 0 {
            if lock.withLock({ stopped }) { return }
            guard let socket = dial(path) else { throw ToolError("VYRO couldn’t reach the phone.") }
            lock.withLock { video = socket }
            if read(1) != [0] {
                lock.withLock { close(video); video = -1 }
                guard task.isRunning else { break }
                usleep(150_000)
            }
        }
        // The phone expects them in this order.
        guard video >= 0, let second = dial(path) else {
            throw ToolError("The phone didn’t start sending its screen. Unlock it and reconnect the cable.")
        }
        lock.withLock { audio = second }
        guard let third = dial(path) else { throw ToolError("VYRO couldn’t reach the phone.") }
        lock.withLock { control = third }
        guard let name = read(64), read(4) == Array("h264".utf8) else {
            throw ToolError("The phone sent something VYRO doesn’t understand.")
        }
        try checkIdentity()
        let title = String(decoding: name.prefix { $0 != 0 }, as: UTF8.self)
        let onReady = onReady
        Task { @MainActor in onReady(title.isEmpty ? "Android phone" : title) }
        listening.enter()
        Thread.detachNewThread { [self] in
            readSound()
            listening.leave()
        }
        readVideo()
    }

    private func connectWirelessly() throws {
        let result = AndroidTools.adb(["connect", serial], seconds: 10)
        for _ in 0..<10 where result.text.contains("connected to") {
            if adb(["get-state"], seconds: 3).text.hasPrefix("device") { return }
            usleep(300_000)
        }
        throw ToolError("""
            Your Android phone didn’t accept this Mac over Wi-Fi.

            Connect it with the cable. If it asks to allow USB debugging, tick “Always allow from this \
            computer”. Then choose Devices → Set Up Wi-Fi again.
            """)
    }

    /// Runs once everything is connected but before anything is shown or sent. adb drops those
    /// connections if the phone behind the address ever changes, so the answer holds for all of them.
    private func checkIdentity() throws {
        guard let claimed else { return }
        let challenge = TrustedAndroid.random(32)
        let answer = adb(["shell", claimed.proofCommand(challenge)], seconds: 10).text
        guard claimed.accepts(answer, to: challenge) else {
            NSLog("VYRO: a phone on Wi-Fi failed the identity check")
            throw ToolError("""
                A phone on this network uses your Android phone’s name but couldn’t prove it’s yours, so \
                VYRO disconnected. Nothing you typed was sent.

                If you reset your phone, connect the cable and choose Devices → Set Up Wi-Fi again.
                """)
        }
    }

    private func adb(_ arguments: [String], seconds: Double = 20) -> (code: Int32, text: String) {
        AndroidTools.adb(["-s", serial] + arguments, seconds: seconds)
    }

    private func dial(_ path: String) -> Int32? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let handle = socket(AF_UNIX, SOCK_STREAM, 0)
        guard handle >= 0 else { return nil }
        var on: Int32 = 1, patience = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(handle, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(handle, SOL_SOCKET, SO_SNDTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(handle, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
        if !connected { close(handle); return nil }
        return handle
    }

    // MARK: Video

    private func read(_ count: Int, from socket: Int32? = nil) -> [UInt8]? {
        let socket = socket ?? video
        var bytes = [UInt8](repeating: 0, count: count), done = 0
        while done < count {
            let got = bytes.withUnsafeMutableBytes { recv(socket, $0.baseAddress! + done, count - done, 0) }
            if got < 0, errno == EINTR { continue }
            if got <= 0 { return nil }
            done += got
        }
        return bytes
    }

    private func readVideo() {
        var format: CMVideoFormatDescription?
        while let header = read(12) {
            let last = number(header[8..<12])
            if header[0] & 0x80 != 0 {  // A new session: the phone turned.
                let new = CGSize(width: number(header[4..<8]), height: last)
                lock.withLock { size = new }
                let onSize = onSize
                Task { @MainActor in onSize(new) }
                continue
            }
            guard last > 0, last <= 32_000_000, let packet = read(last) else { return }
            let units = H264.units(packet)
            if header[0] & 0x40 != 0 {  // Describes the stream that follows.
                format = H264.format(units)
                continue
            }
            guard let format, let sample = makeSample(H264.lengthPrefixed(units), format: format) else { continue }
            if renderer.status == .failed { renderer.flush() }
            renderer.enqueue(sample)
        }
    }

    // MARK: Sound

    /// Ends quietly if the phone can't share its sound (Android 10 and earlier); the picture goes on.
    private func readSound() {
        let socket = lock.withLock { audio }
        guard read(4, from: socket) == Array("\0raw".utf8) else { return }
        lock.withLock { sound = AndroidSound(muted: muted, wireless: claimed != nil) }
        defer { lock.withLock { sound = nil } }
        // Keeps reading even if the Mac can't play it, so the phone is never held up.
        while let header = read(12, from: socket) {
            let count = number(header[8..<12])
            guard count > 0, count <= 1_000_000, let bytes = read(count, from: socket) else { return }
            lock.withLock { sound }?.play(bytes)
        }
    }

    private func number(_ bytes: ArraySlice<UInt8>) -> Int { bytes.reduce(0) { $0 << 8 | Int($1) } }

    // MARK: Input

    func touch(_ action: UInt8, _ point: CGPoint) {
        let size = lock.withLock { self.size }
        guard size.width > 0 else { return }
        send(AndroidMessage.touch(action, point, size))
    }

    func send(_ message: [UInt8]) {
        sending.async { [self] in
            let socket = lock.withLock { control }
            guard socket >= 0 else { return }
            var done = 0
            while done < message.count {
                let sent = message.withUnsafeBytes { Darwin.send(socket, $0.baseAddress! + done, message.count - done, 0) }
                // A half-sent message would garble everything after it, so give up the connection.
                guard sent > 0 else { shutdown(socket, SHUT_RDWR); return }
                done += sent
            }
        }
    }
}

/// Splits H.264 as Android sends it, and turns it into the form macOS decodes.
nonisolated enum H264 {
    static func units(_ data: [UInt8]) -> [ArraySlice<UInt8>] {
        var units = [ArraySlice<UInt8>](), start: Int?, index = 0
        while index + 2 < data.count {
            guard data[index] == 0, data[index + 1] == 0, data[index + 2] == 1 else { index += 1; continue }
            if let start {
                var end = index
                while end > start, data[end - 1] == 0 { end -= 1 }
                if end > start { units.append(data[start..<end]) }
            }
            start = index + 3
            index += 3
        }
        if let start, start < data.count { units.append(data[start...]) }
        return units
    }

    static func lengthPrefixed(_ units: [ArraySlice<UInt8>]) -> [UInt8] {
        units.reduce(into: []) { $0 += big(UInt32($1.count)) + $1 }
    }

    static func format(_ units: [ArraySlice<UInt8>]) -> CMVideoFormatDescription? {
        guard let sps = units.first(where: { $0.first! & 31 == 7 }).map(Array.init),
              let pps = units.first(where: { $0.first! & 31 == 8 }).map(Array.init) else { return nil }
        var format: CMVideoFormatDescription?
        sps.withUnsafeBufferPointer { first in
            pps.withUnsafeBufferPointer { second in
                _ = CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: nil, parameterSetCount: 2,
                    parameterSetPointers: [first.baseAddress!, second.baseAddress!],
                    parameterSetSizes: [sps.count, pps.count], nalUnitHeaderLength: 4,
                    formatDescriptionOut: &format)
            }
        }
        return format
    }
}

nonisolated func big<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
    withUnsafeBytes(of: value.bigEndian, Array.init)
}

/// scrcpy 5.1's control messages.
nonisolated enum AndroidMessage {
    static let home = 3, back = 4, volumeUp = 24, volumeDown = 25, recents = 187
    private static let shift: UInt32 = 0x41

    static func touch(_ action: UInt8, _ point: CGPoint, _ size: CGSize) -> [UInt8] {
        let x = Int32(min(point.x * size.width, size.width - 1)), y = Int32(min(point.y * size.height, size.height - 1))
        let pressure: UInt16 = action == 1 ? 0 : .max
        return [2, action] + big(Int64(-2)) + big(x) + big(y) + big(UInt16(size.width)) + big(UInt16(size.height))
            + big(pressure) + big(UInt32(0)) + big(UInt32(0))
    }

    /// A press and release.
    static func key(_ code: Int, shifted: Bool = false) -> [UInt8] {
        [UInt8(0), 1].flatMap { [0, $0] + big(UInt32(code)) + big(UInt32(0)) + big(shifted ? shift : 0) }
    }

    static func text(_ text: String) -> [UInt8] {
        let bytes = Array(text.utf8.prefix(300))  // The phone's limit; VYRO sends plain ASCII.
        return [1] + big(UInt32(bytes.count)) + bytes
    }

    /// Android's code for a USB keyboard key that has no printable character.
    static func code(forUsage usage: Int) -> Int? {
        [0x28: 66, 0x29: 111, 0x2A: 67, 0x2B: 61, 0x4C: 112, 0x4F: 22, 0x50: 21, 0x51: 20, 0x52: 19][usage]
    }
}
