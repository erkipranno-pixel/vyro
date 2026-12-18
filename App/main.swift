// VYRO: shows and controls an iPhone or Android phone from a Mac window, over USB or Wi-Fi.
import AppKit
import AVFoundation
import CoreMediaIO

/// Owns the capture session. All session work runs on one serial queue, because
/// starting and stopping a session blocks and would freeze the window.
nonisolated final class Mirror: @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "VYRO.session")
    private let audio = AVCaptureAudioPreviewOutput()

    func start(deviceID: String, withAudio: Bool, muted: Bool,
               onFailure: @escaping @Sendable (String) -> Void) {
        queue.async { [self] in
            tearDown()
            guard let device = AVCaptureDevice(uniqueID: deviceID) else {
                onFailure("The iPhone disconnected.")
                return
            }
            do {
                let input = try AVCaptureDeviceInput(device: device)
                session.beginConfiguration()
                guard session.canAddInput(input) else {
                    session.commitConfiguration()
                    onFailure("macOS refused this device as a screen source.")
                    return
                }
                session.addInput(input)
                audio.volume = muted ? 0 : 1
                if withAudio, session.canAddOutput(audio) { session.addOutput(audio) }
                session.commitConfiguration()
                session.startRunning()
            } catch {
                onFailure(error.localizedDescription)
            }
        }
    }

    func stop() { queue.async { [self] in tearDown() } }

    func setMuted(_ muted: Bool) { queue.async { [self] in audio.volume = muted ? 0 : 1 } }

    private func tearDown() {
        if session.isRunning { session.stopRunning() }
        session.beginConfiguration()
        session.inputs.forEach(session.removeInput)
        session.outputs.forEach(session.removeOutput)
        session.commitConfiguration()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {
    private let mirror = Mirror()
    private let trust = TrustStore()
    /// Set after the user declines a phone, so VYRO stops looking until they press Reconnect.
    private var wirelessPaused = false
    private let devicesMenu = NSMenu(title: "Devices")
    private let controller = Controller()
    private let wifi = WirelessVideo()
    private let setup = WiFiSetup()
    private let androidSetup = AndroidSetup()
    private let androidFinder = AndroidFinder()
    /// The Android phone being shown, if any.
    private var android: AndroidSession?
    private var androidConnection: UUID?
    /// An Android phone is on the cable, ready or not, so don't go looking for an iPhone on Wi-Fi.
    private var androidPresent = false
    /// True while showing the phone over Wi-Fi rather than the cable.
    private var wireless = false
    /// Seconds without a cable before trying Wi-Fi.
    private var cableMissing = 0
    private var phoneView: PhoneView!
    private var controlOn = true
    private var window: NSWindow!
    private var previewLayer: AVCaptureVideoPreviewLayer!
    private let label = NSTextField(wrappingLabelWithString: "")
    private var discovery: AVCaptureDevice.DiscoverySession?
    /// Permissions have been asked and VYRO is looking for phones.
    private var started = false
    private var timer: Timer?
    private var currentID: String?
    private var videoSize = CGSize.zero
    private var audioAllowed = false
    private var muted = false

    private let waiting = """
        Waiting for your iPhone…

        1. Connect it to this Mac with a USB cable
        2. Unlock it
        3. Tap “Trust” if it asks

        Android phone? Choose Devices → Use an Android Phone.
        """

    private let searching = """
        Looking for your iPhone on Wi-Fi…

        Keep it unlocked and on the same Wi-Fi as this Mac, or connect it with a USB cable.

        First time? Choose Devices → Set Up Wi-Fi.
        """

    private let notConnected = """
        Not connected.

        VYRO only connects over Wi-Fi to an iPhone you trust. Connect yours with a USB cable, \
        or press ⌘R to look on Wi-Fi again.
        """

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        buildWindow()
        controller.onStatus = { [unowned self] in window.subtitle = $0 }
        controller.trusted = { [unowned self] in trust.environmentValue }
        controller.onUntrusted = { [unowned self] devices in found(untrusted: devices) }
        controller.onStream = { [unowned self] port, password in
            if wireless { wifi.start(port: port, password: password) }
        }
        setup.onPaired = { [unowned self] phone in
            guard let udid = phone["udid"] else { return }
            trust.trust(udid: udid, name: phone["name"] ?? "iPhone", model: phone["model"] ?? "")
            trust.wirelessEnabled = true
            wirelessPaused = false
        }
        wifi.onSize = { [unowned self] size, rotation in
            phoneView.rotation = rotation
            videoChanged(to: size)
        }
        wifi.onEnd = { [unowned self] in
            // The helper restarts by itself and sends a new address.
            if wireless { show(searching) }
        }
        observeSession()
        NSApp.activate()
        Task { await begin() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) {
        wifi.stop()
        android?.stop()
        controller.stop()
        mirror.stop()
        android?.waitUntilStopped()
        androidFinder.quit()
    }

    // MARK: Connecting

    private func begin() async {
        show("Asking for permission…\n\nmacOS treats an iPhone screen as a camera, so click Allow.")
        // USB mirroring needs it; Wi-Fi does not, so carry on either way.
        let cameraAllowed = await AVCaptureDevice.requestAccess(for: .video)
        // Used only for the phone's sound over USB; mirroring still works if it is refused.
        audioAllowed = cameraAllowed ? await AVCaptureDevice.requestAccess(for: .audio) : false

        if cameraAllowed, allowScreenCaptureDevices() == noErr {
            discovery = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.external], mediaType: .muxed, position: .unspecified)
            show(waiting)
        } else {
            show("""
                USB mirroring needs Camera permission: macOS treats an iPhone screen as a camera.

                Turn it on in System Settings → Privacy & Security → Camera, then reopen VYRO. \
                Wi-Fi works without it.
                """)
        }
        started = true
        refresh()
        // The phone can take several seconds to appear after plugging in or unlocking.
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated { self.refresh() }
        }
    }

    /// USB iPhone screens stay hidden from AVFoundation until a process opts in.
    private func allowScreenCaptureDevices() -> OSStatus {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var allow: UInt32 = 1
        return CMIOObjectSetPropertyData(
            CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil,
            UInt32(MemoryLayout<UInt32>.size), &allow)
    }

    private func refresh() {
        if android != nil { return }  // Its session says when it ends.
        let devices = discovery?.devices ?? []
        if let id = currentID, devices.contains(where: { $0.uniqueID == id }) { return }

        guard let device = devices.first else {
            if currentID != nil {
                currentID = nil
                mirror.stop()
                controller.stop()
                window.title = "VYRO"
                window.subtitle = ""
                show(waiting)
                cableMissing = 0
            }
            lookForAndroid()
            // The cable takes a moment to show up after launch or unlocking.
            cableMissing += 1
            if !androidPresent, !wireless, !wirelessPaused, trust.wirelessEnabled, cableMissing >= 3 { startWireless() }
            return
        }
        cableMissing = 0
        if wireless { stopWireless() }
        currentID = device.uniqueID
        videoSize = .zero
        window.title = device.localizedName
        show("Connecting to \(device.localizedName)…\n\nKeep it unlocked.")
        if controlOn { controller.start(device: device.uniqueID) }
        mirror.start(deviceID: device.uniqueID, withAudio: audioAllowed, muted: muted) { message in
            Task { @MainActor in self.show("Couldn’t start mirroring.\n\n\(message)\n\nPress ⌘R to retry.") }
        }
    }

    private func lookForAndroid() {
        guard AndroidTools.installed else { return }
        androidFinder.look { [unowned self] phones in
            guard android == nil, currentID == nil else { return }
            guard let phones else {
                window.subtitle = "Google’s adb was changed. Remove Android support and add it again."
                return
            }
            let was = androidPresent
            androidPresent = !phones.isEmpty
            if let phone = phones.first(where: { $0.state == "device" }) {
                start(android: phone)
            } else if androidPresent {
                if wireless { stopWireless() }
                show("""
                    Android phone found.

                    Unlock it and tap “Allow” when it asks to allow USB debugging from this Mac.
                    """)
            } else if was {
                cableMissing = 0
                show(waiting)
            }
        }
    }

    private func start(android phone: AndroidPhone) {
        if wireless { stopWireless() }
        videoSize = .zero
        phoneView.rotation = 0
        window.title = "Android phone"
        show("Connecting to your Android phone…\n\nKeep it unlocked.")
        let connection = UUID()  // Ignores late messages from a connection already replaced.
        androidConnection = connection
        let session = AndroidSession(serial: phone.serial, renderer: wifi.renderer,
                                     muted: muted) { [unowned self] name in
            guard let android, androidConnection == connection else { return }
            window.title = name
            controller.inputEnabled = controlOn
            controller.attach(android)
        } onSize: { [unowned self] size in
            if androidConnection == connection { videoChanged(to: size) }
        } onEnd: { [unowned self] problem in
            guard androidConnection == connection else { return }
            stopAndroid()
            show(problem ?? waiting)
        }
        android = session
        session.start()
    }

    private func stopAndroid() {
        android?.stop()
        android = nil
        androidConnection = nil
        androidPresent = false
        cableMissing = 0
        controller.stop()
        wifi.stop()
        window.title = "VYRO"
        window.subtitle = ""
    }

    private func startWireless() {
        wireless = true
        videoSize = .zero
        window.title = "iPhone · Wi-Fi"
        window.subtitle = ""
        show(searching)
        controller.start(wireless: true)
    }

    private func stopWireless() {
        wireless = false
        wifi.stop()
        controller.stop()
        phoneView.rotation = 0
        window.title = "VYRO"
        window.subtitle = ""
    }

    /// The helper found phones on the network that are not trusted, and connected to none.
    private func found(untrusted devices: [[String: String]]) {
        guard wireless, window.attachedSheet == nil, let device = devices.first,
              let udid = device["udid"] else { return }
        let name = device["name"] ?? "iPhone"
        askToTrust(name: name, model: device["model"] ?? "", udid: udid, in: window) { [unowned self] yes in
            guard wireless else { return }
            if yes {
                trust.trust(udid: udid, name: name, model: device["model"] ?? "")
                controller.start(wireless: true)
            } else {
                stopWireless()
                wirelessPaused = true
                show(notConnected)
            }
        }
    }

    private func observeSession() {
        let center = NotificationCenter.default
        // Fires with the first frame and again whenever the phone rotates.
        center.addObserver(forName: AVCaptureInput.Port.formatDescriptionDidChangeNotification,
                           object: nil, queue: .main) { note in
            guard let port = note.object as? AVCaptureInput.Port,
                  let format = port.formatDescription,
                  CMFormatDescriptionGetMediaType(format) == kCMMediaType_Video else { return }
            let size = CMVideoFormatDescriptionGetDimensions(format)
            MainActor.assumeIsolated {
                self.videoChanged(to: CGSize(width: Int(size.width), height: Int(size.height)))
            }
        }
        center.addObserver(forName: AVCaptureSession.runtimeErrorNotification,
                           object: mirror.session, queue: .main) { note in
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
            let message = error?.localizedDescription ?? "Unknown capture error."
            MainActor.assumeIsolated {
                self.show("Mirroring stopped.\n\n\(message)\n\nPress ⌘R to retry.")
            }
        }
    }

    // MARK: Window

    private func show(_ message: String) {
        label.stringValue = message
        label.isHidden = false
        previewLayer.isHidden = true
        wifi.layer.isHidden = true
    }

    private func videoChanged(to size: CGSize) {
        guard currentID != nil || wireless || android != nil, size.width > 0, size.height > 0 else { return }
        label.isHidden = true
        let drawn = wireless || android != nil  // Frames VYRO decodes, not a capture device.
        previewLayer.isHidden = drawn
        wifi.layer.isHidden = !drawn
        guard size != videoSize else { return }
        videoSize = size
        phoneView.videoSize = size
        controller.setLandscape(size.width > size.height)
        window.contentAspectRatio = size
        fitWindow()
    }

    /// Resizes around the window's centre so it matches the phone's shape.
    private func fitWindow() {
        guard !window.styleMask.contains(.fullScreen),
              let area = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        let scale = min(area.width * 0.8 / videoSize.width, area.height * 0.85 / videoSize.height)
        let content = NSRect(x: 0, y: 0, width: videoSize.width * scale, height: videoSize.height * scale)
        var frame = window.frameRect(forContentRect: content)
        frame.origin.x = min(max(window.frame.midX - frame.width / 2, area.minX), area.maxX - frame.width)
        frame.origin.y = min(max(window.frame.midY - frame.height / 2, area.minY), area.maxY - frame.height)
        window.setFrame(frame, display: true, animate: true)
    }

    private func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 720),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "VYRO"
        window.isReleasedWhenClosed = false
        window.collectionBehavior = .fullScreenPrimary
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = .black
        window.contentMinSize = NSSize(width: 160, height: 160)

        phoneView = PhoneView(controller: controller)
        let content: NSView = phoneView
        window.contentView = content
        window.initialFirstResponder = content

        previewLayer = AVCaptureVideoPreviewLayer(session: mirror.session)
        previewLayer.videoGravity = .resizeAspect
        previewLayer.frame = content.bounds
        previewLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        content.layer?.addSublayer(previewLayer)

        wifi.layer.videoGravity = .resizeAspect
        wifi.layer.isHidden = true
        content.layer?.addSublayer(wifi.layer)
        phoneView.wirelessLayer = wifi.layer

        label.alignment = .center
        label.font = .systemFont(ofSize: 15)
        label.textColor = .white
        label.isSelectable = false
        label.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            label.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
        ])
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: Menu

    private func buildMenu() {
        let main = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let holder = NSMenuItem()
            holder.submenu = menu
            main.addItem(holder)
        }
        func item(_ title: String, _ action: Selector, _ key: String, target: AnyObject? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = target
            return item
        }
        let fullScreen = item("Toggle Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f")
        fullScreen.keyEquivalentModifierMask = [.command, .control]
        add("VYRO", [
            item("About VYRO", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""),
            .separator(),
            item("Hide VYRO", #selector(NSApplication.hide(_:)), "h"),
            item("Quit VYRO", #selector(NSApplication.terminate(_:)), "q"),
        ])
        add("Phone", [
            item("Home", #selector(goHome), "1", target: self),
            item("App Switcher", #selector(openSwitcher), "2", target: self),
            item("Back (Android)", #selector(goBack), "[", target: self),
            item("Volume Up", #selector(volumeUp), "=", target: self),
            item("Volume Down", #selector(volumeDown), "-", target: self),
            .separator(),
            item("Allow Control from This Mac", #selector(toggleControl), "", target: self),
        ])
        let devices = NSMenuItem()
        devices.submenu = devicesMenu
        devicesMenu.delegate = self
        main.addItem(devices)
        add("View", [
            item("Reconnect", #selector(reconnect), "r", target: self),
            item("Mute Phone Sound", #selector(toggleMute), "m", target: self),
            item("Keep on Top", #selector(toggleOnTop), "t", target: self),
            fullScreen,
        ])
        NSApp.mainMenu = main
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(reconnect): return started
        case #selector(goHome), #selector(openSwitcher), #selector(volumeUp), #selector(volumeDown):
            return controller.ready
        case #selector(goBack): return controller.ready && android != nil
        case #selector(toggleControl): item.state = controlOn ? .on : .off
        case #selector(toggleMute):
            item.state = muted ? .on : .off
            return android != nil || audioAllowed || wireless
        case #selector(toggleOnTop): item.state = window.level == .floating ? .on : .off
        case #selector(toggleWireless): item.state = trust.wirelessEnabled ? .on : .off
        default: break
        }
        return true
    }

    // MARK: Devices

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === devicesMenu else { return }
        menu.removeAllItems()
        let wifi = NSMenuItem(title: "Connect over Wi-Fi", action: #selector(toggleWireless), keyEquivalent: "")
        wifi.target = self
        menu.addItem(wifi)
        let setUp = NSMenuItem(title: "Set Up Wi-Fi…", action: #selector(setUpWiFi), keyEquivalent: "")
        setUp.target = self
        menu.addItem(setUp)
        menu.addItem(.separator())
        let list = trust.devices
        menu.addItem(NSMenuItem.sectionHeader(title: list.isEmpty ? "No trusted iPhones yet" : "Trusted for Wi-Fi"))
        for device in list {
            let item = NSMenuItem(title: "Forget “\(device.name)”", action: #selector(forgetDevice), keyEquivalent: "")
            item.target = self
            item.representedObject = device.udid
            item.toolTip = "Trusted \(device.added.formatted(date: .abbreviated, time: .omitted))"
            menu.addItem(item)
        }
        if list.count > 1 {
            let all = NSMenuItem(title: "Forget All", action: #selector(forgetAll), keyEquivalent: "")
            all.target = self
            menu.addItem(all)
        }
        menu.addItem(.separator())
        let use = NSMenuItem(title: "Use an Android Phone…", action: #selector(useAndroid), keyEquivalent: "")
        use.target = self
        menu.addItem(use)
        if AndroidTools.installed {
            let remove = NSMenuItem(title: "Remove Android Support", action: #selector(removeAndroid), keyEquivalent: "")
            remove.target = self
            remove.toolTip = "Deletes Google’s adb, which VYRO downloaded."
            menu.addItem(remove)
        }
    }

    @objc private func toggleWireless() {
        trust.wirelessEnabled.toggle()
        if !trust.wirelessEnabled, wireless {
            stopWireless()
            show(waiting)
        }
    }

    @objc private func setUpWiFi() { setup.begin(in: window, device: currentID) }

    @objc private func useAndroid() { androidSetup.begin(in: window) }

    @objc private func removeAndroid() {
        if android != nil {
            stopAndroid()
            show(waiting)
        }
        androidFinder.quit()
        AndroidTools.remove()
        androidPresent = false
    }

    @objc private func forgetDevice(_ sender: NSMenuItem) {
        guard let udid = sender.representedObject as? String else { return }
        trust.forget(udid)
        if wireless { reconnect() }  // Drop the link if it was to this phone.
    }

    @objc private func forgetAll() {
        trust.forgetAll()
        if wireless { reconnect() }
    }

    @objc private func reconnect() {
        wirelessPaused = false
        currentID = nil
        mirror.stop()
        if wireless { stopWireless() }
        if android != nil { stopAndroid() }
        controller.stop()
        cableMissing = 0
        show(waiting)
        refresh()
    }

    @objc private func goHome() { controller.button("home") }
    @objc private func goBack() { controller.button("back") }
    @objc private func openSwitcher() { controller.button("home", count: 2) }
    @objc private func volumeUp() { controller.button("volume-up") }
    @objc private func volumeDown() { controller.button("volume-down") }

    @objc private func toggleControl() {
        controlOn.toggle()
        controller.inputEnabled = controlOn
        if wireless || android != nil {
            controller.refreshStatus()  // Over Wi-Fi the helper also carries the picture.
        } else if controlOn, currentID != nil {
            controller.start()
        } else {
            controller.stop()
            window.subtitle = controlOn ? "" : "View only"
        }
    }

    @objc private func toggleMute() {
        muted.toggle()
        mirror.setMuted(muted)
        controller.setMuted(muted)
        android?.setMuted(muted)  // Also while it is still connecting.
    }

    @objc private func toggleOnTop() {
        window.level = window.level == .floating ? .normal : .floating
    }
}

// Writing to a control helper that just exited must fail quietly, not kill the app.
signal(SIGPIPE, SIG_IGN)

let delegate = AppDelegate()
NSApplication.shared.delegate = delegate
NSApp.setActivationPolicy(.regular)
NSApp.run()
