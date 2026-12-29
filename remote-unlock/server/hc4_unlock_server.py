#!/usr/bin/env python3
"""Approve disk unlock requests from an HC4 in Telegram or Viber.

Stores only half of the disk key. The other half never leaves the HC4.
Needs Python 3.10+ and nothing else. See remote-unlock/README.md.
"""
import argparse
import configparser
import getpass
import hashlib
import hmac
import json
import os
import re
import secrets
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

PREFIX = "/hc4-unlock"
CONF_DIR = Path(os.environ.get("HC4_UNLOCK_DATA", "/data"))
MAX_BODY = 64 * 1024
ENROLL = re.compile(r"hc4unlock1:([a-z0-9-]{1,32}):([0-9a-f]{64}):([0-9a-f]{64})")
# What an HC4 may report, and the message for it
EVENTS = {
    "unlocked-approved": "✅ {}: disk unlocked after your approval, the system is starting.",
    "unlocked-other": "✅ {}: disk unlocked over SSH or on the console, the system is starting.",
    "failed": "❌ {}: approved, but unlocking the disk failed. Use SSH or the console.",
    "data-ok": "💾 {}: data disks unlocked and mounted.",
    "data-failed": "❌ {}: a data disk is missing or locked. File sharing was not started.",
    "poweroff-denied": "🔌 {}: denied, powering off now.",
    "poweroff-timeout": "🔌 {}: no answer, powering off now.",
}
DECISION = re.compile(r"(approve|deny):([0-9a-f]{16})")


def log(text):
    print(text, file=sys.stderr, flush=True)


def post_json(url, payload, headers=None, timeout=10):
    """POST JSON. Errors never contain the URL: Telegram puts the token in it."""
    req = urllib.request.Request(
        url, json.dumps(payload).encode(),
        {"Content-Type": "application/json", **(headers or {})})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return json.load(resp)
    except urllib.error.HTTPError as err:
        raise RuntimeError(f"HTTP {err.code}") from None
    except (OSError, ValueError) as err:
        raise RuntimeError(type(err).__name__) from None


def yes_no(conf, name):
    value = conf.get(name, "no").strip().lower()
    if value not in ("yes", "no"):
        raise SystemExit(f"{name}: use yes or no")
    return value == "yes"


def minutes(conf, name, default):
    value = conf.get(name, default).strip()
    if not re.fullmatch(r"[0-9]{1,4}", value) or int(value) > 1440:
        raise SystemExit(f"{name}: use whole minutes from 0 to 1440")
    return int(value)


class Requests:
    """Unlock requests, in memory only: a restart forgets them and the HC4 asks again."""

    def __init__(self, devices, pending_ttl=1800, approved_ttl=120, min_interval=60,
                 poweroff_on_timeout=False, clock=time.monotonic):
        self.devices, self.clock = devices, clock
        self.pending_ttl, self.approved_ttl = pending_ttl, approved_ttl
        self.min_interval = min_interval
        self.poweroff_on_timeout = poweroff_on_timeout
        self.lock = threading.Lock()
        self.active = {}      # device -> {"id", "state", "until"}
        self.last_sent = {}   # device -> time of the last message
        self.last_event = {}  # (device, event) -> time of the last message

    def authenticate(self, token):
        digest = hashlib.sha256(token.encode()).hexdigest()
        found = None
        for name, dev in self.devices.items():
            if hmac.compare_digest(digest, dev["token_sha256"]):
                found = name
        return found

    def create(self, device):
        """Return a new request id, or None if the last message was too recent."""
        with self.lock:
            now = self.clock()
            if now - self.last_sent.get(device, float("-inf")) < self.min_interval:
                return None
            self.last_sent[device] = now
            rid = secrets.token_hex(8)
            self.active[device] = {"id": rid, "state": "pending",
                                   "until": now + self.pending_ttl}
            return rid

    def allow_event(self, device, event):
        """Limit repeated messages, in case someone has the device's token."""
        with self.lock:
            now = self.clock()
            if now - self.last_event.get((device, event), float("-inf")) < self.min_interval:
                return False
            self.last_event[device, event] = now
            return True

    def forget_event(self, device, event):
        with self.lock:
            self.last_event.pop((device, event), None)

    def cancel(self, device, rid):
        with self.lock:
            if self.active.get(device, {}).get("id") == rid:
                del self.active[device]
                self.last_sent.pop(device, None)

    def _live(self, device):
        req = self.active.get(device)
        if req and self.clock() >= req["until"]:
            if req["state"] == "pending" and self.poweroff_on_timeout:
                # Remember it until the HC4 has been told or asks again
                req.update(state="timeout", until=float("inf"))
                return req
            del self.active[device]
            return None
        return req

    def decide(self, rid, approve):
        """Only the first answer to a pending request counts."""
        with self.lock:
            for device in list(self.active):
                req = self._live(device)
                if req and req["id"] == rid and req["state"] == "pending":
                    req["state"] = "approved" if approve else "denied"
                    if approve:
                        req["until"] = self.clock() + self.approved_ttl
                    return device
        return None

    def fetch(self, device, rid):
        """Return (state, key half). The key half is handed out once."""
        with self.lock:
            req = self._live(device)
            if not req or req["id"] != rid:
                return "gone", None
            if req["state"] == "approved":
                del self.active[device]
                return "approved", self.devices[device]["key_part"]
            return req["state"], None


class App:
    def __init__(self, conf, devices, **limits):
        self.poweroff = yes_no(conf, "deny_poweroff")
        self.timeout = minutes(conf, "poweroff_timeout", "10") if self.poweroff else 0
        if self.timeout:
            limits = {"pending_ttl": self.timeout * 60, "poweroff_on_timeout": True, **limits}
        self.requests = Requests(devices, **limits)
        self.deny_label = "⛔ Deny and power off" if self.poweroff else "⛔ Deny"
        self.notifiers = {}
        names = [n.strip() for n in conf.get("notify", "").split(",") if n.strip()]
        for name in names:
            if name not in NOTIFIERS:
                raise SystemExit(f"notify: unknown app '{name}', use telegram, viber or both")
            self.notifiers[name] = NOTIFIERS[name](conf, self)
        if not self.notifiers:
            raise SystemExit("notify: set telegram, viber or both")

    def notify(self, text, rid=None):
        """Send to every app. True if at least one accepted the message."""
        sent = False
        for name, notifier in self.notifiers.items():
            try:
                notifier.send(text, rid)
                sent = True
            except RuntimeError as err:
                log(f"{name}: message not sent: {err}")
        return sent

    def answer(self, data):
        """Handle a button press from a verified owner and return the reply."""
        match = DECISION.fullmatch(data)
        if not match:
            return None
        approve = match[1] == "approve"
        device = self.requests.decide(match[2], approve)
        if not device:
            return "This request has expired or was already answered."
        log(f"{device}: {'approved' if approve else 'denied'}")
        if approve:
            return f"{device}: approved, unlocking."
        return f"{device}: denied{', it will power off' if self.poweroff else ''}."


class Telegram:
    def __init__(self, conf, app):
        self.app = app
        self.user = conf.get("telegram_user", "").strip()
        token = conf.get("telegram_token", "").strip()
        if not token:
            raise SystemExit("telegram_token is missing")
        self.api = f"{conf.get('telegram_api', 'https://api.telegram.org')}/bot{token}/"

    def call(self, method, http_timeout=10, **payload):
        reply = post_json(self.api + method, payload, timeout=http_timeout)
        if not reply.get("ok"):
            raise RuntimeError("rejected by Telegram")
        return reply["result"]

    def send(self, text, rid=None, chat=None):
        payload = {"chat_id": chat or self.user, "text": text}
        if not payload["chat_id"]:
            raise RuntimeError("telegram_user is not set")
        if rid:
            payload["reply_markup"] = {"inline_keyboard": [[
                {"text": "✅ Approve", "callback_data": f"approve:{rid}"},
                {"text": self.app.deny_label, "callback_data": f"deny:{rid}"}]]}
        self.call("sendMessage", **payload)

    def handle(self, update):
        query, message = update.get("callback_query"), update.get("message")
        if query:
            # The sender's id decides, not the chat
            if not self.user or str(query["from"]["id"]) != self.user:
                log("telegram: button press from another user ignored")
                return
            reply = self.app.answer(query.get("data", ""))
            if not reply:
                return
            try:
                self.call("answerCallbackQuery", callback_query_id=query["id"], text=reply)
            except RuntimeError:
                pass  # the decision already counts
            shown = query.get("message")
            if shown:
                self.call("editMessageText", chat_id=shown["chat"]["id"],
                          message_id=shown["message_id"],
                          text=f"{shown.get('text', '')}\n\n{reply}")
        elif message and message.get("text", "").strip().lower() in ("/id", "/start"):
            if message["chat"]["type"] == "private":
                self.send(f"Your Telegram user id: {message['from']['id']}",
                          chat=message["chat"]["id"])

    def poll(self):
        """Fetch button presses. Outgoing only, so no webhook is needed."""
        offset = 0
        while True:
            try:
                updates = self.call("getUpdates", http_timeout=65, timeout=50, offset=offset,
                                    allowed_updates=["message", "callback_query"])
            except RuntimeError as err:
                log(f"telegram: {err}, retrying")
                time.sleep(10)
                continue
            for update in updates:
                offset = update["update_id"] + 1
                try:
                    self.handle(update)
                except (RuntimeError, KeyError, TypeError) as err:
                    log(f"telegram: update failed: {type(err).__name__}")


class Viber:
    def __init__(self, conf, app):
        self.app = app
        self.user = conf.get("viber_user", "").strip()
        self.token = conf.get("viber_token", "").strip()
        if not self.token:
            raise SystemExit("viber_token is missing")
        self.api = conf.get("viber_api", "https://chatapi.viber.com/pa") + "/"

    def call(self, method, payload):
        reply = post_json(self.api + method, payload, {"X-Viber-Auth-Token": self.token})
        if reply.get("status") != 0:
            raise RuntimeError(f"Viber status {reply.get('status')}: "
                               f"{reply.get('status_message')}")
        return reply

    def send(self, text, rid=None, receiver=None):
        payload = {"receiver": receiver or self.user, "type": "text", "text": text,
                   "min_api_version": 6, "sender": {"name": "HC4 unlock"}}
        if not payload["receiver"]:
            raise RuntimeError("viber_user is not set")
        if rid:
            payload["keyboard"] = {"Type": "keyboard", "DefaultHeight": False, "Buttons": [
                {"Columns": 3, "Rows": 1, "ActionType": "reply", "Silent": True,
                 "ActionBody": f"{action}:{rid}", "Text": label}
                for action, label in (("approve", "✅ Approve"),
                                      ("deny", self.app.deny_label))]}
        self.call("send_message", payload)

    def signed(self, body, signature):
        want = hmac.new(self.token.encode(), body, hashlib.sha256).hexdigest()
        return hmac.compare_digest(want.encode(), signature.encode())

    def handle(self, event):
        if event.get("event") != "message":
            return
        sender = event["sender"]["id"]
        text = event["message"].get("text", "").strip()
        if text.lower() in ("id", "/id"):
            self.send(f"Your Viber user id: {sender}", receiver=sender)
        elif DECISION.fullmatch(text):
            if not self.user or sender != self.user:
                log("viber: button press from another user ignored")
                return
            self.send(self.app.answer(text))


NOTIFIERS = {"telegram": Telegram, "viber": Viber}


class Handler(BaseHTTPRequestHandler):
    timeout = 20
    server_version, sys_version = "hc4-unlock", ""
    app = None

    def log_message(self, *args):
        pass

    def reply(self, code, text=""):
        body = text.encode()
        self.send_response(code)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def device(self):
        scheme, _, token = self.headers.get("Authorization", "").partition(" ")
        return self.app.requests.authenticate(token) if scheme == "Bearer" else None

    def body(self):
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            return None
        return self.rfile.read(length) if 0 <= length <= MAX_BODY else None

    def do_GET(self):
        if self.path == f"{PREFIX}/time":
            return self.reply(200, str(int(time.time())))
        match = re.fullmatch(rf"{PREFIX}/request/([0-9a-f]{{16}})", self.path)
        if not match:
            return self.reply(404)
        device = self.device()
        if not device:
            return self.reply(401)
        state, key = self.app.requests.fetch(device, match[1])
        if key:
            log(f"{device}: key half delivered")
        if state == "denied" and self.app.poweroff:
            return self.reply(403, "poweroff-denied")
        if state == "timeout":
            return self.reply(403, "poweroff-timeout")
        return self.reply({"pending": 202, "denied": 403, "gone": 404,
                           "approved": 200}[state], key or state)

    def do_POST(self):
        body = self.body()
        if body is None:
            self.close_connection = True
            return self.reply(413)
        if self.path == f"{PREFIX}/request":
            return self.new_request()
        if self.path == f"{PREFIX}/event":
            return self.event(body.decode("ascii", "replace"))
        viber = self.app.notifiers.get("viber")
        if self.path == f"{PREFIX}/viber" and viber:
            if not viber.signed(body, self.headers.get("X-Viber-Content-Signature", "")):
                return self.reply(401)
            self.reply(200)  # Viber retries anything else
            try:
                viber.handle(json.loads(body))
            except (RuntimeError, ValueError, KeyError, TypeError, AttributeError) as err:
                log(f"viber: event failed: {err}")
            return None
        return self.reply(404)

    def event(self, event):
        device = self.device()
        if not device:
            return self.reply(401)
        if event not in EVENTS:
            return self.reply(400)
        if not self.app.requests.allow_event(device, event):
            return self.reply(429)
        log(f"{device}: {event}")
        if not self.app.notify(EVENTS[event].format(device)):
            self.app.requests.forget_event(device, event)
            return self.reply(502)
        return self.reply(200)

    def new_request(self):
        device = self.device()
        if not device:
            return self.reply(401)
        rid = self.app.requests.create(device)
        if not rid:
            return self.reply(429)
        address = re.sub(r"[^0-9a-fA-F.:]", "", self.headers.get("X-Real-IP", ""))[:45]
        when = time.strftime("%Y-%m-%d %H:%M:%S %Z")
        log(f"{device}: unlock requested from {address or 'unknown'}")
        limit = self.app.timeout
        warning = f"\nWithout an answer it powers off in {limit} min." if limit else ""
        if not self.app.notify(f"🔐 {device} wants to unlock its disk.\n"
                               f"Time: {when}\nInternet address: {address or 'unknown'}\n\n"
                               "Approve only if you expect it to start now." + warning, rid):
            self.app.requests.cancel(device, rid)
            return self.reply(502)
        return self.reply(200, rid)


class Server(ThreadingHTTPServer):
    daemon_threads = True


def make_server(address, app):
    return Server(address, type("BoundHandler", (Handler,), {"app": app}))


def load_conf():
    parser = configparser.ConfigParser(interpolation=None)
    with open(CONF_DIR / "config.ini", encoding="utf-8") as file:
        parser.read_file(file)
    return parser["server"]


def load_devices():
    try:
        return json.loads((CONF_DIR / "devices.json").read_text(encoding="utf-8"))
    except FileNotFoundError:
        return {}


def save_devices(devices):
    fd, tmp = tempfile.mkstemp(dir=CONF_DIR)  # created with mode 600
    with os.fdopen(fd, "w", encoding="utf-8") as file:
        json.dump(devices, file, indent=2)
    os.replace(tmp, CONF_DIR / "devices.json")


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(dest="cmd", required=True)
    sub.add_parser("serve", help="run the service")
    sub.add_parser("add-device", help="add an HC4: asks for the line its installer printed")
    sub.add_parser("remove-device", help="revoke an HC4").add_argument("name")
    sub.add_parser("test-message", help="send a test message to every configured app")
    sub.add_parser("viber-webhook", help="point the Viber bot at this server; replaces "
                   "the bot's current webhook").add_argument("url", help="https://your.domain")
    args = parser.parse_args()

    if args.cmd == "add-device":
        match = ENROLL.fullmatch(getpass.getpass("Paste the line from the HC4 (hidden): ").strip())
        if not match:
            raise SystemExit("That is not a valid line.")
        devices = load_devices()
        devices[match[1]] = {"token_sha256": match[2], "key_part": match[3]}
        save_devices(devices)
        print(f"Added {match[1]}. Now run: docker compose restart")
    elif args.cmd == "remove-device":
        devices = load_devices()
        if devices.pop(args.name, None) is None:
            raise SystemExit("No such device.")
        save_devices(devices)
        print(f"Removed {args.name}. Now run: docker compose restart")
    elif args.cmd == "test-message":
        if not App(load_conf(), {}).notify("HC4 unlock: test message."):
            raise SystemExit(1)
        print("Sent.")
    elif args.cmd == "viber-webhook":
        if not args.url.startswith("https://"):
            raise SystemExit("Viber needs an https:// address.")
        Viber(load_conf(), None).call("set_webhook", {
            "url": args.url.rstrip("/") + PREFIX + "/viber",
            "event_types": ["conversation_started"], "send_name": False, "send_photo": False})
        print("Webhook set.")
    else:
        conf = load_conf()
        host, _, port = conf.get("listen", "0.0.0.0:8787").rpartition(":")
        app = App(conf, load_devices())
        server = make_server((host, int(port)), app)
        if "telegram" in app.notifiers:
            threading.Thread(target=app.notifiers["telegram"].poll, daemon=True).start()
        log(f"listening on {host}:{port}, apps: {', '.join(app.notifiers)}")
        server.serve_forever()


if __name__ == "__main__":
    main()
