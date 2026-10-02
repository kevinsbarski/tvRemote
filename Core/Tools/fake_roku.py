#!/usr/bin/env python3
"""Fake Roku for testing the app without hardware.

Implements the parts of Roku's External Control Protocol (port 8060) the app uses,
following the formats in https://developer.roku.com/dev/docs/external-control-api.
It is NOT a substitute for testing on a real Roku. Every request is logged.

    python3 Tools/fake_roku.py            # listen on 0.0.0.0:8060
    python3 Tools/fake_roku.py --deny     # answer 403, like "Control by mobile apps" disabled
"""
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import unquote

APPS = {"12": "Netflix", "837": "YouTube", "13": "Prime Video", "2285": "Hulu"}
state = {"power": "PowerOn", "app": None, "typed": ""}
DENY = "--deny" in sys.argv


def device_info():
    return f"""<?xml version="1.0" encoding="UTF-8" ?>
<device-info>
  <udn>29380007-0800-1025-80a4-fakefakefake</udn>
  <serial-number>FAKEROKU0001</serial-number>
  <device-id>FAKEROKU0001</device-id>
  <vendor-name>TCL</vendor-name>
  <model-name>Fake Roku TV (Mac)</model-name>
  <friendly-device-name>Fake Roku TV</friendly-device-name>
  <user-device-name>Fake Roku TV</user-device-name>
  <is-tv>true</is-tv>
  <power-mode>{state["power"]}</power-mode>
</device-info>"""


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass

    def reply(self, code, body=""):
        data = body.encode()
        self.send_response(code)
        self.send_header("Content-Type", "text/xml; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        print(f"{self.client_address[0]} GET {self.path}", flush=True)
        if DENY:
            return self.reply(403)
        if self.path == "/query/device-info":
            return self.reply(200, device_info())
        if self.path == "/query/apps":
            apps = "".join(f'<app id="{i}" type="appl" version="1.0">{n}</app>' for i, n in APPS.items())
            return self.reply(200, f'<?xml version="1.0" encoding="UTF-8" ?><apps>{apps}</apps>')
        if self.path == "/query/active-app":
            app = state["app"]
            inner = f'<app id="{app}" type="appl" version="1.0">{APPS[app]}</app>' if app else "<app>Roku</app>"
            return self.reply(200, f'<?xml version="1.0" encoding="UTF-8" ?><active-app>{inner}</active-app>')
        self.reply(404)

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        if length:
            self.rfile.read(length)
        parts = self.path.strip("/").split("/", 1)
        action, arg = parts[0], unquote(parts[1]) if len(parts) > 1 else ""
        note = ""
        if DENY:
            print(f"{self.client_address[0]} POST {self.path}  -> 403", flush=True)
            return self.reply(403)
        if action == "keypress":
            if arg in ("PowerOff",) or (arg == "Power" and state["power"] == "PowerOn"):
                state["power"] = "DisplayOff"
            elif arg in ("PowerOn",) or arg == "Power":
                state["power"] = "PowerOn"
            elif arg == "Home":
                state["app"] = None
            elif arg.startswith("Lit_"):
                state["typed"] += arg[4:]
                note = f'  typed="{state["typed"]}"'
            elif arg == "Backspace":
                state["typed"] = state["typed"][:-1]
                note = f'  typed="{state["typed"]}"'
            note = note or f'  power={state["power"]} app={APPS.get(state["app"], "Home")}'
        elif action == "launch":
            if arg not in APPS:
                print(f"{self.client_address[0]} POST {self.path}  -> 404 unknown channel", flush=True)
                return self.reply(404)
            state["app"] = arg
            note = f"  now playing {APPS[arg]}"
        elif action not in ("keydown", "keyup"):
            return self.reply(404)
        print(f"{self.client_address[0]} POST {self.path}{note}", flush=True)
        self.reply(200)


print(f"Fake Roku listening on :8060{' (denying all)' if DENY else ''}", flush=True)
ThreadingHTTPServer(("0.0.0.0", 8060), Handler).serve_forever()
