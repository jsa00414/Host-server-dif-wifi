"""SMS hookup must not duplicate a leftover Caddy site definition."""

from __future__ import annotations

import unittest

import server


SAMPLE = """mail.example.com {
	respond ok
}

# BEGIN PORT-FORWARD-HOOKUPS
# managed by ServerManager — do not edit by hand
portal.vpstruelord.com {
	respond portal
}
# END PORT-FORWARD-HOOKUPS

sms.vpstruelord.com {
	reverse_proxy 172.18.0.1:5002
}
"""


class SmsHookupCaddyTests(unittest.TestCase):
    def test_ensure_sms_hookup_marks_managed(self) -> None:
        rules = server.ensure_sms_hookup([])
        sms = [r for r in rules if r["domain"] == "sms.vpstruelord.com"]
        self.assertEqual(len(sms), 1)
        self.assertFalse(sms[0]["external"])
        self.assertEqual(sms[0]["target_port"], 5002)

    def test_serialize_emits_single_sms_site(self) -> None:
        rules = server.ensure_managed_hookups(
            [
                {
                    "enabled": True,
                    "domain": "sms.vpstruelord.com",
                    "target_host": "172.18.0.1",
                    "target_port": 5002,
                    "name": "sms-gateway-console",
                    "external": False,
                    "vpn_only": False,
                }
            ]
        )
        block = server.serialize_hookups_caddy(rules)
        self.assertEqual(block.count("sms.vpstruelord.com {"), 1)
        self.assertIn("frame-ancestors 'none'", block)

    def test_strip_leftover_sms_site_outside_hookups(self) -> None:
        rules = server.ensure_sms_hookup([])
        block = server.serialize_hookups_caddy(rules)
        updated = server.upsert_caddy_hookups_block(SAMPLE, block)
        updated = server.strip_caddy_sites_outside_hookups(
            updated, {"sms.vpstruelord.com", "portal.vpstruelord.com"}
        )
        self.assertEqual(updated.count("sms.vpstruelord.com {"), 1)
        self.assertIn("mail.example.com {", updated)
        self.assertNotIn("reverse_proxy 172.18.0.1:5002\n}", updated.split("# END PORT-FORWARD-HOOKUPS", 1)[-1])

    def test_caddy_cli_summary_keeps_ambiguous_error(self) -> None:
        raw = (
            '{"level":"warn","msg":"Unnecessary header_up X-Forwarded-Proto: the reverse proxy\'s default behavior is to pass headers to the upstream"}\n'
            "Error: adapting config using caddyfile: ambiguous site definition: sms.vpstruelord.com\n"
        )
        summary = server._caddy_cli_summary(raw)
        self.assertIn("ambiguous site definition: sms.vpstruelord.com", summary)
        self.assertNotIn("Unnecessary header_up", summary)


if __name__ == "__main__":
    unittest.main()
