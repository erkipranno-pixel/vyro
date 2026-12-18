// The setup sheets: Set Up Wi-Fi for iPhones and for Android phones, and Use an Android Phone.
import AppKit

/// A sheet that walks through a few steps: a heading, some text and up to two buttons.
class SetupSheet: NSObject {
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 250),
                        styleMask: [.titled], backing: .buffered, defer: false)
    private let heading = NSTextField(labelWithString: "")
    private let text = NSTextField(wrappingLabelWithString: "")
    private let spinner = NSProgressIndicator()
    private let next = NSButton(title: "Continue", target: nil, action: nil)
    private let cancel = NSButton(title: "Cancel", target: nil, action: nil)
    private let linkButton = NSButton(title: "", target: nil, action: nil)
    private var address: URL?
    private weak var parent: NSWindow?
    /// Set on the last step, which has only a Done button.
    var finished = false

    override init() {
        super.init()
        heading.font = .systemFont(ofSize: 17, weight: .semibold)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        next.target = self
        next.action = #selector(pressed)
        next.keyEquivalent = "\r"
        cancel.target = self
        cancel.action = #selector(close)
        cancel.keyEquivalent = "\u{1b}"
        let buttons = NSStackView(views: [spinner, NSView(), cancel, next])
        linkButton.isBordered = false
        linkButton.contentTintColor = .linkColor
        linkButton.target = self
        linkButton.action = #selector(openLink)
        let stack = NSStackView(views: [heading, text, linkButton, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 20, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        panel.contentView = content
        text.preferredMaxLayoutWidth = 352
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            content.widthAnchor.constraint(equalToConstant: 400),
            buttons.widthAnchor.constraint(equalToConstant: 352),
        ])
    }

    /// Opens on `window`, or returns false if it already shows a sheet.
    func open(on window: NSWindow) -> Bool {
        guard window.attachedSheet == nil else { return false }
        parent = window
        finished = false
        return true
    }

    func present() { parent?.beginSheet(panel) }

    func show(_ title: String, _ message: String, button: String?, link: (String, URL)? = nil) {
        linkButton.isHidden = link == nil
        linkButton.title = link?.0 ?? ""
        address = link?.1
        heading.stringValue = title
        text.stringValue = message
        next.isHidden = button == nil
        next.title = button ?? ""
        cancel.isHidden = finished
        if button == nil { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        panel.contentView?.layoutSubtreeIfNeeded()
        if let size = panel.contentView?.fittingSize { panel.setContentSize(size) }
    }

    @objc private func openLink() { if let address { NSWorkspace.shared.open(address) } }
    @objc private func pressed() { if finished { close() } else { proceed() } }
    @objc func close() {
        parent?.endSheet(panel)
        panel.orderOut(nil)
    }

    /// The main button was pressed on any step but the last.
    func proceed() {}
}

/// Pairs the iPhone on the cable with this Mac, so it can be used wirelessly.
final class WiFiSetup: SetupSheet {
    /// The phone was paired by its owner: udid, name, model.
    var onPaired: (([String: String]) -> Void)?
    private var device: String?
    private var task: Process?

    func begin(in window: NSWindow, device: String?) {
        guard open(on: window) else { return }
        self.device = device
        show("Set Up Wi-Fi", """
            Connect your own iPhone to this Mac with a cable and unlock it.

            VYRO will pair it with this Mac and trust it for Wi-Fi. After that, whenever both are on the \
            same network, VYRO can show its screen, play its sound and control it without the cable.

            You can forget it any time in the Devices menu.
            """, button: "Continue")
        present()
    }

    override func proceed() { run() }

    override func close() {
        let running = task
        task = nil
        running?.terminate()
        super.close()
    }

    private func fail(_ message: String) { show("Couldn’t Set Up Wi-Fi", message, button: "Try Again") }

    private func run() {
        guard task == nil else { return }
        guard let task = helperProcess(["--pair"] + (device.map { ["--device", $0] } ?? [])) else {
            fail("This copy of VYRO is missing its helper.")
            return
        }
        show("Pairing…", "Looking for your iPhone on the cable…", button: nil)
        let stdout = Pipe()
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = stdout
        stdout.fileHandleForReading.readabilityHandler = { @Sendable handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                Task { @MainActor in self.ended(task) }
                return
            }
            // Each status is written and flushed as one short line.
            let lines = data.split(separator: 0x0A).map { Data($0) }
            Task { @MainActor in
                guard self.task === task else { return }
                lines.forEach(self.receive)
            }
        }
        do {
            try task.run()
            self.task = task
        } catch {
            stdout.fileHandleForReading.readabilityHandler = nil
            fail(error.localizedDescription)
        }
    }

    private func ended(_ task: Process) {
        guard self.task === task else { return }
        self.task = nil
        fail("Pairing stopped unexpectedly. Unlock the iPhone, reconnect the cable and try again.")
    }

    private func receive(_ line: Data) {
        guard let status = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let state = status["state"] as? String else { return }
        let message = status["text"] as? String ?? ""
        switch state {
        case "wait": show("Pairing…", message, button: nil)
        case "approve": show("Look at Your iPhone", message, button: nil)
        case "paired":
            task = nil
            guard let phone = (status["devices"] as? [[String: Any]])?.first?.compactMapValues({ $0 as? String }),
                  phone["udid"] != nil else { return fail("The iPhone sent no identity.") }
            succeed(phone, iosOK: status["ios_ok"] as? Bool ?? false,
                    developerMode: status["developer_mode"] as? Bool ?? false)
        default:
            task = nil
            fail(message)
        }
    }

    private func succeed(_ phone: [String: String], iosOK: Bool, developerMode: Bool) {
        let name = phone["name"] ?? "Your iPhone"
        finished = true
        onPaired?(phone)
        if !iosOK {
            show("One More Step", """
                “\(name)” is paired, but Wi-Fi needs iOS 27 or later. Update it in Settings → General → \
                Software Update. Until then, use the cable.
                """, button: "Done")
        } else if !developerMode {
            show("One More Step", """
                “\(name)” is paired. Now turn on Developer Mode on it, in Settings → Privacy & Security → \
                Developer Mode, and let it restart.

                Then unlock it and unplug the cable.
                """, button: "Done")
        } else {
            show("Wi-Fi Is Ready", """
                Unplug the cable and keep “\(name)” unlocked. VYRO will find it in a few seconds.
                """, button: "Done")
        }
    }
}

/// Gets Google's adb with the user's agreement, then explains what to do on the phone.
final class AndroidSetup: SetupSheet {
    var onInstalled: (() -> Void)?
    private var task: Task<Void, Never>?

    func begin(in window: NSWindow) {
        guard open(on: window) else { return }
        if AndroidTools.installed {
            explain()
        } else {
            show("Use an Android Phone", """
                To talk to Android phones, VYRO needs a small tool from Google called adb. It isn’t part of \
                VYRO, so it’s downloaded from Google once (about 16 MB).

                By clicking Agree and Download, you accept Google’s Android SDK licence.
                """, button: "Agree and Download", link: ("Read Google’s licence", AndroidTools.licence))
        }
        present()
    }

    override func proceed() {
        guard task == nil else { return }
        show("Downloading…", "Getting adb from Google and checking it.", button: nil)
        task = Task {
            do {
                try await AndroidTools.install()
                guard !Task.isCancelled else { AndroidTools.remove(); return }
                task = nil
                onInstalled?()
                explain()
            } catch {
                guard !Task.isCancelled else { return }
                task = nil
                show("Couldn’t Get the Tool", error.localizedDescription, button: "Try Again")
            }
        }
    }

    override func close() {
        task?.cancel()
        task = nil
        super.close()
    }

    private func explain() {
        finished = true
        show("Connect Your Android Phone", """
            1. On the phone, open Settings → About phone and tap Build number seven times.
            2. Open Settings → System → Developer options and turn on USB debugging.
            3. Connect the phone with a cable and unlock it.
            4. Tap Allow when it asks to allow USB debugging from this Mac.

            The names can differ a little between brands. USB debugging gives a computer you allow wide \
            access to the phone, so only allow your own Mac, and turn it off when you don’t need it.
            """, button: "Done")
    }
}

/// Makes the Android phone on the cable ready for Wi-Fi.
final class AndroidWiFiSheet: SetupSheet {
    var known: () -> [TrustedAndroid] = { [] }
    var browser: AndroidBrowser?
    /// The phone is ready. Saves it as trusted, or throws.
    var onReady: ((TrustedAndroid) throws -> Void)?
    private var serial = "", name = ""
    private var attempt: Attempt?

    nonisolated private final class Attempt: @unchecked Sendable {
        private let lock = NSLock()
        private var ended = false
        var cancelled: Bool { lock.withLock { ended } }
        func cancel() { lock.withLock { ended = true } }
    }

    func begin(in window: NSWindow, serial: String, name: String) {
        guard open(on: window) else { return }
        self.serial = serial
        self.name = name
        show("Set Up Wi-Fi", """
            VYRO will turn on Wireless debugging on “\(name)” and trust the phone for Wi-Fi. Keep the cable \
            connected, and put the phone on the same Wi-Fi as this Mac.

            After that, VYRO can show and control it without the cable. The connection is encrypted, and \
            VYRO checks each time that it’s really your phone.

            You can forget it any time in the Devices menu.
            """, button: "Continue")
        present()
    }

    override func proceed() {
        guard attempt == nil, let browser else { return }
        let attempt = Attempt(), serial = serial, name = name, known = known()
        self.attempt = attempt
        show("Setting Up…", "Getting “\(name)” ready. Keep it unlocked.", button: nil)
        Thread.detachNewThread {
            let result = Result {
                try AndroidWiFiSetup.run(serial: serial, name: name, known: known, browser: browser) {
                    attempt.cancelled
                } askOwner: {
                    Task { @MainActor in self.askOwner(attempt) }
                }
            }
            Task { @MainActor in self.ended(attempt, result) }
        }
    }

    private func askOwner(_ attempt: Attempt) {
        guard self.attempt === attempt else { return }
        show("Look at Your Phone", """
            Your phone asks whether to allow wireless debugging on this network.

            If it’s your own network, tick “Always allow on this network”. Then tap Allow.
            """, button: nil)
    }

    private func ended(_ attempt: Attempt, _ result: Result<TrustedAndroid, Error>) {
        guard self.attempt === attempt else { return }
        self.attempt = nil
        do {
            try onReady?(result.get())
            finished = true
            show("Wi-Fi Is Ready", """
                Unplug the cable, and “\(name)” comes back over Wi-Fi in a few seconds.

                If it doesn’t appear another day, check that Wireless debugging is still on in the phone’s \
                Developer options. Some phones turn it off when they restart or change networks.
                """, button: "Done")
        } catch {
            show("Couldn’t Set Up Wi-Fi", error.localizedDescription, button: "Try Again")
        }
    }

    override func close() {
        attempt?.cancel()
        attempt = nil
        super.close()
    }
}
