"""Test the PHP site on a local web server with a temporary database. Needs PHP and SQLite."""
import http.client
import os
import re
import shutil
import socket
import sqlite3
import subprocess
import tempfile
import time
import unittest
from pathlib import Path
from urllib.parse import urlencode

ROOT = Path(__file__).resolve().parent.parent
COOKIE = "__Host-visitor"


@unittest.skipUnless(shutil.which("php"), "PHP is not installed")
class Site(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.env = {**os.environ, "LAB_DATA_DIR": self.tmp.name}
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            self.port = s.getsockname()[1]
        self.start()

    def start(self):
        self.server = subprocess.Popen(
            ["php", "-d", "display_errors=0", "-S", f"127.0.0.1:{self.port}", "-t", str(ROOT / "site/public")],
            env=self.env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.addCleanup(self.server.wait)
        self.addCleanup(self.server.terminate)
        for _ in range(50):
            try:
                if self.request("GET", "/?health=1")[2] == "ok":
                    return
            except OSError:
                pass
            time.sleep(0.1)
        self.fail("The site did not start")

    def request(self, method, path, data=None, cookie=None, address="203.0.113.5:1234"):
        headers = {"CloudFront-Viewer-Address": address}
        if cookie:
            headers["Cookie"] = f"{COOKIE}={cookie}"
        if data is not None:
            headers["Content-Type"] = "application/x-www-form-urlencoded"
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=10)
        conn.request(method, path, urlencode(data) if data is not None else None, headers)
        r = conn.getresponse()
        result = r.status, r.headers, r.read().decode()
        conn.close()
        return result

    def visit(self):
        _, headers, body = self.request("GET", "/")
        cookie = re.search(rf"{COOKIE}=([0-9a-f]{{32}})", headers["Set-Cookie"]).group(1)
        return cookie, re.search(r'name="token" value="([0-9a-f]{64})"', body).group(1)

    def post(self, data, visitor=None, **kw):
        cookie, token = visitor or self.visit()
        status, headers, _ = self.request("POST", "/", {"token": token, **data}, cookie, **kw)
        self.assertEqual(status, 303)
        return headers["Location"].split("notice=")[1]

    def moderate(self, *args):
        return subprocess.run(["php", str(ROOT / "site/app/moderate.php"), *args], env=self.env,
                              capture_output=True, text=True, check=False)

    def rows(self, sql):
        db = sqlite3.connect(Path(self.tmp.name) / "site.db")
        try:
            return db.execute(sql).fetchall()
        finally:
            db.close()

    def test_message_stays_hidden_until_approved_and_is_escaped(self):
        attack = "<script>alert(1)</script>"
        self.assertEqual(self.post({"action": "message", "name": attack, "message": attack}), "thanks")
        self.assertNotIn("alert(1)", self.request("GET", "/")[2])
        self.assertIn("1 waiting", self.moderate("list").stdout)
        self.assertEqual(self.moderate("approve", "1").returncode, 0)
        body = self.request("GET", "/")[2]
        self.assertIn("&lt;script&gt;alert(1)&lt;/script&gt;", body)
        self.assertNotIn("<script", body)
        self.moderate("reject", "1")
        self.assertNotIn("alert(1)", self.request("GET", "/")[2])
        self.assertEqual(self.moderate("approve", "99").returncode, 1)
        self.assertEqual(self.moderate("approve", "1 OR 1=1").returncode, 2)

    def test_data_is_kept_when_the_server_is_replaced(self):
        visitor = self.visit()
        self.post({"action": "vote", "choice": "ps"}, visitor)
        self.post({"action": "message", "name": "Keep", "message": "Saved message"}, visitor)
        self.moderate("approve", "1")
        self.server.terminate()
        self.server.wait()
        self.start()
        body = self.request("GET", "/")[2]
        self.assertIn("Saved message", body)
        self.assertIn("1 total", body)
        # The security key is saved too, so this browser still has only one vote.
        self.assertEqual(self.post({"action": "vote", "choice": "ad"}, visitor), "voted")
        self.assertEqual(self.rows("SELECT choice FROM votes"), [("ad",)])

    def test_visitors_cannot_approve_their_own_message(self):
        self.post({"action": "message", "name": "A", "message": "Hi", "status": "approved"})
        self.assertEqual(self.rows("SELECT status FROM messages"), [("pending",)])

    def test_one_vote_per_browser_and_it_can_change(self):
        visitor = self.visit()
        self.assertEqual(self.post({"action": "vote", "choice": "ad"}, visitor), "voted")
        self.assertEqual(self.post({"action": "vote", "choice": "dns"}, visitor), "voted")
        self.assertEqual(self.rows("SELECT choice FROM votes"), [("dns",)])
        self.assertEqual(self.post({"action": "vote", "choice": "other"}, visitor), "invalid")
        self.assertIn("1 total", self.request("GET", "/")[2])

    def test_rejects_forged_requests(self):
        cookie, token = self.visit()
        other_cookie, _ = self.visit()
        vote = {"action": "vote", "choice": "ad"}
        for visitor in ((None, token), (cookie, "0" * 64), (other_cookie, token), ("bad", token)):
            self.assertEqual(self.post(vote, visitor), "expired")
        status, headers, _ = self.request("POST", "/", {"token[]": token, **vote}, cookie)
        self.assertEqual((status, headers["Location"]), (303, "/?notice=expired"))
        self.assertEqual(self.rows("SELECT * FROM votes"), [])

    def test_limits_entries_and_stores_no_address(self):
        visitor = self.visit()
        results = [self.post({"action": "vote", "choice": "ad"}, visitor) for _ in range(7)]
        # The count restarts every 10 minutes, so allow for a new period during the test.
        if results[-1] != "limit":
            results = [self.post({"action": "vote", "choice": "ad"}, visitor) for _ in range(7)]
        self.assertEqual(results[-1], "limit")
        self.assertEqual(self.post({"action": "vote", "choice": "ad"}, address="198.51.100.9:99"), "voted")
        stored = b"".join(p.read_bytes() for p in Path(self.tmp.name).iterdir())
        self.assertNotIn(b"203.0.113.5", stored)
        self.assertNotIn(b"198.51.100.9", stored)

    def change_db(self, sql, rows=((),)):
        db = sqlite3.connect(Path(self.tmp.name) / "site.db")
        db.executemany(sql, rows)
        db.commit()
        db.close()

    def test_invalid_entries_do_not_use_the_limits(self):
        visitor = self.visit()
        for _ in range(8):
            self.assertEqual(self.post({"action": "vote", "choice": "other"}, visitor), "invalid")
            self.assertEqual(self.post({"action": "message", "name": "", "message": ""}, visitor), "invalid")
        self.assertEqual(self.rows("SELECT * FROM limits"), [])

    def test_full_message_limit_does_not_block_votes(self):
        message = {"action": "message", "name": "A", "message": "Hi"}
        self.assertEqual(self.post(message), "thanks")
        # Include the next hour, in case it starts during the test.
        hour = int(time.time()) // 3600
        self.change_db("INSERT OR REPLACE INTO limits VALUES (?, 300, 9999999999)",
                       [(f"site:message:{hour}",), (f"site:message:{hour + 1}",)])
        self.assertEqual(self.post(message, address="192.0.2.1:1"), "limit")
        self.assertEqual(self.post({"action": "vote", "choice": "ad"}, address="192.0.2.2:1"), "voted")

    def test_one_ipv6_network_is_one_visitor(self):
        vote = {"action": "vote", "choice": "ad"}
        # Allow for a new 10-minute period during the test.
        results = [self.post(vote, address=f"2001:db8:1:2::{i:x}:443") for i in range(1, 15)]
        self.assertIn("limit", results)
        self.assertEqual(self.post(vote, address="2001:db8:1:3::1:443"), "voted")

    def test_repeated_message_is_saved_once(self):
        visitor = self.visit()
        message = {"action": "message", "name": "A", "message": "Hi"}
        self.assertEqual(self.post(message, visitor), "thanks")
        self.assertEqual(self.post(message, visitor), "thanks")
        self.assertEqual(self.rows("SELECT COUNT(*) FROM messages"), [(1,)])
        self.assertEqual(self.post({**message, "message": "Hi again"}, visitor), "thanks")
        self.assertEqual(self.post(message, address="192.0.2.1:1"), "thanks")
        self.assertEqual(self.rows("SELECT COUNT(*) FROM messages"), [(3,)])

    def test_database_growth_is_limited(self):
        visitor = self.visit()
        self.assertEqual(self.post({"action": "vote", "choice": "ad"}, visitor), "voted")
        self.change_db("INSERT INTO votes VALUES (?, 'ad')", [(str(i),) for i in range(99999)])
        self.assertEqual(self.post({"action": "vote", "choice": "ad"}, address="192.0.2.1:1"), "closed")
        self.assertEqual(self.post({"action": "vote", "choice": "dns"}, visitor), "voted")
        self.assertEqual(self.rows("SELECT COUNT(*) FROM votes"), [(100000,)])
        self.change_db("INSERT INTO messages (name, body, status, created_at) VALUES ('A', 'B', 'rejected', 1)", [()] * 5000)
        self.assertEqual(self.post({"action": "message", "name": "A", "message": "Hi"}, address="192.0.2.2:1"), "full")

    def test_rejects_bad_text_spam_and_too_many_waiting_messages(self):
        bad = [("", "Hi"), ("A" * 41, "Hi"), ("A", ""), ("A", "x" * 501), ("A", b"\xff")]
        for i, (name, message) in enumerate(bad):
            result = self.post({"action": "message", "name": name, "message": message}, address=f"192.0.2.{i}:1")
            self.assertEqual(result, "invalid", (name, message))
        self.assertEqual(self.post({"action": "message", "name": "A", "message": "Buy", "website": "x"}), "thanks")
        self.assertEqual(self.rows("SELECT * FROM messages"), [])
        self.assertEqual(self.post({"action": "message", "name": "A\x1b[31m", "message": "One\r\nTwo\x07"}), "thanks")
        self.assertEqual(self.rows("SELECT name, body FROM messages"), [("A[31m", "One\nTwo")])
        db = sqlite3.connect(Path(self.tmp.name) / "site.db")
        db.executemany("INSERT INTO messages (name, body, created_at) VALUES ('A', 'B', 1)", [()] * 199)
        db.commit()
        db.close()
        self.assertEqual(self.post({"action": "message", "name": "A", "message": "Hi"}, address="192.0.2.99:1"), "full")

    def test_headers_cookie_and_private_files(self):
        _, headers, body = self.request("GET", "/?notice=<script>")
        self.assertNotIn("<script", body)
        for text in ("Secure", "HttpOnly", "SameSite=Strict", "path=/"):
            self.assertIn(text.lower(), headers["Set-Cookie"].lower())
        self.assertIn("default-src 'none'", headers["Content-Security-Policy"])
        self.assertEqual(headers["Cache-Control"], "no-store")
        for path in ("/../app/lib.php", "/app/moderate.php", "/site.db"):
            text = self.request("GET", path)[2]
            self.assertNotIn("<?php", text)
            self.assertNotIn("waiting", text)

    def test_database_failure_shows_no_details(self):
        shutil.move(Path(self.tmp.name) / "site.db", Path(self.tmp.name) / "old.db")
        (Path(self.tmp.name) / "site.db").mkdir()
        status, _, body = self.request("GET", "/")
        self.assertEqual((status, body), (503, "The site is temporarily unavailable."))


if __name__ == "__main__":
    unittest.main()
