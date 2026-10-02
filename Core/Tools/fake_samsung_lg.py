#!/usr/bin/env python3
"""Fake Samsung (Tizen) and LG (webOS) TVs for testing without hardware.

Message formats follow the open-source clients the app's drivers are based on:
  Samsung: https://github.com/xchwarze/samsung-tv-ws-api
  LG:      https://github.com/home-assistant-libs/aiowebostv
This only checks the app speaks those formats. It is NOT a substitute for a real TV.

    python3 Tools/fake_samsung_lg.py            # approve pairing after 2 s
    python3 Tools/fake_samsung_lg.py --deny     # reject pairing
    python3 Tools/fake_samsung_lg.py --lg-port 3101   # if 3001 is taken on this machine
Ports: Samsung 8001 (http + ws) and 8002 (wss); LG 3001 (wss).
"""
import asyncio, base64, hashlib, json, os, ssl, struct, subprocess, sys, tempfile
from urllib.parse import urlparse, parse_qs

DENY = "--deny" in sys.argv
LG_PORT = int(sys.argv[sys.argv.index("--lg-port") + 1]) if "--lg-port" in sys.argv else 3001
GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
SAMSUNG_TOKEN = "11223344"
LG_KEY = "fake-lg-client-key-0001"
samsung = {"power": "on", "playing": False}
lg = {"state": "Active", "volume": 12, "muted": False, "app": "com.webos.app.home", "typed": "", "subs": {}}


def log(*a):
    print(*a, flush=True)


def make_tls():
    d = tempfile.mkdtemp()
    key, crt = os.path.join(d, "k.pem"), os.path.join(d, "c.pem")
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key, "-out", crt,
                    "-days", "30", "-subj", "/CN=FakeTV"], check=True, capture_output=True)
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(crt, key)
    return ctx


class WS:
    """Minimal RFC 6455 server side: text frames, ping/pong, close."""

    def __init__(self, reader, writer):
        self.r, self.w = reader, writer

    async def recv(self):
        while True:
            b1, b2 = await self.r.readexactly(2)
            op, masked, n = b1 & 0x0F, b2 & 0x80, b2 & 0x7F
            if n == 126:
                n = struct.unpack(">H", await self.r.readexactly(2))[0]
            elif n == 127:
                n = struct.unpack(">Q", await self.r.readexactly(8))[0]
            mask = await self.r.readexactly(4) if masked else b"\0\0\0\0"
            data = bytes(c ^ mask[i % 4] for i, c in enumerate(await self.r.readexactly(n)))
            if op == 8:
                raise ConnectionError("closed")
            if op == 9:
                self._frame(10, data)
                continue
            if op in (1, 2):
                return data.decode()

    def _frame(self, op, data):
        n = len(data)
        head = bytes([0x80 | op]) + (bytes([n]) if n < 126 else bytes([126]) + struct.pack(">H", n) if n < 65536 else bytes([127]) + struct.pack(">Q", n))
        self.w.write(head + data)

    async def send(self, obj):
        self._frame(1, (obj if isinstance(obj, str) else json.dumps(obj)).encode())
        await self.w.drain()


async def read_request(reader):
    head = await reader.readuntil(b"\r\n\r\n")
    lines = head.decode().split("\r\n")
    method, path, _ = lines[0].split(" ", 2)
    headers = {l.split(":", 1)[0].strip().lower(): l.split(":", 1)[1].strip() for l in lines[1:] if ":" in l}
    return method, path, headers


async def upgrade(writer, headers):
    accept = base64.b64encode(hashlib.sha1((headers["sec-websocket-key"] + GUID).encode()).digest()).decode()
    writer.write(("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                  f"Sec-WebSocket-Accept: {accept}\r\n\r\n").encode())
    await writer.drain()


# ---------------- Samsung ----------------

def samsung_info():
    return {"device": {"id": "uuid:fake-samsung-0001", "name": "[TV] Fake Samsung", "modelName": "QN55FAKE",
                       "type": "Samsung SmartTV", "TokenAuthSupport": "true", "PowerState": samsung["power"],
                       "wifiMac": "aa:bb:cc:dd:ee:ff"},
            "name": "[TV] Fake Samsung", "type": "Samsung SmartTV", "version": "2.0.25"}


async def samsung_conn(reader, writer):
    peer = writer.get_extra_info("peername")[0]
    try:
        method, path, headers = await read_request(reader)
        if headers.get("upgrade", "").lower() != "websocket":
            body = json.dumps(samsung_info()).encode() if path.startswith("/api/v2") else b"{}"
            writer.write(b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n" % len(body) + body)
            await writer.drain()
            writer.close()
            return
        await upgrade(writer, headers)
        ws = WS(reader, writer)
        q = parse_qs(urlparse(path).query)
        name = base64.b64decode(q.get("name", [""])[0]).decode()
        token = q.get("token", [None])[0]
        await ws.send({"event": "ed.edenTV.update", "data": {}})  # startup noise real TVs send
        if token != SAMSUNG_TOKEN:
            log(f"[Samsung] {peer}: TV SHOWS PROMPT: allow '{name}'?  ->", "DENY" if DENY else "allow in 2 s")
            await asyncio.sleep(2)
            if DENY:
                await ws.send({"event": "ms.channel.unauthorized"})
                return
        await ws.send({"event": "ms.channel.connect", "data": {"id": "c1", "clients": [], "token": SAMSUNG_TOKEN}})
        log(f"[Samsung] {peer}: connected (token {'reused' if token == SAMSUNG_TOKEN else 'issued'})")
        while True:
            msg = json.loads(await ws.recv())
            p = msg.get("params", {})
            if msg.get("method") == "ms.remote.control":
                if p.get("TypeOfRemote") == "SendInputString":
                    log(f"[Samsung] text = {base64.b64decode(p['Cmd']).decode()!r}")
                else:
                    key = p.get("DataOfCmd")
                    if key == "KEY_POWER":
                        samsung["power"] = "standby" if samsung["power"] == "on" else "on"
                    log(f"[Samsung] {p.get('Cmd')} {key}  power={samsung['power']}")
            elif p.get("event") == "ed.apps.launch":
                log(f"[Samsung] launch {p['data']['appId']} ({p['data']['action_type']})")
            elif p.get("event") == "ed.installedApp.get":
                await ws.send({"event": "ed.installedApp.get", "data": {"data": [
                    {"appId": "111299001912", "name": "YouTube", "app_type": 2},
                    {"appId": "3201907018807", "name": "Netflix", "app_type": 2}]}})
                log("[Samsung] sent installed apps")
    except (ConnectionError, asyncio.IncompleteReadError):
        pass
    finally:
        writer.close()


# ---------------- LG ----------------

async def lg_push(sub, payload):
    for entry in list(lg["subs"].get(sub, [])):
        ws, sid = entry
        try:  # a client that vanished without closing must not block the others
            await asyncio.wait_for(ws.send({"type": "response", "id": sid, "payload": {"returnValue": True, **payload}}), 1)
        except Exception:
            lg["subs"][sub].remove(entry)


def lg_volume():
    return {"volumeStatus": {"volume": lg["volume"], "muteStatus": lg["muted"], "maxVolume": 100}}


async def lg_conn(reader, writer):
    peer = writer.get_extra_info("peername")[0]
    me = writer.get_extra_info("sockname")[0]
    try:
        _, path, headers = await read_request(reader)
        await upgrade(writer, headers)
        ws = WS(reader, writer)
        if "netinput.pointer.sock" in path:
            while True:
                lines = dict(l.split(":", 1) for l in (await ws.recv()).strip().split("\n") if ":" in l)
                name = lines.get("name")
                if name == "VOLUMEUP": lg["volume"] += 1; await lg_push("vol", lg_volume())
                if name == "VOLUMEDOWN": lg["volume"] -= 1; await lg_push("vol", lg_volume())
                if name == "MUTE": lg["muted"] = not lg["muted"]; await lg_push("vol", lg_volume())
                if name == "HOME": lg["app"] = "com.webos.app.home"; await lg_push("app", {"appId": lg["app"]})
                log(f"[LG] button {name}")
        while True:
            msg = json.loads(await ws.recv())
            t, mid, uri, pl = msg.get("type"), msg.get("id"), msg.get("uri", "").replace("ssap://", ""), msg.get("payload", {})
            ok = lambda extra=None: ws.send({"type": "response", "id": mid, "payload": {"returnValue": True, **(extra or {})}})
            if t == "hello":
                await ws.send({"type": "hello", "id": mid, "payload": {"deviceUUID": "fake-lg-uuid-0001", "deviceOS": "webOS", "pairingTypes": ["PROMPT"]}})
            elif t == "register":
                if pl.get("client-key") != LG_KEY:
                    await ws.send({"type": "response", "id": mid, "payload": {"pairingType": "PROMPT", "returnValue": True}})
                    log(f"[LG] {peer}: TV SHOWS PROMPT: allow this device?  ->", "DENY" if DENY else "allow in 2 s")
                    await asyncio.sleep(2)
                    if DENY:
                        await ws.send({"type": "error", "id": mid, "error": "403 User denied access"})
                        continue
                await ws.send({"type": "registered", "id": mid, "payload": {"client-key": LG_KEY}})
                log(f"[LG] {peer}: registered")
            elif t == "subscribe":
                sub = {"com.webos.service.tvpower/power/getPowerState": "power", "audio/getVolume": "vol",
                       "com.webos.applicationManager/getForegroundAppInfo": "app"}.get(uri)
                if sub:
                    lg["subs"].setdefault(sub, []).append((ws, mid))
                first = {"power": {"state": lg["state"]}, "vol": lg_volume(), "app": {"appId": lg["app"]}}.get(sub, {})
                await ws.send({"type": "response", "id": mid, "payload": {"returnValue": True, "subscribed": True, **first}})
            elif uri == "system/getSystemInfo":
                await ok({"modelName": "OLED55FAKE"})
            elif uri == "com.webos.service.networkinput/getPointerInputSocket":
                await ok({"socketPath": f"wss://{me}:{LG_PORT}/resources/fake/netinput.pointer.sock"})
            elif uri == "com.webos.applicationManager/listLaunchPoints":
                await ok({"launchPoints": [{"id": "youtube.leanback.v4", "title": "YouTube"}, {"id": "netflix", "title": "Netflix"}]})
            elif uri == "system.launcher/launch":
                lg["app"] = pl.get("id"); log(f"[LG] launch {lg['app']}"); await ok(); await lg_push("app", {"appId": lg["app"]})
            elif uri in ("system/turnOff", "system/turnOn"):
                lg["state"] = "Active" if uri.endswith("turnOn") else "Active Standby"
                log(f"[LG] power -> {lg['state']}"); await ok(); await lg_push("power", {"state": lg["state"]})
            elif uri == "com.webos.service.ime/insertText":
                lg["typed"] += pl.get("text", ""); log(f"[LG] typed = {lg['typed']!r}"); await ok()
            elif uri == "com.webos.service.ime/deleteCharacters":
                lg["typed"] = lg["typed"][: max(0, len(lg["typed"]) - pl.get("count", 0))]; log(f"[LG] typed = {lg['typed']!r}"); await ok()
            else:
                log(f"[LG] unhandled {t} {uri}")
                await ws.send({"type": "error", "id": mid, "error": "404 no such service or method"})
    except (ConnectionError, asyncio.IncompleteReadError):
        pass
    finally:
        for subs in lg["subs"].values():
            subs[:] = [(w, i) for w, i in subs if w.w is not writer]
        writer.close()


async def main():
    tls = make_tls()
    servers = [await asyncio.start_server(samsung_conn, "0.0.0.0", 8001),
               await asyncio.start_server(samsung_conn, "0.0.0.0", 8002, ssl=tls),
               await asyncio.start_server(lg_conn, "0.0.0.0", LG_PORT, ssl=tls)]
    log(f"Fake Samsung on 8001/8002 and fake LG on {LG_PORT}{' (denying pairing)' if DENY else ''}")
    await asyncio.gather(*(s.serve_forever() for s in servers))

asyncio.run(main())
