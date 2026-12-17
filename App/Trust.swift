// The phones the user has approved for Wi-Fi. VYRO never connects over a network to a
// phone that is not on this list, even one macOS has paired with.
import AppKit

struct TrustedDevice: Codable, Equatable {
    var udid: String
    var name: String
    var model: String
    var added: Date

    static func normalize(_ udid: String) -> String {
        udid.replacingOccurrences(of: "-", with: "").uppercased()
    }
}

/// Holds no secrets: only device IDs and names, in the app's preferences.
final class TrustStore {
    private let key = "trustedDevices"
    private let wirelessKey = "wirelessEnabled"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [wirelessKey: true])
    }

    var devices: [TrustedDevice] {
        guard let data = defaults.data(forKey: key),
              let list = try? JSONDecoder().decode([TrustedDevice].self, from: data) else { return [] }
        return list
    }

    /// Wi-Fi connections allowed at all; USB always works.
    var wirelessEnabled: Bool {
        get { defaults.bool(forKey: wirelessKey) }
        set { defaults.set(newValue, forKey: wirelessKey) }
    }

    func contains(_ udid: String) -> Bool {
        devices.contains { TrustedDevice.normalize($0.udid) == TrustedDevice.normalize(udid) }
    }

    func trust(udid: String, name: String, model: String) {
        var list = devices.filter { TrustedDevice.normalize($0.udid) != TrustedDevice.normalize(udid) }
        list.append(TrustedDevice(udid: udid, name: name, model: model, added: Date()))
        save(list)
    }

    func forget(_ udid: String) {
        save(devices.filter { TrustedDevice.normalize($0.udid) != TrustedDevice.normalize(udid) })
    }

    func forgetAll() { save([]) }

    /// Passed to the helper, which refuses any other phone.
    var environmentValue: String { devices.map(\.udid).joined(separator: ",") }

    private func save(_ list: [TrustedDevice]) {
        if let data = try? JSONEncoder().encode(list) { defaults.set(data, forKey: key) }
    }
}

/// Asks before a phone found on the network is trusted. "Not Now" is the safe default.
@MainActor
func askToTrust(name: String, model: String, udid: String, in window: NSWindow,
                answer: @escaping (Bool) -> Void) {
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = "Trust “\(name)” over Wi-Fi?"
    let shortID = String(TrustedDevice.normalize(udid).suffix(6))
    alert.informativeText = """
        VYRO found this iPhone on your network\(model.isEmpty ? "" : " (\(model))"), ID ending \(shortID).

        Only trust it if it’s your own iPhone. VYRO will then show its screen, play its sound \
        and let this Mac control it whenever both are on the same network.

        You can forget it any time in the Devices menu.
        """
    let notNow = alert.addButton(withTitle: "Not Now")
    notNow.keyEquivalent = "\u{1b}"
    let trust = alert.addButton(withTitle: "Trust This iPhone")
    trust.keyEquivalent = ""  // Return must not approve a device by accident.
    NSLog("VYRO: asking whether to trust a phone found on Wi-Fi")
    alert.beginSheetModal(for: window) { response in
        NSLog("VYRO: trust prompt answered %@", response == .alertSecondButtonReturn ? "Trust" : "Not Now")
        answer(response == .alertSecondButtonReturn)
    }
}
