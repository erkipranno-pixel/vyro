// Sends mouse, trackpad and keyboard input to the iPhone through VYRO's helper.
import AppKit
import AVFoundation

/// The bundled helper, ready to launch, or nil if this copy of the app lacks it.
func helperProcess(_ arguments: [String], trusted: String = "") -> Process? {
    guard let resources = Bundle.main.resourceURL else { return nil }
    let python = resources.appending(path: "python/bin/python3")
    let script = resources.appending(path: "helper/vyro_helper.py")
    guard FileManager.default.isExecutableFile(atPath: python.path),
          FileManager.default.fileExists(atPath: script.path) else { return nil }
    let task = Process()
    task.executableURL = python
    // Isolated mode: Python ignores PYTHON* variables, the user's own packages and the
    // current folder, so nothing outside the signed app can change what the helper runs.
    task.arguments = ["-I", "-B", script.path] + arguments
    var environment = ProcessInfo.processInfo.environment.filter {
        !$0.key.hasPrefix("PYTHON") && !$0.key.hasPrefix("DYLD_")
    }
    environment["VYRO_TRUSTED"] = trusted
    task.environment = environment
    return task
}

/// Runs the control helper and restarts it while an iPhone is connected.
final class Controller {
    private(set) var ready = false
    /// Off = view only; the helper keeps running, because over Wi-Fi it also carries the picture.
    var inputEnabled = true
    var onStatus: ((String) -> Void)?
    /// The Wi-Fi picture is ready on this local port, behind this password.
    var onStream: ((Int, String) -> Void)?
    /// Phones found on Wi-Fi that the user has not trusted yet: udid, name, model.
    var onUntrusted: (([[String: String]]) -> Void)?
    /// Comma-separated UDIDs of trusted phones, read at each launch.
    var trusted: () -> String = { "" }
    /// Set while an Android phone is shown: input goes to it instead of the iPhone helper.
    private(set) var android: AndroidSession?
    private var process: Process?
    private var input: FileHandle?
    private var wanted = false
    private var wireless = false
    private var landscape = false
    private var muted = false
    private var device: String?

    func start(wireless: Bool = false, device: String? = nil) {
        if process != nil, wireless != self.wireless || device != self.device { stop() }
        self.wireless = wireless
        self.device = device
        wanted = true
        launch()
    }

    func attach(_ session: AndroidSession) {
        stop()
        android = session
        ready = true
        refreshStatus()
    }

    func stop() {
        android = nil
        wanted = false
        ready = false
        try? input?.close()  // The helper exits when its input closes.
        input = nil
        process?.terminate()
        process = nil
    }

    func setLandscape(_ value: Bool) {
        landscape = value
        send(["do": "landscape", "value": value])
    }

    func setMuted(_ value: Bool) {
        muted = value
        send(["do": "mute", "value": value])
    }

    private var accepting: Bool { ready && inputEnabled }

    func touch(_ phase: String, _ point: CGPoint, edge: Int = 0) {
        guard accepting else { return }
        if let android { return android.touch(phase == "down" ? 0 : phase == "up" ? 1 : 2, point) }
        send(["do": "touch", "phase": phase, "x": Double(point.x), "y": Double(point.y), "edge": edge])
    }

    func type(_ text: String) {
        guard accepting else { return }
        if let android { return android.send(AndroidMessage.text(text)) }
        send(["do": "text", "text": text])
    }

    func key(_ usages: [Int]) {
        guard accepting else { return }
        if let android {
            guard let code = usages.last.flatMap(AndroidMessage.code) else { return }
            return android.send(AndroidMessage.key(code, shifted: usages.count > 1))
        }
        send(["do": "key", "usages": usages])
    }

    func button(_ name: String, count: Int = 1) {
        guard accepting else { return }
        if let android {
            let codes = ["home": count > 1 ? AndroidMessage.recents : AndroidMessage.home, "back": AndroidMessage.back,
                         "volume-up": AndroidMessage.volumeUp, "volume-down": AndroidMessage.volumeDown]
            if let code = codes[name] { android.send(AndroidMessage.key(code)) }
            return
        }
        send(["do": "button", "name": name, "count": count])
    }

    private func send(_ command: [String: Any]) {
        guard let input, var data = try? JSONSerialization.data(withJSONObject: command) else { return }
        data.append(0x0A)
        try? input.write(contentsOf: data)
    }

    private func launch() {
        guard wanted, process == nil else { return }
        let arguments = (wireless ? ["--wireless"] : []) + (device.map { ["--device", $0] } ?? [])
        guard let task = helperProcess(arguments, trusted: trusted()) else {
            onStatus?("View only: this copy of VYRO is missing its helper")
            return
        }
        let stdin = Pipe(), stdout = Pipe()
        task.standardInput = stdin
        task.standardOutput = stdout
        stdout.fileHandleForReading.readabilityHandler = { @Sendable handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            // Each status is written and flushed as one short line.
            let lines = data.split(separator: 0x0A).map { Data($0) }
            Task { @MainActor in
                guard self.process === task else { return }
                lines.forEach(self.receive)
            }
        }
        task.terminationHandler = { @Sendable _ in
            Task { @MainActor in self.ended(task) }
        }
        do {
            try task.run()
        } catch {
            onStatus?("View only: \(error.localizedDescription)")
            return
        }
        process = task
        input = stdin.fileHandleForWriting
        setLandscape(landscape)
        setMuted(muted)
    }

    private func receive(_ line: Data) {
        guard let status = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let state = status["state"] as? String else { return }
        if state == "stream", let port = status["port"] as? Int, let password = status["password"] as? String {
            onStream?(port, password)
            return
        }
        if state == "untrusted" {
            // Wait for the user's answer instead of asking again every few seconds.
            stop()
            let devices = (status["devices"] as? [[String: Any]] ?? []).map {
                $0.compactMapValues { $0 as? String }
            }
            onUntrusted?(devices.filter { $0["udid"] != nil })
            return
        }
        ready = state == "ready"
        refreshStatus(status["text"] as? String ?? "")
    }

    func refreshStatus(_ text: String = "") {
        if ready {
            onStatus?(inputEnabled ? "Click, scroll and type to control" : "View only")
        } else {
            onStatus?(text)
        }
    }

    private func ended(_ task: Process) {
        guard process === task else { return }
        process = nil
        input = nil
        if ready { onStatus?("Reconnecting control…") }
        ready = false
        // Covers unplugging, and Developer Mode being switched on while the app is open.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self.launch() }
    }
}

/// Shows the phone and turns Mac input on top of it into touches and keys.
final class PhoneView: NSView {
    let controller: Controller
    var videoSize = CGSize.zero
    /// The Wi-Fi picture, turned upright by `rotation` degrees clockwise.
    var wirelessLayer: CALayer?
    var rotation = 0 { didSet { needsLayout = true } }
    private var touching = false
    private var edge = 0
    private var scrollStart = CGPoint.zero
    private var scrollPoint: CGPoint?
    private var scrollTouching = false
    private var scrollEnd: DispatchWorkItem?

    /// How close to the screen edge a drag must start to count as a system swipe.
    private let edgeMargin = 0.025

    init(controller: Controller) {
        self.controller = controller
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        guard let wirelessLayer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let turned = rotation % 180 != 0
        wirelessLayer.bounds = CGRect(x: 0, y: 0, width: turned ? bounds.height : bounds.width,
                                      height: turned ? bounds.width : bounds.height)
        wirelessLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        wirelessLayer.setAffineTransform(CGAffineTransform(rotationAngle: -CGFloat(rotation) * .pi / 180))
        CATransaction.commit()
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Position on the phone screen as 0...1 from the top left, or nil outside it.
    private func phonePoint(_ event: NSEvent, clamped: Bool = false) -> CGPoint? {
        guard videoSize.width > 0 else { return nil }
        let screen = AVMakeRect(aspectRatio: videoSize, insideRect: bounds)
        let point = convert(event.locationInWindow, from: nil)
        guard screen.width > 0, clamped || screen.contains(point) else { return nil }
        return CGPoint(x: min(max((point.x - screen.minX) / screen.width, 0), 1),
                       y: min(max(1 - (point.y - screen.minY) / screen.height, 0), 1))
    }

    // MARK: Click and drag

    override func mouseDown(with event: NSEvent) {
        guard controller.ready, controller.inputEnabled, let point = phonePoint(event) else { return }
        finishScroll()
        // Portrait only: edges are numbered for the upright panel.
        edge = 0
        if videoSize.height > videoSize.width {
            if point.y > 1 - edgeMargin { edge = 3 } else if point.y < edgeMargin { edge = 1 }
        }
        touching = true
        controller.touch("down", point, edge: edge)
    }

    override func mouseDragged(with event: NSEvent) {
        guard touching, let point = phonePoint(event, clamped: true) else { return }
        controller.touch("move", point, edge: edge)
    }

    override func mouseUp(with event: NSEvent) {
        guard touching, let point = phonePoint(event, clamped: true) else { return }
        touching = false
        controller.touch("up", point, edge: edge)
    }

    // MARK: Scroll (sent as a finger drag; iOS adds its own momentum)

    override func scrollWheel(with event: NSEvent) {
        guard controller.ready, controller.inputEnabled, !touching, event.momentumPhase.isEmpty else { return }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            finishScroll()
            return
        }
        guard event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 else { return }
        let screen = AVMakeRect(aspectRatio: videoSize, insideRect: bounds)
        guard screen.width > 0 else { return }
        if scrollPoint == nil {
            // Stay off the edges so a scroll never becomes a system swipe.
            guard let start = phonePoint(event) else { return }
            scrollStart = CGPoint(x: min(max(start.x, 0.08), 0.92), y: min(max(start.y, 0.12), 0.88))
            scrollPoint = scrollStart
        }
        guard var point = scrollPoint else { return }
        let speed: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
        let x = point.x + event.scrollingDeltaX * speed / screen.width
        let y = point.y + event.scrollingDeltaY * speed / screen.height
        point = CGPoint(x: min(max(x, 0.04), 0.96), y: min(max(y, 0.06), 0.94))
        scrollPoint = point
        if !scrollTouching {
            // A finger that barely moves counts as a tap, so wait for a clear movement.
            let moved = hypot((point.x - scrollStart.x) * screen.width, (point.y - scrollStart.y) * screen.height)
            if moved >= 10 {
                scrollTouching = true
                controller.touch("down", scrollStart)
            }
        }
        if scrollTouching { controller.touch("move", point) }
        if point.x != x || point.y != y {
            finishScroll()  // Ran out of room; the next event starts again under the pointer.
            return
        }

        // Plain mouse wheels never report an end.
        scrollEnd?.cancel()
        let end = DispatchWorkItem { self.finishScroll() }
        scrollEnd = end
        DispatchQueue.main.asyncAfter(deadline: .now() + (event.phase.isEmpty ? 0.12 : 1), execute: end)
    }

    private func finishScroll() {
        scrollEnd?.cancel()
        scrollEnd = nil
        guard let point = scrollPoint else { return }
        scrollPoint = nil
        if scrollTouching { controller.touch("up", point) }
        scrollTouching = false
    }

    // MARK: Keyboard

    /// Mac key codes for keys without a printable character, as USB HID usages.
    private let specialKeys: [UInt16: Int] = [
        36: 0x28, 76: 0x28, 53: 0x29, 51: 0x2A, 48: 0x2B, 117: 0x4C,
        124: 0x4F, 123: 0x50, 125: 0x51, 126: 0x52,
    ]

    override func keyDown(with event: NSEvent) {
        guard controller.ready, controller.inputEnabled else { return super.keyDown(with: event) }
        if let usage = specialKeys[event.keyCode] {
            controller.key((event.modifierFlags.contains(.shift) ? [0xE1] : []) + [usage])
        } else if let text = event.characters, !text.isEmpty,
                  text.unicodeScalars.allSatisfy({ (0x20...0x7E).contains($0.value) }) {
            controller.type(text)
        } else {
            NSSound.beep()  // Only US-keyboard characters can be sent.
        }
    }
}
