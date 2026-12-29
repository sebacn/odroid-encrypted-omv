"""End-to-end tests: real server and real client.sh, fake Telegram, Viber and cryptroot-unlock."""
import hashlib
import hmac
import json
import os
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "server"))
sys.dont_write_bytecode = True
import hc4_unlock_server as srv  # noqa: E402

TOKEN, HERE, THERE = "a" * 64, "b" * 64, "c" * 64
DEVICES = {"hc4": {"token_sha256": hashlib.sha256(TOKEN.encode()).hexdigest(), "key_part": THERE}}
SHELL = os.environ.get("CLIENT_SHELL", "sh").split()


class FakeApi(BaseHTTPRequestHandler):
    """Records what Telegram and Viber would receive."""
    calls = None

    def log_message(self, *args):
        pass

    def do_POST(self):
        data = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        self.calls.append((self.path.rsplit("/", 1)[1], data))
        body = json.dumps({"ok": True, "result": {}, "status": self.server.viber_status}).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def start(server):
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


class Base(unittest.TestCase):
    notify = "telegram, viber"
    limits = {"min_interval": 0}
    deny_poweroff = "no"

    def setUp(self):
        self.calls = []
        self.fake = start(ThreadingHTTPServer(
            ("127.0.0.1", 0), type("Api", (FakeApi,), {"calls": self.calls})))
        self.fake.viber_status = 0
        api = f"http://127.0.0.1:{self.fake.server_port}"
        self.app = srv.App({"notify": self.notify, "telegram_token": "T", "telegram_user": "42",
                            "viber_token": "V", "viber_user": "me=", "telegram_api": api,
                            "viber_api": api, "deny_poweroff": self.deny_poweroff}, DEVICES, **self.limits)
        self.server = start(srv.make_server(("127.0.0.1", 0), self.app))
        self.url = f"http://127.0.0.1:{self.server.server_port}/hc4-unlock"
        for server in (self.fake, self.server):
            self.addCleanup(server.server_close)
            self.addCleanup(server.shutdown)

    def http(self, path, method="GET", token=TOKEN, body=None, headers=None):
        req = urllib.request.Request(self.url + path, body, {
            "Authorization": f"Bearer {token}", **(headers or {})}, method=method)
        try:
            with urllib.request.urlopen(req, timeout=5) as resp:
                return resp.status, resp.read().decode()
        except urllib.error.HTTPError as err:
            with err:
                return err.code, err.read().decode()

    def press_telegram(self, data, user=42):
        self.app.notifiers["telegram"].handle({"callback_query": {
            "id": "1", "from": {"id": user}, "data": data}})

    def press_viber(self, text, user="me=", key=b"V"):
        body = json.dumps({"event": "message", "sender": {"id": user},
                           "message": {"type": "text", "text": text}}).encode()
        sig = hmac.new(key, body, hashlib.sha256).hexdigest()
        return self.http("/viber", "POST", body=body,
                         headers={"X-Viber-Content-Signature": sig})[0]


class ServerTest(Base):
    def test_both_apps_get_buttons(self):
        code, rid = self.http("/request", "POST", headers={"X-Real-IP": "192.0.2.1"})
        self.assertEqual(code, 200)
        (_, telegram), (_, viber) = self.calls
        self.assertEqual(telegram["reply_markup"]["inline_keyboard"][0][0]["callback_data"],
                         f"approve:{rid}")
        self.assertEqual(viber["keyboard"]["Buttons"][1]["ActionBody"], f"deny:{rid}")
        self.assertIn("192.0.2.1", telegram["text"])
        self.assertNotIn(THERE, json.dumps(self.calls))

    def test_key_is_released_once_and_only_after_approval(self):
        rid = self.http("/request", "POST")[1]
        self.assertEqual(self.http(f"/request/{rid}"), (202, "pending"))
        self.press_telegram(f"approve:{rid}")
        self.assertEqual(self.http(f"/request/{rid}"), (200, THERE))
        self.assertEqual(self.http(f"/request/{rid}")[0], 404)

    def test_viber_approves(self):
        rid = self.http("/request", "POST")[1]
        self.assertEqual(self.press_viber(f"approve:{rid}"), 200)
        self.wait_state(rid, 200)

    def wait_state(self, rid, want):
        for _ in range(50):
            code = self.http(f"/request/{rid}")[0]
            if code == want:
                return
            time.sleep(0.02)
        self.fail(f"still {code}")

    def test_strangers_and_forged_presses_are_ignored(self):
        rid = self.http("/request", "POST")[1]
        self.press_telegram(f"approve:{rid}", user=43)
        self.assertEqual(self.press_viber(f"approve:{rid}", user="other="), 200)
        self.assertEqual(self.press_viber(f"approve:{rid}", key=b"wrong"), 401)
        time.sleep(0.2)
        self.assertEqual(self.http(f"/request/{rid}")[0], 202)

    def test_first_answer_counts(self):
        rid = self.http("/request", "POST")[1]
        self.press_telegram(f"deny:{rid}")
        self.press_telegram(f"approve:{rid}")
        self.assertEqual(self.http(f"/request/{rid}"), (403, "denied"))

    def test_wrong_token(self):
        rid = self.http("/request", "POST")[1]
        self.press_telegram(f"approve:{rid}")
        self.assertEqual(self.http(f"/request/{rid}", token="x")[0], 401)
        self.assertEqual(self.http("/request", "POST", token="x")[0], 401)

    def test_new_request_replaces_old_one(self):
        old = self.http("/request", "POST")[1]
        self.http("/request", "POST")
        self.press_telegram(f"approve:{old}")
        self.assertEqual(self.http(f"/request/{old}")[0], 404)

    def test_undelivered_message_is_an_error(self):
        self.app.notifiers.pop("telegram")
        self.fake.viber_status = 5
        self.assertEqual(self.http("/request", "POST")[0], 502)

    def test_events(self):
        for event in srv.EVENTS:
            self.assertEqual(self.http("/event", "POST", body=event.encode())[0], 200)
        self.assertEqual(len(self.calls), 2 * len(srv.EVENTS))     # both apps
        self.assertIn("hc4", self.calls[0][1]["text"])
        self.assertEqual(self.http("/event", "POST", body=b"anything else")[0], 400)
        self.assertEqual(self.http("/event", "POST", token="x", body=b"failed")[0], 401)
        self.assertEqual(len(self.calls), 2 * len(srv.EVENTS))

    def test_repeated_event_is_limited(self):
        self.app.requests.min_interval = 60
        self.assertEqual(self.http("/event", "POST", body=b"failed")[0], 200)
        self.assertEqual(self.http("/event", "POST", body=b"failed")[0], 429)

    def test_oversized_body(self):
        self.assertEqual(self.http("/viber", "POST", body=b"x" * 70000)[0], 413)


class DataDisksTest(unittest.TestCase):
    """data-disks.sh with fake system commands. No real disk is touched."""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        for name in ("bin", "mapper", "mounted"):
            (self.dir / name).mkdir()
        (self.dir / "crypttab").write_text(
            "# comment\narmbian-root UUID=r none luks,initramfs\n"
            "luks-a\tUUID=a\t/etc/luks-keys/a\tluks,nofail\n"
            "luks-b\tUUID=b\t/etc/luks-keys/b\tluks,nofail\n")
        (self.dir / "fstab").write_text(
            "UUID=r / btrfs defaults 0 1\nUUID=a /srv/disk\\040a ext4 nofail 0 2\n"
            "UUID=b /srv/b ext4 nofail 0 2\nUUID=usb /srv/usb ext4 nofail 0 2\n")
        for name, text in (
                ("findfs", f'[ "$1" = UUID=usb ] && echo /dev/sdz1 || echo "{self.dir}/mapper/x"'),
                ("mountpoint", f'[ -e "{self.dir}/mounted/${{2##*/}}" ]'),
                ("udevadm", ":"), ("systemctl", f'echo "$*" >> "{self.dir}/systemctl"')):
            (self.dir / "bin" / name).write_text(f"#!/bin/sh\n{text}\n")
            (self.dir / "bin" / name).chmod(0o755)

    def start(self, cmd="wait", timeout="1"):
        return subprocess.Popen(
            [ROOT / "hc4/data-disks.sh", cmd], text=True, stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT, env={
                "PATH": f"{self.dir}/bin:{os.environ['PATH']}", "TIMEOUT": timeout,
                "CRYPTTAB": str(self.dir / "crypttab"), "FSTAB": str(self.dir / "fstab"),
                "MAPPER": str(self.dir / "mapper"), "SKIP": str(self.dir / "skip")})

    def run_it(self, **kwargs):
        proc = self.start(**kwargs)
        return proc.communicate(timeout=20)[0], proc.returncode

    def unlock(self, *names):
        for name in names:
            (self.dir / "mapper" / f"luks-{name}").touch()

    def reported(self):
        return (self.dir / "systemctl").read_text()

    def test_waits_for_both_disks_and_mounts(self):
        proc = self.start(timeout="15")
        self.unlock("a")
        time.sleep(1.2)
        self.assertIsNone(proc.poll())
        self.unlock("b")
        time.sleep(1.2)
        self.assertIsNone(proc.poll())      # open, but not mounted
        for name in ("disk a", "b"):
            (self.dir / "mounted" / name).touch()
        out = proc.communicate(timeout=10)[0]
        self.assertEqual((proc.returncode, out), (0, "Data disks are ready.\n"))
        self.assertIn("report@ok", self.reported())

    def test_missing_disk_fails(self):
        self.unlock("a")
        out, code = self.run_it()
        self.assertEqual(code, 1)
        self.assertIn("locked: luks-b", out)
        self.assertNotIn("armbian-root", out)
        self.assertIn("report@failed", self.reported())

    def test_unmounted_disk_fails(self):
        self.unlock("a", "b")
        (self.dir / "mounted/b").touch()
        out, code = self.run_it()
        self.assertEqual(code, 1)
        self.assertIn("not mounted: /srv/disk a", out)
        self.assertNotIn("usb", out)

    def test_no_data_disks_does_not_wait(self):
        (self.dir / "crypttab").write_text("armbian-root UUID=r none luks,initramfs\n")
        self.assertEqual(self.run_it(), ("No encrypted data disks.\n", 0))

    def test_start_anyway(self):
        (self.dir / "skip").touch()
        self.assertEqual(self.run_it()[1], 0)


@unittest.skipUnless(os.geteuid() == 0, "needs root")
class ServerInstallTest(unittest.TestCase):
    """server/install.sh piped into bash, in a temporary folder with a fake docker."""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        (self.dir / "bin").mkdir()
        docker = self.dir / "bin/docker"
        docker.write_text(f'#!/bin/sh\necho "$*" >> {self.dir}/docker\n'
                          '[ "$*" != "network inspect wrong" ]\n')
        docker.chmod(0o755)
        self.data = self.dir / "opt/data"

    def pipe(self, *args, raw=ROOT / "server"):
        with open(ROOT / "server/install.sh", encoding="utf-8") as script:
            return subprocess.run(["bash", "-s", "--", *args], stdin=script, text=True,
                                  capture_output=True, timeout=20, cwd=self.dir, env={
                                      "PATH": f"{self.dir}/bin:{os.environ['PATH']}",
                                      "DIR": str(self.dir / "opt"), "RAW": f"file://{raw}"})

    def test_install_then_update_keeps_settings(self):
        first = self.pipe("proxy")
        self.assertEqual(first.returncode, 0, first.stderr)
        self.assertIn("Add your bot token", first.stdout)
        self.assertNotIn("compose up", (self.dir / "docker").read_text())
        config = self.data / "config.ini"
        self.assertEqual((config.stat().st_mode & 0o777, config.stat().st_uid), (0o600, 10001))
        self.assertEqual(self.data.stat().st_mode & 0o777, 0o700)
        text = config.read_text().replace("telegram_token =", "telegram_token = T")
        config.write_text(text)
        (self.data / "devices.json").write_text("{}")
        again = self.pipe()                      # remembers the network
        self.assertEqual(again.returncode, 0, again.stderr)
        self.assertEqual(config.read_text(), text)
        self.assertTrue((self.data / "devices.json").exists())
        self.assertIn("compose up -d --build", (self.dir / "docker").read_text())

    def test_wrong_network_or_failed_download_changes_nothing(self):
        self.assertEqual(self.pipe("wrong").returncode, 1)
        self.assertEqual(self.pipe("proxy", raw=self.dir / "none").returncode, 1)
        self.assertFalse((self.dir / "opt").exists())


class LimitTest(unittest.TestCase):
    def test_times(self):
        now = [0]
        reqs = srv.Requests(DEVICES, clock=lambda: now[0])
        rid = reqs.create("hc4")
        now[0] = 59
        self.assertIsNone(reqs.create("hc4"))
        now[0] = 1799
        self.assertEqual(reqs.decide(rid, True), "hc4")
        now[0] = 1799 + 120
        self.assertEqual(reqs.fetch("hc4", rid), ("gone", None))
        rid = reqs.create("hc4")
        now[0] += 1800
        self.assertIsNone(reqs.decide(rid, True))


class ClientTest(Base):
    """client.sh over real HTTPS, with cryptroot-unlock replaced by a recorder."""

    def setUp(self):
        super().setUp()
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        for name in ("srv", "other"):
            subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt",
                            "ec_paramgen_curve:P-256", "-nodes", "-days", "2",
                            "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost",
                            "-keyout", self.dir / f"{name}.key", "-out", self.dir / f"{name}.crt"],
                           check=True, capture_output=True)
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain(self.dir / "srv.crt", self.dir / "srv.key")
        self.server.socket = ctx.wrap_socket(self.server.socket, server_side=True)
        (self.dir / "config").write_text(
            f"URL=https://localhost:{self.server.server_port}/hc4-unlock\n"
            f"TOKEN={TOKEN}\nKEY_PART={HERE}\n")
        (self.dir / "built").write_text("1700000000\n")
        (self.dir / "resolv").write_text("nameserver 127.0.0.1\n")
        (self.dir / "bin").mkdir()
        (self.dir / "mapper").mkdir()
        (self.dir / "crypttab").write_text("armbian-root UUID=x none luks,initramfs\n")
        # poweroff and sysrq are fakes: the tests must never stop this computer
        for name, text in (("poweroff", f"echo \"$@\" > {self.dir}/off"),
                           ("cryptroot-unlock", f"cat > {self.dir}/key"),
                           ("date", f"echo \"$@\" >> {self.dir}/date")):
            (self.dir / "bin" / name).write_text(f"#!/bin/sh\n{text}\n")
            (self.dir / "bin" / name).chmod(0o755)

    def client(self, *args, ca="srv"):
        proc = subprocess.Popen([*SHELL, ROOT / "hc4/client.sh", *args], env={
            "PATH": f"{self.dir}/bin:{os.environ['PATH']}", "CONF": str(self.dir),
            "CA": str(self.dir / f"{ca}.crt"), "RUN": str(self.dir), "POLL": "0.1",
            "KMSG": str(self.dir / "log"), "RETRY": "0.1", "RESOLV": str(self.dir / "resolv"),
            "SYSRQ": str(self.dir / "sysrq"), "MAPPER": str(self.dir / "mapper"),
            "CRYPTTAB": str(self.dir / "crypttab")})
        self.addCleanup(proc.wait)
        self.addCleanup(proc.kill)
        return proc

    def pending(self):
        for _ in range(100):
            if "hc4" in self.app.requests.active and self.calls:
                return self.app.requests.active["hc4"]["id"]
            time.sleep(0.05)
        self.fail("no request arrived")

    def test_approve(self):
        proc = self.client()
        self.press_telegram(f"approve:{self.pending()}")
        proc.wait(10)
        self.assertEqual((self.dir / "key").read_text(), HERE + THERE)

    def test_deny(self):
        proc = self.client()
        self.press_telegram(f"deny:{self.pending()}")
        proc.wait(10)
        self.assertFalse((self.dir / "key").exists())
        self.assertFalse((self.dir / "off").exists())
        self.assertFalse((self.dir / "sysrq").exists())

    def test_failed_unlock_is_reported(self):
        (self.dir / "bin/cryptroot-unlock").write_text("#!/bin/sh\nexit 1\n")
        proc = self.client()
        self.press_telegram(f"approve:{self.pending()}")
        proc.wait(15)
        self.assertIn("failed", self.calls[-1][1]["text"])
        self.assertFalse((self.dir / "hc4-unlock.approved").exists())

    def test_start_is_reported(self):
        self.client("event", "unlocked-approved").wait(15)
        self.assertEqual(len(self.calls), 2)
        self.assertIn("the system is starting", self.calls[0][1]["text"])

    def use_access(self, seen):
        """Act like Cloudflare Access: record the headers and block requests without them."""
        handler = self.server.RequestHandlerClass
        real = handler.device

        def device(request):
            seen.append((request.headers.get("CF-Access-Client-Id"),
                         request.headers.get("CF-Access-Client-Secret")))
            return real(request) if seen[-1] == ("id.access", "cfast_x") else None
        handler.device = device

    def test_access_token_is_sent(self):
        seen = []
        self.use_access(seen)
        with open(self.dir / "config", "a", encoding="utf-8") as config:
            config.write("CF_ID=id.access\nCF_SECRET=cfast_x\n")
        proc = self.client()
        self.press_telegram(f"approve:{self.pending()}")
        proc.wait(10)
        self.assertEqual((self.dir / "key").read_text(), HERE + THERE)
        self.assertEqual(set(seen), {("id.access", "cfast_x")})

    def test_check(self):
        self.assertEqual(self.client("check").wait(10), 0)
        seen = []
        self.use_access(seen)
        self.assertEqual(self.client("check").wait(10), 1)
        self.assertEqual(seen, [(None, None)])      # nothing sent when not set
        self.assertEqual(self.calls, [])            # and no message to the phone

    def test_event_without_network_does_not_wait(self):
        (self.dir / "resolv").write_text("")
        self.client("event", "unlocked-other").wait(3)
        self.assertEqual(self.calls, [])

    def test_asks_again_after_server_restart(self):
        proc = self.client()
        first = self.pending()
        self.app.requests.active.clear()
        for _ in range(100):
            rid = self.pending()
            if rid != first:
                break
            time.sleep(0.05)
        self.press_telegram(f"approve:{rid}")
        proc.wait(10)
        self.assertEqual((self.dir / "key").read_text(), HERE + THERE)

    def test_bad_certificate_sets_clock_but_sends_no_token(self):
        self.client(ca="other")
        time.sleep(1.5)
        self.assertEqual(self.calls, [])
        self.assertRegex((self.dir / "date").read_text(), r"^-s @\d{10}\n")


class PowerOffTest(ClientTest):
    """The same client tests with deny_poweroff = yes, where only Deny differs."""
    deny_poweroff = "yes"

    def test_deny(self):
        proc = self.client()
        rid = self.pending()
        self.assertIn("power off", json.dumps(self.calls[0][1]))
        self.press_telegram(f"deny:{rid}")
        proc.wait(15)
        self.assertEqual((self.dir / "off").read_text(), "-f\n")
        self.assertEqual((self.dir / "sysrq").read_text(), "o\n")
        self.assertIn("denied, powering off now", self.calls[-1][1]["text"])
        self.assertFalse((self.dir / "key").exists())

    def test_already_unlocked_stays_on(self):
        (self.dir / "mapper/armbian-root").touch()
        proc = self.client()
        self.press_telegram(f"deny:{self.pending()}")
        proc.wait(10)
        self.assertFalse((self.dir / "off").exists())
        self.assertFalse((self.dir / "sysrq").exists())

    def test_no_answer(self):
        self.app.requests.pending_ttl = 1
        proc = self.client()
        self.pending()
        self.assertIn("powers off in 10 min", self.calls[0][1]["text"])
        proc.wait(20)
        self.assertEqual((self.dir / "off").read_text(), "-f\n")
        self.assertFalse((self.dir / "key").exists())
        self.assertIn("no answer", self.calls[-1][1]["text"])

    def test_viber_label(self):
        self.client()
        self.pending()
        for _ in range(50):
            if len(self.calls) > 1:
                break
            time.sleep(0.05)
        self.assertIn("power off", self.calls[1][1]["keyboard"]["Buttons"][1]["Text"])


class TimeoutTest(unittest.TestCase):
    def test_expiry(self):
        now = [0]
        reqs = srv.Requests(DEVICES, pending_ttl=600, poweroff_on_timeout=True,
                            clock=lambda: now[0])
        rid = reqs.create("hc4")
        now[0] = 599
        self.assertEqual(reqs.fetch("hc4", rid)[0], "pending")
        now[0] = 600
        self.assertIsNone(reqs.decide(rid, True))   # too late to approve
        self.assertEqual(reqs.fetch("hc4", rid)[0], "timeout")
        self.assertEqual(reqs.fetch("hc4", rid)[0], "timeout")
        rid = reqs.create("hc4")                    # started again: a new chance
        self.assertEqual(reqs.decide(rid, True), "hc4")
        now[0] += 120                               # approved but not fetched
        self.assertEqual(reqs.fetch("hc4", rid)[0], "gone")

    def test_setting(self):
        def app(**conf):
            return srv.App({"notify": "telegram", "telegram_token": "T", **conf}, DEVICES)
        off = app(poweroff_timeout="5")
        self.assertFalse(off.requests.poweroff_on_timeout)
        self.assertEqual(off.requests.pending_ttl, 1800)
        self.assertEqual(app(deny_poweroff="yes").requests.pending_ttl, 600)
        self.assertEqual(app(deny_poweroff="yes", poweroff_timeout="5").requests.pending_ttl, 300)
        self.assertFalse(app(deny_poweroff="yes", poweroff_timeout="0")
                         .requests.poweroff_on_timeout)
        for bad in ("-1", "x", "1441", ""):
            with self.assertRaises(SystemExit):
                app(deny_poweroff="yes", poweroff_timeout=bad)


class ConfigTest(unittest.TestCase):
    def test_deny_poweroff_values(self):
        self.assertFalse(srv.yes_no({}, "deny_poweroff"))
        self.assertTrue(srv.yes_no({"deny_poweroff": "Yes"}, "deny_poweroff"))
        with self.assertRaises(SystemExit):
            srv.yes_no({"deny_poweroff": "maybe"}, "deny_poweroff")


if __name__ == "__main__":
    unittest.main()
