// Android phones over Wi-Fi, through Android's own Wireless debugging: encrypted, and only for
// computers the phone's owner allowed.
//
// adb encrypts the connection and the phone checks this Mac, but adb accepts any phone that
// answers. So during setup, on the cable, VYRO leaves a secret on the phone, and every Wi-Fi
// connection must prove it knows that secret before VYRO shows a picture or sends any input.
import CryptoKit
import Foundation
import Network

nonisolated struct TrustedAndroid: Codable, Equatable, Sendable {
    var serial: String
    var name: String
    var secret: String
    /// Where the secret is on the phone. Different for each Mac.
    var file: String
    var added: Date

    init(serial: String, name: String) {
        self.serial = serial
        self.name = name
        file = "vyro-" + Self.random(8)
        secret = Self.random(32)
        added = Date()
    }

    /// `count` random bytes, as hexadecimal.
    static func random(_ count: Int) -> String {
        SymmetricKey(size: .init(bitCount: count * 8)).withUnsafeBytes { hex($0) }
    }

    static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Proof

    /// Reads the secret from its input, so it never shows up in a list of running programs.
    var storeCommand: String { "umask 077; rm -f /data/local/tmp/\(file); cat > /data/local/tmp/\(file)" }

    func proofCommand(_ challenge: String) -> String {
        "{ cat /data/local/tmp/\(file); printf %s \(challenge); } | sha256sum"
    }

    func accepts(_ answer: String, to challenge: String) -> Bool {
        let expected = Self.hex(SHA256.hash(data: Data((secret + challenge).utf8)))
        return answer.split(whereSeparator: \.isWhitespace).first.map(String.init) == expected
    }
}

/// The Android phones set up for Wi-Fi, in a file only this user can read.
final class AndroidTrust {
    private let file: URL
    private(set) var phones: [TrustedAndroid]

    init(file: URL = URL.applicationSupportDirectory.appending(path: "VYRO/android-phones.json")) {
        self.file = file
        phones = (try? JSONDecoder().decode([TrustedAndroid].self, from: Data(contentsOf: file))) ?? []
    }

    func trust(_ phone: TrustedAndroid) throws {
        let before = phones
        phones = phones.filter { $0.serial != phone.serial } + [phone]
        do { try save() } catch { phones = before; throw error }
    }

    func forget(_ serial: String) {
        phones.removeAll { $0.serial == serial }
        if (try? save()) == nil { try? FileManager.default.removeItem(at: file) }
    }

    func forgetAll() {
        phones = []
        try? FileManager.default.removeItem(at: file)
    }

    private func save() throws {
        let files = FileManager.default
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(phones)
        let new = file.appendingPathExtension("new")  // Private from its first moment, then swapped in.
        try? files.removeItem(at: new)
        guard files.createFile(atPath: new.path, contents: data, attributes: [.posixPermissions: 0o600]),
              rename(new.path, file.path) == 0 else {
            throw ToolError("VYRO couldn’t save its list of phones.")
        }
    }
}

/// A phone on the network that has a trusted phone's name. Not proven to be it yet.
nonisolated struct NearbyAndroid: Equatable, Sendable {
    var phone: TrustedAndroid
    var service: String
    var address: String

    /// Phones announce themselves as "adb-", their serial number, "-" and a few random characters.
    static func owner(of service: String, among trusted: [TrustedAndroid]) -> TrustedAndroid? {
        trusted.first { service.hasPrefix("adb-\($0.serial)-") }
    }
}

/// Finds phones with Wireless debugging on, through macOS's Bonjour. adb has a finder of its own,
/// but it can miss phones after the network changes.
nonisolated final class AndroidBrowser: @unchecked Sendable {
    /// Encrypted connections only, never the older unencrypted kind (`_adb._tcp`).
    private static let type = "_adb-tls-connect._tcp"
    private let queue = DispatchQueue(label: "VYRO.android.browser")
    private let lock = NSLock()
    private var browser: NWBrowser?
    private var services: [String: NWEndpoint] = [:]
    private var blocked = false

    /// macOS was told not to let VYRO use the local network.
    var denied: Bool { lock.withLock { blocked } }

    /// macOS asks for permission the first time, so this starts only when Wi-Fi is wanted.
    private func start() {
        lock.withLock {
            guard browser == nil else { return }
            let new = NWBrowser(for: .bonjour(type: Self.type, domain: "local."), using: .tcp)
            new.browseResultsChangedHandler = { [weak self] results, _ in
                var found: [String: NWEndpoint] = [:]
                for result in results {
                    if case let .service(name, _, _, _) = result.endpoint { found[name] = result.endpoint }
                }
                self?.lock.withLock { self?.services = found }
            }
            new.stateUpdateHandler = { [weak self, weak new] state in
                guard let self else { return }
                self.lock.withLock {
                    guard self.browser === new else { return }
                    switch state {
                    case .ready: self.blocked = false
                    case .waiting(.dns(let error)): self.blocked = error == DNSServiceErrorType(kDNSServiceErr_PolicyDenied)
                    case .failed:  // Started again at the next look.
                        self.browser = nil
                        self.services = [:]
                    default: break
                    }
                }
            }
            browser = new
            new.start(queue: queue)
        }
    }

    func stop() {
        lock.withLock {
            browser?.cancel()
            browser = nil
            services = [:]
        }
    }

    /// The first of `trusted` that answers. Waits for the network, so not for the main thread.
    func find(_ trusted: [TrustedAndroid], avoiding: Set<String> = []) -> NearbyAndroid? {
        start()
        for (service, endpoint) in lock.withLock({ services }).sorted(by: { $0.key < $1.key })
        where !avoiding.contains(service) {
            guard let phone = NearbyAndroid.owner(of: service, among: trusted),
                  let address = Self.address(of: endpoint) else { continue }
            return NearbyAndroid(phone: phone, service: service, address: address)
        }
        return nil
    }

    /// Connects briefly to learn the address, and that something is there: adb itself can wait over a
    /// minute for a phone that has left.
    private static func address(of endpoint: NWEndpoint) -> String? {
        let parameters = NWParameters.tcp
        (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        let connection = NWConnection(to: endpoint, using: parameters)
        let done = DispatchSemaphore(value: 0)
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed, .cancelled: done.signal()
            default: break
            }
        }
        connection.start(queue: .global())
        defer { connection.cancel() }
        guard done.wait(timeout: .now() + 2) == .success, connection.state == .ready,
              case let .hostPort(.ipv4(host), port) = connection.currentPath?.remoteEndpoint else { return nil }
        // Without the name of the network interface that can follow a "%".
        return "\(host)".prefix { $0 != "%" } + ":\(port)"
    }
}

/// Prepares the Android phone on the cable for Wi-Fi. Runs off the main thread.
nonisolated enum AndroidWiFiSetup {
    static func run(serial: String, name: String, known: [TrustedAndroid], browser: AndroidBrowser,
                    cancelled: () -> Bool, askOwner: () -> Void) throws -> TrustedAndroid {
        func shell(_ command: String, input: String? = nil) throws -> String {
            let result = AndroidTools.adb(["-s", serial, "shell", command], seconds: 15, input: input)
            guard result.code == 0 else {
                throw ToolError("The phone stopped answering. Check the cable, unlock the phone and try again.")
            }
            return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let version = Int(try shell("getprop ro.build.version.sdk")), version >= 30 else {
            throw ToolError("Wi-Fi needs Android 11 or later. This phone works with the cable.")
        }
        let id = try shell("getprop ro.serialno")  // The name it uses on the network.
        guard !id.isEmpty else { throw ToolError("VYRO couldn’t read the phone’s name on the network.") }
        // Always a new file: if this setup fails, an earlier one keeps working.
        let phone = TrustedAndroid(serial: id, name: name)
        var ready = false
        defer {
            let unused = ready ? known.filter { $0.serial == id }.map(\.file) : [phone.file]
            for file in unused { _ = try? shell("rm -f /data/local/tmp/\(file)") }
        }
        _ = try shell(phone.storeCommand, input: phone.secret)
        let challenge = TrustedAndroid.random(32)
        guard phone.accepts(try shell(phone.proofCommand(challenge)), to: challenge) else {
            throw ToolError("This phone can’t keep the secret VYRO uses to recognise it, so VYRO won’t use it over Wi-Fi.")
        }

        // Android asks the owner about this network, unless they already chose to always allow it.
        let state = "settings get global adb_wifi_enabled"
        if try shell(state) != "1" {
            _ = try shell("settings put global adb_wifi_enabled 1")
            Thread.sleep(forTimeInterval: 1.5)
            if try shell(state) != "1" { askOwner() }
        }
        var steady = 0  // It reads as on for a moment before Android asks.
        let deadline = Date(timeIntervalSinceNow: 90)
        while steady < 2 {
            if cancelled() { throw CancellationError() }
            guard Date() < deadline else {
                throw ToolError("Wireless debugging wasn’t allowed on the phone. Make sure the phone is on Wi-Fi, then try again and tap Allow.")
            }
            steady = try shell(state) == "1" ? steady + 1 : 0
            Thread.sleep(forTimeInterval: 1)
        }
        let searchEnd = Date(timeIntervalSinceNow: 25)
        while Date() < searchEnd {
            if cancelled() { throw CancellationError() }
            if browser.find([phone]) != nil {
                ready = true
                return phone
            }
            Thread.sleep(forTimeInterval: 1)
        }
        if browser.denied {
            throw ToolError("""
                macOS isn’t letting VYRO find devices on your network. Turn VYRO on in System Settings → \
                Privacy & Security → Local Network, then try again.
                """)
        }
        throw ToolError("""
            The phone is ready, but this Mac can’t reach it over Wi-Fi. Put both on the same network and try \
            again. Guest and public networks often block this.
            """)
    }
}
