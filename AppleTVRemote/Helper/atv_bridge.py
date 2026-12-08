#!/usr/bin/env python3
"""Bridge between the AppleTVRemote Mac app and pyatv.

The app starts this script and talks to it over stdin/stdout, one JSON
object per line.

App -> bridge (commands):
  {"cmd": "scan"}
  {"cmd": "pair_start", "id": "<device id>"}
  {"cmd": "pair_pin", "pin": "1234"}
  {"cmd": "pair_cancel"}
  {"cmd": "connect", "id": "<device id>"}
  {"cmd": "disconnect"}
  {"cmd": "key", "name": "up|down|left|right|select|menu|home|play_pause"}
  {"cmd": "volume_up"} / {"cmd": "volume_down"}
  {"cmd": "power"}
  {"cmd": "text_append", "text": "a"}
  {"cmd": "backspace"}
  {"cmd": "launch", "app": "netflix|hbo|ruv"}   open an app on the Apple TV

Remote commands (key, volume, power, text) also carry "seq" (a
number) and "t" (when the button was pressed, seconds since 1970). A
command older than MAX_AGE is dropped instead of sent late, and one the
Apple TV doesn't answer within MAX_AGE drops the connection.

Bridge -> app (events):
  {"event": "ready"}
  {"event": "devices", "devices": [{"id", "name", "address", "paired"}]}
  {"event": "pair_pin_needed"}
  {"event": "paired", "id": "..."}
  {"event": "connected", "id": "...", "name": "..."}
  {"event": "disconnected"}
  {"event": "focus", "focused": true|false}
  {"event": "power", "on": true|false|null}
  {"event": "error", "message": "..."}
  {"event": "ack", "seq": n}                 remote command sent
  {"event": "dropped", "seq": n}             too old, not sent
  {"event": "timeout", "seq": n, "lost": b}  Apple TV didn't answer in time; "lost"
                                             is true when the connection was closed

Credentials are kept in ~/.pyatv.conf, the same file `atvremote` uses.
"""

import asyncio
import json
import logging
import sys
import time
import unicodedata

import pyatv
from pyatv.const import KeyboardFocusState, OperatingSystem, PowerState, Protocol
from pyatv.interface import DeviceListener, KeyboardListener, PowerListener
from pyatv.storage.file_storage import FileStorage

MAX_AGE = 3.0          # seconds a button press may wait before it is dropped
TIMEOUTS_BEFORE_LOST = 2  # timeouts in a row before the connection counts as lost
CONNECT_TIMEOUT = 15.0  # seconds to connect to the Apple TV
REMOTE_COMMANDS = {"key", "volume_up", "volume_down", "power", "launch",
                   "text_append", "backspace"}


# Diagnostics go to stderr, which the app saves in bridge.log.
logging.basicConfig(
    stream=sys.stderr, level=logging.WARNING,
    format="%(asctime)s %(name)s %(levelname)s: %(message)s",
)
log = logging.getLogger("bridge")
log.setLevel(logging.INFO)


# App shortcuts: names to look for in the Apple TV's list of installed apps
# (lower case, accents removed). The first matching name wins.
APP_SHORTCUTS = {
    "netflix": {"label": "Netflix", "names": ["netflix"]},
    "hbo": {"label": "HBO Max", "names": ["hbo max", "max", "hbo"]},
    "ruv": {"label": "RÚV", "names": ["ruv"]},
}
LAUNCH_TIMEOUT = 8.0  # opening an app can take longer than a key press


def plain(text: str) -> str:
    """Lower case without accents: 'RÚV' -> 'ruv'."""
    decomposed = unicodedata.normalize("NFKD", text)
    return "".join(c for c in decomposed if not unicodedata.combining(c)).lower().strip()


def send(event: str, **fields) -> None:
    fields["event"] = event
    sys.stdout.write(json.dumps(fields) + "\n")
    sys.stdout.flush()


def power_value(state):
    if state == PowerState.On:
        return True
    if state == PowerState.Off:
        return False
    return None


class Bridge(DeviceListener, KeyboardListener, PowerListener):
    def __init__(self, loop: asyncio.AbstractEventLoop):
        self.loop = loop
        self.storage = FileStorage.default_storage(loop)
        self.configs = {}  # id -> config from last scan
        self.atv = None
        self.pairing = None
        self.pairing_id = None
        self.timeouts_in_a_row = 0
        self.apps = None  # installed apps, fetched when first needed

    # ---- pyatv listeners -------------------------------------------------
    def connection_lost(self, exception) -> None:
        log.info("Connection lost: %r", exception)
        self.atv = None
        send("disconnected")

    def connection_closed(self) -> None:
        log.info("Connection closed by the Apple TV")
        self.atv = None
        send("disconnected")

    def focusstate_update(self, old_state, new_state) -> None:
        send("focus", focused=new_state == KeyboardFocusState.Focused)

    def powerstate_update(self, old_state, new_state) -> None:
        send("power", on=power_value(new_state))

    # ---- commands ----------------------------------------------------------
    async def scan(self) -> None:
        found = await pyatv.scan(self.loop, timeout=4, storage=self.storage)
        self.configs = {}
        devices = []
        for conf in found:
            companion = conf.get_service(Protocol.Companion)
            if companion is None:
                continue  # only Apple TVs with the Companion protocol
            if conf.device_info.operating_system == OperatingSystem.MacOS:
                continue  # Macs also announce Companion; they can't be controlled
            self.configs[conf.identifier] = conf
            devices.append(
                {
                    "id": conf.identifier,
                    "name": conf.name,
                    "address": str(conf.address),
                    "paired": bool(companion.credentials),
                }
            )
        send("devices", devices=devices)

    async def find(self, ident: str):
        conf = self.configs.get(ident)
        if conf is None:
            found = await pyatv.scan(
                self.loop, timeout=5, identifier=ident, storage=self.storage
            )
            if not found:
                raise RuntimeError("Apple TV not found on the network")
            conf = found[0]
            self.configs[ident] = conf
        return conf

    async def pair_start(self, ident: str) -> None:
        await self.pair_cancel()
        conf = await self.find(ident)
        self.pairing = await pyatv.pair(
            conf, Protocol.Companion, self.loop, storage=self.storage,
            name="Mac Remote",
        )
        self.pairing_id = ident
        await self.pairing.begin()
        send("pair_pin_needed")

    async def pair_pin(self, pin: str) -> None:
        if self.pairing is None:
            raise RuntimeError("No pairing in progress")
        self.pairing.pin(int(pin))
        try:
            await self.pairing.finish()
            if not self.pairing.has_paired:
                raise RuntimeError("Pairing failed, check the PIN")
            await self.storage.save()
            send("paired", id=self.pairing_id)
        finally:
            await self.pairing.close()
            self.pairing = None

    async def pair_cancel(self) -> None:
        if self.pairing is not None:
            await self.pairing.close()
            self.pairing = None

    async def connect(self, ident: str) -> None:
        await self.disconnect(quiet=True)
        conf = await self.find(ident)
        self.atv = await asyncio.wait_for(
            pyatv.connect(conf, self.loop, storage=self.storage), CONNECT_TIMEOUT
        )
        self.atv.listener = self
        try:
            self.atv.keyboard.listener = self
        except Exception:
            pass
        try:
            self.atv.power.listener = self
        except Exception:
            pass
        self.timeouts_in_a_row = 0
        log.info("Connected to %s (%s)", conf.name, conf.address)
        self.apps = None
        send("connected", id=ident, name=conf.name)
        try:
            send("focus", focused=self.atv.keyboard.text_focus_state
                 == KeyboardFocusState.Focused)
        except Exception:
            pass
        try:
            send("power", on=power_value(self.atv.power.power_state))
        except Exception:
            pass

    async def disconnect(self, quiet: bool = False) -> None:
        if self.atv is not None:
            atv, self.atv = self.atv, None
            atv.listener = None
            atv.close()
            if not quiet:
                send("disconnected")

    def need_atv(self):
        if self.atv is None:
            raise RuntimeError("Not connected to an Apple TV")
        return self.atv

    async def key(self, name: str) -> None:
        rc = self.need_atv().remote_control
        allowed = {"up", "down", "left", "right", "select", "menu", "home",
                   "play_pause"}
        if name not in allowed:
            raise RuntimeError(f"Unknown key: {name}")
        await getattr(rc, name)()

    # Volume uses the remote's volume buttons, which work like the Siri
    # Remote's. (audio.volume_up() waits for the Apple TV to report the new
    # volume, which never comes when the TV's volume is set over HDMI/IR.)
    async def volume_up(self) -> None:
        await self.need_atv().remote_control.volume_up()

    async def volume_down(self) -> None:
        await self.need_atv().remote_control.volume_down()

    async def power(self) -> None:
        power = self.need_atv().power
        if power.power_state == PowerState.On:
            await power.turn_off()
        else:
            await power.turn_on()

    async def find_app(self, shortcut: str):
        info = APP_SHORTCUTS.get(shortcut)
        if info is None:
            raise RuntimeError(f"Unknown app shortcut: {shortcut}")
        if self.apps is None:
            self.apps = await self.need_atv().apps.app_list()
            log.info("Apps on the Apple TV: %s",
                     ", ".join(f"{a.name} ({a.identifier})" for a in self.apps))
        names = {plain(a.name): a for a in self.apps}
        for wanted in info["names"]:  # exact name first
            if wanted in names:
                return names[wanted]
        for wanted in info["names"]:  # then a name that starts with it
            if len(wanted) < 3 or wanted == "max":
                continue
            for name, app in names.items():
                if name.startswith(wanted):
                    return app
        self.apps = None  # look again next time, in case it gets installed
        raise RuntimeError(f"{info['label']} isn't installed on the Apple TV.")

    async def launch(self, shortcut: str) -> None:
        app = await self.find_app(shortcut)
        log.info("Opening %s (%s)", app.name, app.identifier)
        await self.need_atv().apps.launch_app(app.identifier)

    async def text_append(self, text: str) -> None:
        await self.need_atv().keyboard.text_append(text)

    async def backspace(self) -> None:
        kb = self.need_atv().keyboard
        current = await kb.text_get() or ""
        await kb.text_set(current[:-1])

    async def handle(self, msg: dict) -> None:
        cmd = msg.get("cmd")
        if cmd in REMOTE_COMMANDS:
            await self.handle_remote(msg)
        else:
            await self.run(msg)

    async def handle_remote(self, msg: dict) -> None:
        """Send a button press only if it is fresh, and only wait MAX_AGE."""
        seq = msg.get("seq")
        pressed = msg.get("t")
        if pressed is not None:
            age = time.time() - float(pressed)
            if age > MAX_AGE:
                send("dropped", seq=seq)
                return
            budget = MAX_AGE - max(age, 0.0)
        else:
            budget = MAX_AGE
        is_launch = msg.get("cmd") == "launch"
        if is_launch:
            budget = LAUNCH_TIMEOUT  # opening an app is slower than a key
        started = time.time()
        try:
            await asyncio.wait_for(self.run(msg), max(budget, 0.5))
        except asyncio.TimeoutError:
            if is_launch:
                # A slow app launch isn't a sign of a broken connection.
                log.info("Opening %s took too long", msg.get("app"))
                send("timeout", seq=seq, lost=False)
                return
            self.timeouts_in_a_row += 1
            log.info("Timeout on %s after %.1fs (%d in a row)", msg.get("cmd"),
                     time.time() - started, self.timeouts_in_a_row)
            lost = self.timeouts_in_a_row >= TIMEOUTS_BEFORE_LOST
            if lost:
                # The connection is stuck: close it so nothing is sent late.
                await self.disconnect(quiet=True)
            send("timeout", seq=seq, lost=lost)
            return
        except Exception as exc:
            log.info("%s failed: %r", msg.get("cmd"), exc)
            send("error", message=str(exc) or exc.__class__.__name__, seq=seq)
            return
        self.timeouts_in_a_row = 0
        send("ack", seq=seq)

    async def run(self, msg: dict) -> None:
        cmd = msg.get("cmd")
        if cmd == "scan":
            await self.scan()
        elif cmd == "pair_start":
            await self.pair_start(msg["id"])
        elif cmd == "pair_pin":
            await self.pair_pin(str(msg["pin"]))
        elif cmd == "pair_cancel":
            await self.pair_cancel()
        elif cmd == "connect":
            await self.connect(msg["id"])
        elif cmd == "disconnect":
            await self.disconnect()
        elif cmd == "key":
            await self.key(msg["name"])
        elif cmd == "volume_up":
            await self.volume_up()
        elif cmd == "volume_down":
            await self.volume_down()
        elif cmd == "power":
            await self.power()
        elif cmd == "text_append":
            await self.text_append(msg["text"])
        elif cmd == "backspace":
            await self.backspace()
        elif cmd == "launch":
            await self.launch(msg["app"])
        else:
            raise RuntimeError(f"Unknown command: {cmd}")


async def main() -> None:
    loop = asyncio.get_running_loop()
    bridge = Bridge(loop)
    await bridge.storage.load()

    reader = asyncio.StreamReader()
    await loop.connect_read_pipe(
        lambda: asyncio.StreamReaderProtocol(reader), sys.stdin
    )
    send("ready")

    while True:
        line = await reader.readline()
        if not line:
            break  # the app quit
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
            await bridge.handle(msg)
        except Exception as exc:  # report every failure to the app
            log.info("Command failed: %r", exc)
            send("error", message=str(exc) or exc.__class__.__name__)

    await bridge.disconnect(quiet=True)


if __name__ == "__main__":
    asyncio.run(main())
