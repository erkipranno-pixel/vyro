"""VYRO helper: connects to the iPhone and carries input (and, over Wi-Fi, picture and sound).

The VYRO app starts this with the bundled Python in isolated mode and writes one JSON
command per line to stdin. Status goes back on stdout, one JSON object per line:
{"state": "ready" | "wait" | "off" | "none" | "untrusted" | "stream", ...}.
It exits when stdin closes. Control and Wi-Fi need iOS 27+ with Developer Mode on.

Over USB the app shows the screen itself and this only sends input.

With --wireless this connects through the encrypted tunnel macOS keeps with paired
phones, but only to a phone the user trusted in VYRO (VYRO_TRUSTED, comma-separated
UDIDs). It serves the decoded screen on 127.0.0.1 behind a one-time password and
plays the phone's sound. The phone allows one such connection, so everything shares it.
"""
import warnings

warnings.filterwarnings("ignore")

import array  # noqa: E402
import asyncio  # noqa: E402
import json  # noqa: E402
import math  # noqa: E402
import os  # noqa: E402
import secrets  # noqa: E402
import socket  # noqa: E402
import sys  # noqa: E402
import threading  # noqa: E402
import time  # noqa: E402

DEBUG = os.environ.get("VYRO_DEBUG") == "1"
LOG_DIR = os.path.expanduser("~/Library/Logs/VYRO")
LOG_PATH = os.path.join(LOG_DIR, "helper.log")

# Edge-swipe numbering of the upright panel, and HID usages of the phone's buttons.
BUTTONS = {"home": (0x0C, 0x40), "volume-up": (0x0C, 0xE9), "volume-down": (0x0C, 0xEA)}
PHASE_NAMES = ("down", "move", "up")
# The virtual keyboard hides the phone's on-screen one, so let go of it when idle.
KEYBOARD_IDLE_SECONDS = 15
# Longest jump of a moving finger, as a fraction of the screen, and the most points to add.
MAX_STEP = 0.025
MAX_STEPS = 12
MAX_TEXT = 2000
# How long to wait for the owner to approve pairing on the phone.
PAIRING_SECONDS = 120
# macOS socket option that ties a socket to one network interface (netinet6/in6.h).
IPV6_BOUND_IF = 125


def report(state, text="", **extra):
    print(json.dumps({"state": state, "text": text, **extra}), flush=True)


def log(message):
    print(f"{time.strftime('%H:%M:%S')} {message}", file=sys.stderr, flush=True)


# ---------------------------------------------------------------------------
# Pure helpers (unit-tested in Helper/tests)


def normalize_udid(udid):
    return (udid or "").strip().replace("-", "").upper()


def trusted_udids(environ=os.environ):
    return {normalize_udid(u) for u in environ.get("VYRO_TRUSTED", "").split(",") if u.strip()}


def usable_wireless(devices):
    """Phones macOS has paired with this Mac that can be reached now."""
    # "available" when idle; "connected" once macOS has its own link open, e.g. just after a cable.
    return [d for d in devices
            if d.get("authState", {}).get("rawCase") == "authenticated"
            and d.get("connectionState", {}).get("rawCase") in ("available", "connected")
            and d.get("udid")]


def is_paired(device):
    return (device.get("authState") or {}).get("rawCase") == "authenticated"


def cabled_phone(devices, serial):
    """The phone to pair: only the one on this Mac's cable, never one merely nearby."""
    for device in devices:
        if serial and normalize_udid(device.get("udid")) == normalize_udid(serial):
            return device
    return None


def split_by_trust(devices, trusted):
    mine = [d for d in devices if normalize_udid(d["udid"]) in trusted]
    others = [d for d in devices if normalize_udid(d["udid"]) not in trusted]
    return mine, others


def describe(device):
    return {"udid": device["udid"], "name": str(device.get("name") or "iPhone")[:80],
            "model": str(device.get("model") or "")[:40]}


def to_panel(x, y, degrees):
    """Touches use the upright panel's coordinates; turn a point on the shown picture into them."""
    if degrees == 90:
        x, y = y, 1 - x
    elif degrees == -90:
        x, y = 1 - y, x
    return min(max(x, 0.0), 1.0), min(max(y, 0.0), 1.0)


def _unit(value):
    value = float(value)
    if not math.isfinite(value):
        raise ValueError("not a finite number")
    return min(max(value, 0.0), 1.0)


def validate(command):
    """Returns a clean copy of an app command, or raises ValueError. Only the app writes to us,
    but checking keeps a bug there from sending the phone something unexpected."""
    if not isinstance(command, dict):
        raise ValueError("command is not an object")
    kind = command.get("do")
    if kind == "touch":
        if command.get("phase") not in PHASE_NAMES:
            raise ValueError("bad phase")
        edge = int(command.get("edge", 0))
        if edge not in (0, 1, 2, 3, 4):
            raise ValueError("bad edge")
        return {"do": kind, "phase": command["phase"], "x": _unit(command["x"]), "y": _unit(command["y"]),
                "edge": edge}
    if kind == "text":
        text = command.get("text")
        if not isinstance(text, str) or len(text) > MAX_TEXT:
            raise ValueError("bad text")
        return {"do": kind, "text": text}
    if kind == "key":
        usages = command.get("usages")
        if (not isinstance(usages, list) or not 0 < len(usages) <= 6
                or not all(isinstance(u, int) and 0 <= u <= 0xFF for u in usages)):
            raise ValueError("bad key")
        return {"do": kind, "usages": usages}
    if kind == "button":
        count = int(command.get("count", 1))
        if command.get("name") not in BUTTONS or not 1 <= count <= 3:
            raise ValueError("bad button")
        return {"do": kind, "name": command["name"], "count": count}
    if kind in ("mute", "landscape"):
        return {"do": kind, "value": bool(command.get("value"))}
    raise ValueError(f"unknown command {kind!r}")


# ---------------------------------------------------------------------------
# Video receiver locked to the encrypted tunnel


def interface_for_address(address):
    """Name and index of the network interface that holds this IP address, or (None, 0)."""
    import psutil

    for name, addresses in psutil.net_if_addrs().items():
        for entry in addresses:
            if entry.family == socket.AF_INET6 and entry.address.split("%")[0] == address:
                return name, socket.if_nametoindex(name)
    return None, 0


def lock_media_receiver_to_tunnel():
    """pymobiledevice3 listens for the phone's video and sound on every network interface,
    so anyone on the same Wi-Fi could send packets into it. Listen only on the tunnel's own
    interface and address instead, and drop anything that is not from the phone."""
    from pymobiledevice3.remote import userspace_tunnel
    from pymobiledevice3.remote.core_device import hid_service, screen_stream

    original = screen_stream.open_media_receiver

    class PeerOnlyUdp(screen_stream._KernelUdp):
        def __init__(self, sock, peer):
            super().__init__(sock)
            self._peer = peer
            self.dropped = 0

        async def recv(self, bufsize=65535):
            while True:
                data, source = await self._loop.sock_recvfrom(self._sock, bufsize)
                if source[0].split("%")[0] == self._peer:
                    return data
                self.dropped += 1
                if self.dropped in (1, 100, 10000):
                    log(f"dropped {self.dropped} packet(s) not from the phone")

    def open_receiver(svc, rcvbuf_sizes, bind_port=0):
        if userspace_tunnel.USERSPACE_ACTIVE or svc.service is None:
            return original(svc, rcvbuf_sizes, bind_port)
        local_ip = svc.service.local_address[0]
        peer_ip = svc.service.address[0]
        name, index = interface_for_address(local_ip)
        if not index:
            raise RuntimeError("Could not find the encrypted tunnel's network interface")
        sock = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM)
        sock.setsockopt(socket.IPPROTO_IPV6, IPV6_BOUND_IF, index)
        sock.bind((local_ip, bind_port, 0, 0))
        for size in rcvbuf_sizes:
            try:
                sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, size)
                break
            except OSError:
                continue
        if DEBUG:
            log(f"media receiver on {name} [{local_ip}]:{sock.getsockname()[1]}, from {peer_ip} only")
        return PeerOnlyUdp(sock, peer_ip), local_ip

    screen_stream.open_media_receiver = open_receiver
    if hasattr(hid_service, "open_media_receiver"):
        hid_service.open_media_receiver = open_receiver


# ---------------------------------------------------------------------------
# The phone


class Phone:
    def __init__(self, rsd, indigo, hid):
        self.rsd = rsd
        self.indigo = indigo
        self.hid = hid
        self.landscape = False
        self.degrees = 0
        self.finger = None
        self.muted = False
        self.keyboard = None
        self.keyboard_id = None
        self.last_key = 0.0

    async def refresh_rotation(self):
        """Learn which way a landscape picture is turned relative to the panel."""
        from pymobiledevice3.remote.core_device.device_info import DeviceInfoService, display_rotation

        self.degrees = 0
        if not self.landscape:
            return
        self.degrees = 90
        try:
            async with DeviceInfoService(self.rsd) as info:
                displays = (await info.get_display_info()).get("displays", [])
            turned = display_rotation(displays[0]) if displays else 0
            if turned in (90, -90):
                self.degrees = turned
        except Exception as error:
            log(f"rotation lookup failed: {type(error).__name__}")

    async def touch(self, phase, x, y, edge):
        hid = self.hid
        phases = {"down": hid.DIGITIZER_EVENT_START, "move": hid.DIGITIZER_EVENT_POSITION,
                  "up": hid.DIGITIZER_EVENT_END}
        px, py = to_panel(x, y, self.degrees)
        if phase != "down" and self.finger:
            # iOS ignores a finger that jumps, so fill in the points along the way.
            fx, fy = self.finger
            steps = min(math.ceil(math.hypot(px - fx, py - fy) / MAX_STEP), MAX_STEPS)
            for step in range(1, steps):
                part = step / steps
                await self.indigo.send_digitizer(
                    fx + (px - fx) * part, fy + (py - fy) * part, phases["move"], edge=edge)
                await asyncio.sleep(0.008)
        await self.indigo.send_digitizer(px, py, phases[phase], edge=edge)
        self.finger = None if phase == "up" else (px, py)

    async def press(self, name):
        page, code = BUTTONS[name]
        await self.indigo.send_button(page, code, self.hid.HID_BUTTON_STATE_DOWN)
        await asyncio.sleep(0.05)
        await self.indigo.send_button(page, code, self.hid.HID_BUTTON_STATE_UP)

    async def key(self, usages):
        if self.keyboard is None:
            keyboard = self.hid.UniversalHIDServiceService(self.rsd)
            await keyboard.connect()
            self.keyboard = keyboard
            self.keyboard_id = await keyboard.create_keyboard_service(product="VYRO keyboard")
        await self.keyboard.send_keyboard(self.keyboard_id, usages)
        await asyncio.sleep(0.015)
        await self.keyboard.send_keyboard(self.keyboard_id)
        await asyncio.sleep(0.015)
        self.last_key = time.monotonic()

    async def text(self, text):
        for char in text:
            if char in self.hid.ASCII_TO_HID:
                usage, shift = self.hid.ASCII_TO_HID[char]
                await self.key([self.hid.KEY_LEFT_SHIFT, usage] if shift else [usage])

    async def release_idle_keyboard(self):
        if self.keyboard and time.monotonic() - self.last_key > KEYBOARD_IDLE_SECONDS:
            keyboard, self.keyboard = self.keyboard, None
            await keyboard.close()

    async def run(self, command):
        kind = command["do"]
        if kind == "touch":
            await self.touch(command["phase"], command["x"], command["y"], command["edge"])
        elif kind == "text":
            await self.text(command["text"])
        elif kind == "key":
            await self.key(command["usages"])
        elif kind == "button":
            for index in range(command["count"]):
                if index:
                    await asyncio.sleep(0.12)
                await self.press(command["name"])
        elif kind == "mute":
            self.muted = command["value"]
        elif kind == "landscape":
            self.landscape = command["value"]
            await self.refresh_rotation()


async def read_commands(queue):
    reader = asyncio.StreamReader()
    await asyncio.get_running_loop().connect_read_pipe(
        lambda: asyncio.StreamReaderProtocol(reader), sys.stdin)
    while True:
        line = await reader.readline()
        if not line:
            await queue.put(None)
            return
        try:
            await queue.put(validate(json.loads(line)))
        except (ValueError, KeyError, TypeError) as error:
            log(f"ignored a command: {error}")


def is_move(command):
    return command is not None and command["do"] == "touch" and command["phase"] == "move"


async def forward(phone, queue):
    pending = None
    while True:
        command = pending
        pending = None
        if command is None:
            try:
                command = await asyncio.wait_for(queue.get(), 1)
            except asyncio.TimeoutError:
                await phone.release_idle_keyboard()
                continue
        if command is None:
            return
        # If the phone falls behind, only the newest position of a drag matters.
        while is_move(command) and not queue.empty():
            following = queue.get_nowait()
            if following is None:
                return
            if not is_move(following):
                pending = following
                break
            command = following
        await phone.run(command)


async def drive(rsd, queue, reader, phone_box=None):
    """Forwards commands to the phone until the app closes our input."""
    from pymobiledevice3.remote.core_device import hid_service as hid

    async with hid.IndigoHIDService(rsd) as indigo:
        phone = Phone(rsd, indigo, hid)
        if phone_box is not None:
            phone_box["phone"] = phone  # Lets the sound task see the mute setting.
        # Anything clicked while connecting is stale; settings still apply.
        while not queue.empty():
            command = queue.get_nowait()
            if command is None:
                return
            if command["do"] in ("landscape", "mute"):
                await phone.run(command)
        report("ready")
        try:
            await forward(phone, queue)
        finally:
            reader.cancel()
            if phone.keyboard:
                await phone.keyboard.close()


# ---------------------------------------------------------------------------
# USB


async def usb_serial(wanted):
    """The USB phone to control: the one the app is showing, if it can be matched."""
    from pymobiledevice3.usbmux import list_devices

    devices = [d for d in await list_devices() if d.is_usb]
    if wanted:
        for device in devices:
            if normalize_udid(device.serial) == normalize_udid(wanted):
                return device.serial
    if len(devices) == 1:
        return devices[0].serial
    if devices:
        log(f"{len(devices)} USB phones and none matches the one shown; not choosing")
    return None


async def prepare(serial):
    """Checks the phone is usable for control."""
    from pymobiledevice3.lockdown import create_using_usbmux
    from pymobiledevice3.services.mobile_image_mounter import MobileImageMounterService

    lockdown = await create_using_usbmux(serial=serial)
    try:
        version = lockdown.product_version
        if int(version.split(".")[0]) < 27:
            report("off", f"View only: control needs iOS 27 (this phone has {version})")
            return False
        async with MobileImageMounterService(lockdown) as mounter:
            if not await mounter.query_developer_mode_status():
                report("off", "View only: turn on Developer Mode on the iPhone to control it")
                return False
    finally:
        await lockdown.close()
    return True


async def load_support_files(serial):
    """iOS 27 takes Apple's developer support files over the tunnel, and lists their services
    only to a new tunnel."""
    from pymobiledevice3.exceptions import AlreadyMountedError
    from pymobiledevice3.remote.core_device import hid_service as hid
    from pymobiledevice3.remote.userspace_tunnel import UserspaceRsdTunnel
    from pymobiledevice3.services.mobile_image_mounter import auto_mount

    async with UserspaceRsdTunnel(serial=serial) as rsd:
        if hid.IndigoHIDService.SERVICE_NAME in rsd.peer_info["Services"]:
            return
        report("wait", "Loading Apple's developer support files…")
        try:
            await auto_mount(rsd)
        except AlreadyMountedError:
            pass


async def wired(wanted):
    from pymobiledevice3.remote.userspace_tunnel import UserspaceRsdTunnel

    queue = asyncio.Queue()
    reader = asyncio.create_task(read_commands(queue))
    report("wait", "Setting up control…")
    serial = await usb_serial(wanted)
    if serial is None:
        # No phone yet (it can lag behind the picture), or several that can't be told apart.
        report("wait", "Waiting for the iPhone’s control connection…")
        return 0
    if not await prepare(serial):
        return 0
    await load_support_files(serial)
    async with UserspaceRsdTunnel(serial=serial) as rsd:
        await drive(rsd, queue, reader)
    return 0


# ---------------------------------------------------------------------------
# Wi-Fi


def free_port():
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


async def wait_for_port(port, seconds):
    for _ in range(int(seconds * 4)):
        try:
            _, writer = await asyncio.open_connection("127.0.0.1", port)
            writer.close()
            return True
        except OSError:
            await asyncio.sleep(0.25)
    return False


async def play_sound(server, phone_box):
    """Plays the phone's sound on this Mac, as the screen server decodes it."""
    from pymobiledevice3.remote.core_device.audio_player import AudioQueuePlayer

    await server._ensure_audio_stream()
    pcm_queue = asyncio.Queue(maxsize=64)
    server._audio_subscribers[pcm_queue] = None
    player = AudioQueuePlayer()
    loudest, since = 0, time.monotonic()
    try:
        while True:
            message = await pcm_queue.get()
            phone = phone_box.get("phone")
            if not (phone and phone.muted):
                player.play(message[4:])
            if DEBUG:
                samples = array.array("h", message[4:])
                loudest = min(32767, max(loudest, max(samples, default=0), -min(samples, default=0)))
                if time.monotonic() - since >= 10:
                    log(f"sound: loudest {loudest} of 32767{' (muted)' if phone and phone.muted else ''}")
                    loudest, since = 0, time.monotonic()
    finally:
        server._audio_subscribers.pop(pcm_queue, None)
        player.close()


async def wireless():
    from pymobiledevice3.exceptions import AlreadyMountedError, DeveloperModeIsNotEnabledError
    from pymobiledevice3.remote.core_device import hid_service as hid
    from pymobiledevice3.remote.core_device.screen_stream import ScreenStreamServer
    from pymobiledevice3.remote.native_tunnel import NativeRemotedTunnel, browse_native_devices
    from pymobiledevice3.services.mobile_image_mounter import auto_mount

    lock_media_receiver_to_tunnel()
    queue = asyncio.Queue()
    reader = asyncio.create_task(read_commands(queue))
    report("wait", "Looking for your iPhone on Wi-Fi…")
    devices = usable_wireless(await browse_native_devices())
    mine, others = split_by_trust(devices, trusted_udids())
    if not mine:
        if others:
            # Never connect to a phone the user has not approved in VYRO.
            report("untrusted", "", devices=[describe(d) for d in others])
        else:
            report("none", "No trusted iPhone found on Wi-Fi")
        return 0
    device = mine[0]
    report("wait", f"Connecting to {describe(device)['name']} over Wi-Fi…")
    async with NativeRemotedTunnel(serial=device["udid"]) as rsd:
        if normalize_udid(rsd.udid) != normalize_udid(device["udid"]):
            report("off", "Stopped: the phone that answered is not the trusted one")
            return 0
        version = rsd.product_version
        if int(version.split(".")[0]) < 27:
            report("off", f"Wi-Fi needs iOS 27 (this phone has {version}); use the cable")
            return 0
        if hid.IndigoHIDService.SERVICE_NAME not in rsd.peer_info["Services"]:
            report("wait", "Loading Apple's developer support files…")
            try:
                await auto_mount(rsd)
            except AlreadyMountedError:
                pass
            except DeveloperModeIsNotEnabledError:
                report("off", "Wi-Fi needs Developer Mode on the iPhone")
                return 0
            return 3  # Their services only show on a new connection, so the app starts us again.

        # A fresh 192-bit password guards the decoded picture on this Mac's loopback port.
        port, password = free_port(), secrets.token_urlsafe(24)
        server = ScreenStreamServer(rsd, bind="127.0.0.1", http_port=port, password=password)
        serving = asyncio.create_task(server.serve())
        if not await wait_for_port(port, 40):
            serving.cancel()
            report("off", "The iPhone did not start its screen over Wi-Fi. Unlock it and press ⌘R.")
            return 0
        phone_box = {}
        sound = asyncio.create_task(play_sound(server, phone_box))
        report("stream", port=port, password=password)
        try:
            await drive(rsd, queue, reader, phone_box)
        finally:
            sound.cancel()
            serving.cancel()
            await asyncio.gather(sound, serving, return_exceptions=True)
    return 0


# ---------------------------------------------------------------------------
# Pairing for Wi-Fi


def ask_macos_to_pair(udid, problems):
    """Asks macOS to pair with the phone, and adds an error to `problems` if it refuses.

    Runs on its own thread: macOS answers only once someone taps Trust on the phone.
    """
    from pymobiledevice3.remote import native_tunnel as native

    try:
        xpc = native._libxpc()
        session = native._RemotePairingSession(xpc)
        session.browse(udid)
        session._REPLY_TIMEOUT = PAIRING_SECONDS
        reply = session._request(
            session._device_conn, b"RemotePairing.InitiatePairingCommand",
            lambda body: xpc.dictionary_set_bool(body, b"requireNonInteractive", False))
        error = xpc.dictionary_get_value(reply, b"error")
        if error and xpc.dictionary_get_int64(error, b"code") != native._REMOTEPAIRING_ALREADY_PAIRED:
            info = xpc.dictionary_get_value(error, b"userInfo")
            text = xpc.dictionary_get_string(info, b"NSLocalizedDescription") if info else None
            problems.append((text or b"macOS could not pair with the iPhone.").decode(errors="replace")[:160])
    except Exception as problem:
        log(f"pairing: {type(problem).__name__} {problem}")


async def phone_readiness(serial):
    """(iOS is new enough, Developer Mode is on) for a phone that trusts this Mac."""
    from pymobiledevice3.lockdown import create_using_usbmux
    from pymobiledevice3.services.mobile_image_mounter import MobileImageMounterService

    lockdown = await create_using_usbmux(serial=serial)
    try:
        if int(lockdown.product_version.split(".")[0]) < 27:
            return False, False
        async with MobileImageMounterService(lockdown) as mounter:
            return True, bool(await mounter.query_developer_mode_status())
    finally:
        await lockdown.close()


async def pair(wanted):
    """Pairs the cabled phone with this Mac, so macOS can reach it over Wi-Fi later."""
    from pymobiledevice3.remote.native_tunnel import browse_native_devices

    report("wait", "Looking for your iPhone on the cable…")
    serial = await usb_serial(wanted)
    if serial is None:
        report("failed", "Connect one iPhone with a cable, unlock it and try again.")
        return 0
    device = cabled_phone(await browse_native_devices(), serial)
    if device is None:
        report("failed", "macOS isn’t offering this iPhone for pairing. Unlock it, reconnect the cable and try again.")
        return 0
    if not is_paired(device):
        report("approve", "Unlock the iPhone, tap Trust, and enter its passcode.")
        problems = []
        threading.Thread(target=ask_macos_to_pair, args=(device["udid"], problems), daemon=True).start()
        # Go by what macOS lists: it can finish pairing without answering the request in time.
        deadline = time.monotonic() + PAIRING_SECONDS
        while not is_paired(device):
            if problems or time.monotonic() > deadline:
                report("failed", problems[0] if problems else
                       "No answer from the iPhone. Reconnect the cable, try again, and tap Trust when it asks.")
                return 0
            device = cabled_phone(await browse_native_devices(1.5), serial) or device
        log("pairing: macOS lists the phone as paired")
    current, developer = await phone_readiness(serial)
    report("paired", "", devices=[describe(device)], ios_ok=current, developer_mode=developer)
    return 0


# ---------------------------------------------------------------------------


def open_private_log():
    """Errors go to a log only this user can read; it never holds screen content or passwords."""
    os.makedirs(LOG_DIR, mode=0o700, exist_ok=True)
    os.chmod(LOG_DIR, 0o700)
    if os.path.exists(LOG_PATH) and os.path.getsize(LOG_PATH) > 1_000_000:
        os.replace(LOG_PATH, LOG_PATH + ".old")
    descriptor = os.open(LOG_PATH, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
    os.fchmod(descriptor, 0o600)
    return os.fdopen(descriptor, "a", buffering=1)


def argument(name):
    return sys.argv[sys.argv.index(name) + 1] if name in sys.argv[:-1] else None


def main():
    if "--pair" in sys.argv:
        return pair(argument("--device"))
    if "--wireless" in sys.argv:
        return wireless()
    return wired(argument("--device"))


if __name__ == "__main__":
    if sys.version_info < (3, 11):
        sys.exit("VYRO's helper needs Python 3.11 or newer")
    if not sys.stderr.isatty():
        sys.stderr = open_private_log()
        log(f"--- helper started {'pairing' if '--pair' in sys.argv else 'wireless' if '--wireless' in sys.argv else 'usb'}")
    if DEBUG:
        import atexit

        # Lists what the helper really loads, to keep the app's bundled packages lean.
        atexit.register(lambda: log("modules: " + " ".join(sorted({m.split(".")[0] for m in sys.modules}))))
    try:
        sys.exit(asyncio.run(main()))
    except KeyboardInterrupt:
        pass
    except Exception as error:
        report("off", f"View only: {type(error).__name__} {error}".strip()[:160])
        raise
