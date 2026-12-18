// Google's adb, which talks to Android phones. It is not part of VYRO: it is downloaded from
// Google the first time someone chooses to use an Android phone and accepts Google's licence.
import AppKit
import CryptoKit
import Security

nonisolated struct ToolError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

nonisolated enum AndroidTools {
    static let licence = URL(string: "https://developer.android.com/studio/terms")!
    /// Pinned: a changed or tampered download is refused.
    private static let source = URL(string: "https://dl.google.com/android/repository/platform-tools_r37.0.3-darwin.zip")!
    private static let sha256 = "df21339b9371fef9b19264404338dc686f59a88a1dce634b963da344909001d6"
    /// Google LLC's Apple developer team.
    private static let requirement = "anchor apple generic and certificate leaf[subject.OU] = EQHXZ8M8AV"

    static var folder: URL {
        URL.applicationSupportDirectory.appending(path: "VYRO/platform-tools", directoryHint: .isDirectory)
    }
    static var adb: URL { folder.appending(path: "adb") }
    static var installed: Bool { FileManager.default.isExecutableFile(atPath: adb.path) }

    /// Downloads, checks and unpacks adb. Nothing is kept unless every check passes.
    static func install() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        let (data, response) = try await URLSession(configuration: configuration).data(from: source)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw ToolError("Google’s server didn’t send the tool. Try again later.")
        }
        guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == sha256 else {
            throw ToolError("The download didn’t match its expected checksum, so VYRO didn’t use it.")
        }
        let files = FileManager.default
        let work = files.temporaryDirectory.appending(path: "vyro-" + UUID().uuidString, directoryHint: .isDirectory)
        try files.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: work) }
        let archive = work.appending(path: "tools.zip")
        try data.write(to: archive)
        guard run(URL(filePath: "/usr/bin/ditto"), ["-x", "-k", archive.path, work.path]).code == 0 else {
            throw ToolError("The download couldn’t be unpacked.")
        }
        let unpacked = work.appending(path: "platform-tools", directoryHint: .isDirectory)
        guard isGenuine(unpacked.appending(path: "adb")) else {
            throw ToolError("The tool isn’t signed by Google, so VYRO didn’t use it.")
        }
        // Only adb and its notices are needed.
        for name in try files.contentsOfDirectory(atPath: unpacked.path)
        where !["adb", "NOTICE.txt", "source.properties", "lib64"].contains(name) {
            try files.removeItem(at: unpacked.appending(path: name))
        }
        try files.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? files.removeItem(at: folder)
        try files.moveItem(at: unpacked, to: folder)
    }

    static func remove() { try? FileManager.default.removeItem(at: folder) }

    /// Whether a file is intact and signed by Google. Checked again each time VYRO starts using it.
    static func isGenuine(_ file: URL) -> Bool {
        var code: SecStaticCode?, rule: SecRequirement?
        guard SecStaticCodeCreateWithPath(file as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &rule) == errSecSuccess else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures), rule) == errSecSuccess
    }

    static func process(_ arguments: [String]) -> Process {
        let task = Process()
        task.executableURL = adb
        task.arguments = arguments
        var environment = ProcessInfo.processInfo.environment.filter {
            !$0.key.hasPrefix("DYLD_") && !$0.key.hasPrefix("ADB_") && !$0.key.hasPrefix("ANDROID_")
        }
        environment["ADB_MDNS_AUTO_CONNECT"] = "0"  // Never join phones on the network by itself.
        task.environment = environment
        task.standardInput = FileHandle.nullDevice
        return task
    }

    /// Runs adb and waits, giving up after `seconds`. Not for the main thread.
    static func adb(_ arguments: [String], seconds: Double = 15, input: String? = nil) -> (code: Int32, text: String) {
        run(process(arguments), seconds: seconds, input: input)
    }

    /// Starts adb's background server on its own, so it never holds a pipe VYRO is reading.
    static func startServer() {
        let task = process(["start-server"])
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        if (try? task.run()) != nil { task.waitUntilExit() }
    }

    private static func run(_ tool: URL, _ arguments: [String]) -> (code: Int32, text: String) {
        let task = Process()
        task.executableURL = tool
        task.arguments = arguments
        task.standardInput = FileHandle.nullDevice
        return run(task, seconds: 60)
    }

    private static func run(_ task: Process, seconds: Double, input: String? = nil) -> (code: Int32, text: String) {
        let source = Pipe()
        if input != nil { task.standardInput = source }
        let output = Pipe()
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice  // The background server keeps this open.
        do { try task.run() } catch { return (-1, "") }
        if let input {  // Short enough never to fill the pipe.
            try? source.fileHandleForWriting.write(contentsOf: Data(input.utf8))
            try? source.fileHandleForWriting.close()
        }
        let timeout = DispatchWorkItem { task.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: timeout)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        timeout.cancel()
        return (task.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

nonisolated struct AndroidPhone: Equatable, Sendable {
    var serial: String
    /// adb's word for it: "device" is ready, "unauthorized" waits for a tap on the phone.
    var state: String

    /// Phones on a cable, from `adb devices -l`. Network phones are left out, as are emulators
    /// unless testing.
    static func parse(_ text: String, emulators: Bool = false) -> [AndroidPhone] {
        text.split(separator: "\n").dropFirst().compactMap { line in
            let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard fields.count >= 2, fields.contains(where: { $0.hasPrefix("usb:") })
                    || emulators && fields[0].hasPrefix("emulator-") else { return nil }
            return AndroidPhone(serial: fields[0], state: fields[1])
        }
    }
}

/// Looks for Android phones on the cable, off the main thread.
final class AndroidFinder {
    private let queue = DispatchQueue(label: "VYRO.adb")
    let browser = AndroidBrowser()
    private var busy = false
    private var checked = false
    private var startedServer = false
    private var last = Date.distantPast

    /// Calls back on the main thread, at most every two seconds, with the phones on the cable (nil if
    /// adb can't be used) and, if there are none, one of `trusted` found on the network.
    func look(trusted: [TrustedAndroid], avoiding: Set<String>,
              _ found: @escaping @MainActor ([AndroidPhone]?, NearbyAndroid?) -> Void) {
        guard !busy, Date().timeIntervalSince(last) >= 2 else { return }
        busy = true
        let first = !checked, browser = browser
        queue.async {
            if first, !AndroidTools.isGenuine(AndroidTools.adb) {
                Task { @MainActor in self.busy = false; self.last = Date(); found(nil, nil) }
                return
            }
            // Another app, such as Android Studio, may already run adb's server; leave that one alone.
            let ours = first && !Self.serverRunning()
            if first { AndroidTools.startServer() }
            let list = AndroidTools.adb(["devices", "-l"])
            let debug = ProcessInfo.processInfo.environment["VYRO_DEBUG"] == "1"
            let phones = AndroidPhone.parse(list.text, emulators: debug)
            var nearby: NearbyAndroid?
            if phones.isEmpty, !trusted.isEmpty {
                nearby = browser.find(trusted, avoiding: avoiding)
            }
            let result = nearby
            Task { @MainActor in
                if first { self.startedServer = ours }
                self.checked = true
                self.busy = false
                self.last = Date()
                found(phones, result)
            }
        }
    }

    /// Stops adb's background server if VYRO started it.
    func quit() {
        browser.stop()
        if startedServer { _ = AndroidTools.adb(["kill-server"], seconds: 2) }
        startedServer = false
        checked = false
    }

    private nonisolated static func serverRunning() -> Bool {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        defer { close(socket) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(5037).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
    }
}
