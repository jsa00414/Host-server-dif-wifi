#!/usr/bin/env python3
"""Rack display Authenticator-code sign-in."""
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

    def call(self, action, device="kiosk", **extra):
        return server.rack_pin_request({"action": action, "device": device, **extra})

    def test_unpaired_device_rejected(self) -> None:
        with self.assertRaises(PermissionError):
            self.call("status", device="other")
        with self.assertRaises(PermissionError):
            self.call("status", device="")

    def test_login_with_authenticator_code(self) -> None:
        self.assertTrue(self.call("status")[0]["ok"])
        self.assertEqual(self.call("login", code="111111")[1], "session")

    def test_unknown_action_rejected(self) -> None:
        with self.assertRaises(ValueError):
            self.call("set", code="111111")

    def test_rejects_non_six_digit(self) -> None:
        with self.assertRaises(ValueError):
            self.call("login", code="12345")

    def test_lockout_after_wrong_codes(self) -> None:
        for _ in range(server.RACK_PIN_MAX_FAILS):
            with self.assertRaises(ValueError):
                self.call("login", code="000000")
        with self.assertRaisesRegex(ValueError, "Too many wrong codes"):
            self.call("login", code="111111")

    def test_handoff_is_single_use_and_bound_to_rack_site(self) -> None:
        with mock.patch.object(server, "session_valid", side_effect=lambda s: s == "sess"):
            with self.assertRaises(PermissionError):
                server.rack_handoff_create("other", "sess")
            with self.assertRaises(PermissionError):
                server.rack_handoff_create("kiosk", "nope")
            code = server.rack_handoff_create("kiosk", "sess")
            self.assertEqual(server.rack_handoff_redeem(code, server.RACK_SITE_ORIGIN), "sess")
            with self.assertRaises(PermissionError):
                server.rack_handoff_redeem(code, server.RACK_SITE_ORIGIN)
            code = server.rack_handoff_create("kiosk", "sess")
            with self.assertRaises(PermissionError):
                server.rack_handoff_redeem(code, "https://example.com")

    def test_plex_token_only_for_paired_device(self) -> None:
        done = mock.Mock(returncode=0, stdout="abcdefghij0123456789\n")
        with mock.patch.object(server, "proxmox_ssh", return_value=done) as ssh:
            with self.assertRaises(PermissionError):
                server.rack_plex_token("other")
            ssh.assert_not_called()
            self.assertEqual(server.rack_plex_token("kiosk"), "abcdefghij0123456789")
            done.stdout = "\n"
            with self.assertRaises(RuntimeError):
                server.rack_plex_token("kiosk")


if __name__ == "__main__":
    unittest.main()
