// Set Up Wi-Fi: pairs the iPhone on the cable with this Mac, so it can be used wirelessly.
import AppKit

final class WiFiSetup: NSObject {
    /// The phone was paired by its owner: udid, name, model.
    var onPaired: (([String: String]) -> Void)?
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 250),
                                styleMask: [.titled], backing: .buffered, defer: false)
    private let heading = NSTextField(labelWithString: "")
    private let text = NSTextField(wrappingLabelWithString: "")
    private let spinner = NSProgressIndicator()
    private let next = NSButton(title: "Continue", target: nil, action: nil)
    private let cancel = NSButton(title: "Cancel", target: nil, action: nil)
    private weak var parent: NSWindow?
    private var device: String?
    private var task: Process?
    private var finished = false

    override init() {
        super.init()
        heading.font = .systemFont(ofSize: 17, weight: .semibold)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        next.target = self
        next.action = #selector(proceed)
        next.keyEquivalent = "\r"
        cancel.target = self
        cancel.action = #selector(close)
        cancel.keyEquivalent = "\u{1b}"
        let buttons = NSStackView(views: [spinner, NSView(), cancel, next])
        let stack = NSStackView(views: [heading, text, buttons])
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

    func begin(in window: NSWindow, device: String?) {
        guard window.attachedSheet == nil else { return }
        parent = window
        self.device = device
        finished = false
        show("Set Up Wi-Fi", """
            Connect your own iPhone to this Mac with a cable and unlock it.

            VYRO will pair it with this Mac and trust it for Wi-Fi. After that, whenever both are on the \
            same network, VYRO can show its screen, play its sound and control it without the cable.

            You can forget it any time in the Devices menu.
            """, button: "Continue")
        window.beginSheet(panel)
    }

    private func show(_ title: String, _ message: String, button: String?) {
        heading.stringValue = title
        text.stringValue = message
        next.isHidden = button == nil
        next.title = button ?? ""
        cancel.isHidden = finished
        if button == nil { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        panel.contentView?.layoutSubtreeIfNeeded()
        if let size = panel.contentView?.fittingSize { panel.setContentSize(size) }
    }

    @objc private func proceed() { if finished { close() } else { run() } }

    @objc private func close() {
        let running = task
        task = nil
        running?.terminate()
        parent?.endSheet(panel)
        panel.orderOut(nil)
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
