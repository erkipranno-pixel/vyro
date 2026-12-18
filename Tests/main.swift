// Tests for the app's Android logic. Run: scripts/test-app.sh
import CryptoKit
import Foundation

var failures = 0
func expect(_ condition: Bool, _ what: String) {
    if !condition { failures += 1 }
    print(condition ? "ok    " : "FAILED", what)
}

let list = """
    List of devices attached
    R5CT1234\tdevice usb:1-1 product:x model:SM_S901B device:r0q transport_id:1
    192.168.1.20:5555 device product:x model:Pixel transport_id:2
    adb-XYZ._adb-tls-connect._tcp device product:x transport_id:3
    emulator-5554 device product:sdk transport_id:4
    NEW1 unauthorized usb:1-2 transport_id:5

    """
let phones = AndroidPhone.parse(list)
expect(phones.map(\.serial) == ["R5CT1234", "NEW1"], "only phones on a cable are used, never network ones")
expect(phones.last?.state == "unauthorized", "a phone waiting for Allow is recognised")
expect(AndroidPhone.parse(list, emulators: true).count == 3, "emulators only when testing")
expect(AndroidPhone.parse("").isEmpty, "no output means no phones")

let units = H264.units([0, 0, 0, 1, 0x67, 1, 2, 0, 0, 0, 1, 0x68, 3, 0, 0, 1, 0x65, 9, 8])
expect(units.map(Array.init) == [[0x67, 1, 2], [0x68, 3], [0x65, 9, 8]], "video splits into its units")
expect(H264.lengthPrefixed(units).prefix(7) == [0, 0, 0, 3, 0x67, 1, 2], "units get length prefixes")
expect(H264.units([]).isEmpty && H264.units([0, 0, 1]).isEmpty && H264.units([1, 2]).isEmpty, "broken video is ignored")
expect(H264.format([[0x65, 1]]) == nil, "no format without parameter sets")

let size = CGSize(width: 720, height: 1600)
let touch = AndroidMessage.touch(0, CGPoint(x: 0.5, y: 1), size)
expect(touch.count == 32, "touch message is 32 bytes")
expect(Array(touch[10..<22]) == [0, 0, 1, 104, 0, 0, 6, 63, 2, 208, 6, 64], "touches stay on the screen")
expect(Array(AndroidMessage.touch(1, .zero, size)[22..<24]) == [0, 0], "lifting a finger has no pressure")
expect(AndroidMessage.key(4).count == 28 && AndroidMessage.key(4)[15] == 1, "a key is pressed and released")
expect(AndroidMessage.text("Hi") == [1, 0, 0, 0, 2, 72, 105], "text has its length first")
expect(AndroidMessage.text(String(repeating: "x", count: 900)).count == 305, "long text is cut")
expect(AndroidMessage.code(forUsage: 0x28) == 66 && AndroidMessage.code(forUsage: 1) == nil, "special keys map to Android's")
let mine = TrustedAndroid(serial: "R5CT1234", name: "Test phone")
func owner(_ service: String) -> String? { NearbyAndroid.owner(of: service, among: [mine])?.serial }
expect(owner("adb-R5CT1234-aB3xYz") == mine.serial, "a trusted phone is recognised by its name")
expect(owner("adb-R5CT12345-qqqqqq") == nil && owner("adb-OTHER-aaaaaa") == nil && owner("R5CT1234") == nil,
       "other phones are ignored")
expect(NearbyAndroid.owner(of: "adb-R5CT1234-aB3xYz", among: []) == nil, "no trusted phones means no Wi-Fi connections")
let challenge = TrustedAndroid.random(32), hash = SHA256.hash(data: Data((mine.secret + challenge).utf8))
let proof = TrustedAndroid.hex(hash) + "  -\n"
expect(mine.accepts(proof, to: challenge), "the right phone is accepted")
expect(!mine.accepts(proof, to: TrustedAndroid.random(32)), "an answer can't be used again")
expect(!mine.accepts("", to: challenge) && !mine.accepts("cat: No such file", to: challenge), "no proof, no connection")
expect(!TrustedAndroid(serial: "R5CT1234", name: "Test phone").accepts(proof, to: challenge), "another secret is refused")
expect(mine.secret.count == 64 && challenge != TrustedAndroid.random(32), "secrets and challenges are random")

let store = FileManager.default.temporaryDirectory.appending(path: "vyro-test-\(UUID().uuidString)/phones.json")
let trust = AndroidTrust(file: store)
try trust.trust(mine)
let mode = try FileManager.default.attributesOfItem(atPath: store.path)[.posixPermissions] as? Int
expect(mode == 0o600, "only this user can read the secrets")
expect(AndroidTrust(file: store).phones == [mine], "trusted phones are remembered")
trust.forget(mine.serial)
expect(AndroidTrust(file: store).phones.isEmpty, "a forgotten phone stays forgotten")
try? FileManager.default.removeItem(at: store.deletingLastPathComponent())

// Plays silence, muted, so the test makes no noise. A Mac without sound hardware skips it.
if let sound = AndroidSound(muted: true) {
    let packet = [UInt8](repeating: 0, count: 4096)
    for _ in 0..<200 { sound.play(packet) }  // Four seconds of sound at once.
    expect(sound.delay <= 150, "a burst of sound doesn't build up a delay")
    usleep(700_000)
    expect(sound.delay == 0, "waiting sound is played and released")
    sound.play([1, 2, 3])
    expect(sound.delay == 0, "a broken piece of sound is ignored")
} else {
    print("skip   no sound output here")
}
exit(failures == 0 ? 0 : 1)
