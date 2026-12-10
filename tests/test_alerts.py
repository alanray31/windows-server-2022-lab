"""Test the NFL Predictor alerts sign-up and the admin sign-in on a local web server.

Uses the same local server and temporary database as test_site.py. Needs PHP and SQLite.
"""
import http.client
import re
import shutil
import sqlite3
import unittest
from pathlib import Path
from urllib.parse import urlencode

import test_site

ALERTS = "__Host-visitor"


@unittest.skipUnless(shutil.which("php"), "PHP is not installed")
class Alerts(test_site.Site):
    def request(self, method, path, data=None, cookie=None, address="203.0.113.5:1234", headers_cookie=None):
        headers = {"CloudFront-Viewer-Address": address}
        if cookie or headers_cookie:
            headers["Cookie"] = headers_cookie or f"{ALERTS}={cookie}"
        if data is not None:
            headers["Content-Type"] = "application/x-www-form-urlencoded"
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=10)
        conn.request(method, path, urlencode(data) if data is not None else None, headers)
        r = conn.getresponse()
        result = r.status, r.headers, r.read().decode()
        conn.close()
        return result

    def db(self, sql, args=()):
        db = sqlite3.connect(Path(self.tmp.name) / "site.db")
        try:
            return db.execute(sql, args).fetchall()
        finally:
            db.close()

    def page(self):
        _, headers, body = self.request("GET", "/alerts.php")
        cookie = re.search(rf"{ALERTS}=([0-9a-f]{{32}})", headers["Set-Cookie"]).group(1)
        token = re.search(r'name="token" value="([0-9a-f]{64})"', body).group(1)
        return cookie, token

    def signup(self, data, visitor=None):
        cookie, token = visitor or self.page()
        status, headers, _ = self.request("POST", "/alerts.php", {"token": token, **data}, cookie)
        self.assertEqual(status, 303)
        return headers["Location"].split("notice=")[1]

    def test_page_links_back_to_be_fierce(self):
        status, _, body = self.request("GET", "/alerts.php")
        self.assertEqual(status, 200)
        for link in ("https://be-fierce.com/", "https://be-fierce.com/nfl/", "/admin.php"):
            self.assertIn(f'href="{link}"', body)

    def test_signup_needs_confirmation_before_alerts(self):
        self.assertEqual(self.signup({"email": "fan@example.com", "consent": "yes"}), "check")
        self.assertEqual(self.db("SELECT email, status FROM subscribers"), [("fan@example.com", "pending")])
        (body,) = self.db("SELECT body FROM outbox WHERE to_addr = ?", ("fan@example.com",))[0]
        link = re.search(r"/alerts\.php\?confirm=([0-9a-f]+)", body).group(1)
        # Opening the link only shows a button, so mail scanners cannot confirm it.
        status, _, page = self.request("GET", f"/alerts.php?confirm={link}")
        self.assertEqual(status, 200)
        self.assertEqual(self.db("SELECT status FROM subscribers"), [("pending",)])
        token = re.search(r'name="token" value="([0-9a-f]{64})"', page).group(1)
        status, headers, _ = self.request("POST", "/alerts.php", {"action": "confirm", "link": link, "token": token})
        self.assertEqual(headers["Location"].split("notice=")[1], "confirmed")
        self.assertEqual(self.db("SELECT status FROM subscribers"), [("active",)])

    def test_rejects_missing_consent_bad_tokens_and_bots(self):
        self.assertEqual(self.signup({"email": "fan@example.com"}), "invalid")
        cookie, _ = self.page()
        self.assertEqual(self.signup({"email": "fan@example.com", "consent": "yes"}, (cookie, "0" * 64)), "expired")
        self.assertEqual(self.signup({"email": "bot@example.com", "consent": "yes", "website": "x"}), "check")
        self.assertEqual(self.db("SELECT COUNT(*) FROM subscribers"), [(0,)])

    def test_admin_sign_in_page_rejects_unknown_accounts(self):
        status, headers, body = self.request("GET", "/admin.php")
        self.assertEqual(status, 200)
        self.assertIn('autocomplete="current-password"', body)
        form = re.search(r"__Host-admin-form=([0-9a-f]{64})", headers["Set-Cookie"]).group(1)
        token = re.search(r'name="token" value="([0-9a-f]{64})"', body).group(1)
        status, headers, body = self.request(
            "POST", "/admin.php", {"action": "signin", "token": token, "email": "nobody@example.com", "password": "x" * 16},
            headers_cookie=f"__Host-admin-form={form}")
        self.assertEqual(status, 200)
        self.assertIn("did not match", body)
        self.assertNotIn("__Host-admin=", headers.get("Set-Cookie", ""))


def load_tests(loader, tests, pattern):
    # Run only the tests defined here, not the ones inherited from test_site.Site.
    return unittest.TestSuite(Alerts(n) for n in loader.getTestCaseNames(Alerts) if n in Alerts.__dict__)


if __name__ == "__main__":
    unittest.main()
