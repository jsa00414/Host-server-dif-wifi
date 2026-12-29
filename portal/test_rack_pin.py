#!/usr/bin/env python3
"""Rack display 6-digit code sign-in."""
from __future__ import annotations

import hashlib
import json
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import server


class TestRackPin(unittest.TestCase):
    def setUp(self) -> None:
        self._tmpdir = tempfile.TemporaryDirectory()
        path = Path(self._tmpdir.name) / "rack-pin.json"
        path.write_text(json.dumps({"device_hash": hashlib.sha256(b"kiosk").hexdigest()}))
        for patch in (
            mock.patch.object(server, "RACK_PIN_PATH", path),
            mock.patch.object(server, "portal_lockdown_assert"),
            mock.patch.object(server, "_rack_pin_session", return_value="session"),
            mock.patch.object(server, "_verify_any_enroll_totp",
                              side_effect=lambda code, purpose: code == "111111"),
        ):
            patch.start()
            self.addCleanup(patch.stop)
        self.addCleanup(self._tmpdir.cleanup)
        server._rack_pin_setup.clear()

    def call(self, action, device="kiosk", **extra):
        return server.rack_pin_request({"action": action, "device": device, **extra})

    def configure(self, code="246810"):
        body, _ = self.call("authorize", code="111111")
        return self.call("set", code=code, setup_token=body["setup_token"])

    def test_unpaired_device_rejected(self) -> None:
        with self.assertRaises(PermissionError):
            self.call("status", device="other")
        with self.assertRaises(PermissionError):
            self.call("status", device="")

    def test_setup_then_login(self) -> None:
        self.assertFalse(self.call("status")[0]["configured"])
        self.assertEqual(self.configure()[1], "session")
        self.assertTrue(self.call("status")[0]["configured"])
        self.assertEqual(self.call("login", code="246810")[1], "session")
        self.assertNotIn("246810", server.RACK_PIN_PATH.read_text())

    def test_set_requires_setup_token(self) -> None:
        with self.assertRaises(ValueError):
            self.call("set", code="246810", setup_token="nope")

    def test_rejects_non_six_digit(self) -> None:
        with self.assertRaises(ValueError):
            self.call("login", code="12345")

    def test_lockout_after_wrong_codes(self) -> None:
        self.configure()
        for _ in range(server.RACK_PIN_MAX_FAILS):
            with self.assertRaises(ValueError):
                self.call("login", code="000000")
        with self.assertRaisesRegex(ValueError, "Too many wrong codes"):
            self.call("login", code="246810")


if __name__ == "__main__":
    unittest.main()
