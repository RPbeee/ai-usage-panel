#!/usr/bin/env python3
"""Unit tests for collector/ai_usage.py — run: python3 tests/test_parsers.py"""
import json
import os
import sys
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
COLLECTOR_DIR = os.path.join(HERE, "..", "collector")
sys.path.insert(0, os.path.abspath(COLLECTOR_DIR))

import ai_usage  # noqa: E402


def load(name):
    with open(os.path.join(HERE, "fixtures", name), encoding="utf-8") as f:
        return json.load(f)


def by_kind(wins):
    out = {}
    for w in wins:
        out.setdefault(w["kind"], []).append(w)
    return out


class ClaudeTests(unittest.TestCase):
    def test_flat_payload(self):
        wins = ai_usage.parse_claude_usage_payload(load("claude_flat.json"))
        kinds = by_kind(wins)
        self.assertEqual(kinds["5h"][0]["remaining_pct"], 63.0)
        weekly_all = [w for w in kinds["weekly"] if not w.get("extra_label")]
        self.assertEqual(weekly_all[0]["remaining_pct"], 74.0)
        sonnet = [w for w in kinds["weekly"] if w.get("extra_label") == "Sonnetのみ"]
        self.assertEqual(sonnet[0]["remaining_pct"], 59.0)

    def test_limits_payload(self):
        wins = ai_usage.parse_claude_usage_payload(load("claude_limits.json"))
        kinds = by_kind(wins)
        self.assertEqual(kinds["5h"][0]["remaining_pct"], 86.0)
        weekly_all = [w for w in kinds["weekly"] if not w.get("extra_label")]
        self.assertEqual(weekly_all[0]["remaining_pct"], 71.0)
        scoped = [w for w in kinds["weekly"] if w.get("extra_label") == "Sonnetのみ"]
        self.assertEqual(scoped[0]["remaining_pct"], 61.0)

    def test_cli_text(self):
        text = (
            "You are currently using your subscription to power your Claude Code usage\n"
            "Current session: 14% used · resets Nov 23 at 6:20pm (Asia/Tokyo)\n"
            "Current week (all models): 29% used · resets Nov 27 at 12:00am (Asia/Tokyo)\n"
            "Current week (Sonnet): 39% used · resets Nov 27 at 12:00am (Asia/Tokyo)\n"
        )
        wins = ai_usage.parse_claude_cli_text(text)
        kinds = by_kind(wins)
        self.assertEqual(kinds["5h"][0]["remaining_pct"], 86.0)
        self.assertEqual(kinds["weekly"][0]["remaining_pct"], 71.0)
        self.assertEqual(len(kinds["weekly"]), 1)  # Sonnet-only line not misread


class CodexTests(unittest.TestCase):
    def test_wham_payload(self):
        future = int(time.time()) + 3600
        data = {"rate_limit": {
            "primary_window": {"used_percent": 22, "limit_window_seconds": 18000,
                               "reset_at": future},
            "secondary_window": {"used_percent": 6, "limit_window_seconds": 604800,
                                 "reset_at": future + 86400},
        }}
        wins = ai_usage.parse_codex_wham_payload(data)
        kinds = by_kind(wins)
        self.assertEqual(kinds["5h"][0]["remaining_pct"], 78.0)
        self.assertEqual(kinds["weekly"][0]["remaining_pct"], 94.0)

    def test_reset_credits(self):
        data = {"rate_limit_reset_credits": {
            "available_count": 2,
            "applicable_available_count": 1,
        }}
        rc = ai_usage.parse_codex_reset_credits(data)
        self.assertEqual(rc, {"available": 2, "applicable": 1, "stale": False})
        self.assertEqual(ai_usage.reset_credits_text(rc), "残りリセット回数: 2回（今使えるのは1回）")

    def test_reset_credits_camel_case_and_zero(self):
        data = {"rateLimitResetCredits": {"availableCount": 0, "applicableAvailableCount": 0}}
        rc = ai_usage.parse_codex_reset_credits(data)
        self.assertEqual(rc, {"available": 0, "applicable": 0, "stale": False})
        self.assertEqual(ai_usage.reset_credits_text(rc), "残りリセット回数: 0回")

    def test_session_log_rate_limits(self):
        future = int(time.time()) + 3600
        rl = {
            "primary": {"used_percent": 22.0, "window_minutes": 300,
                        "resets_at": future},
            "secondary": {"used_percent": 6.0, "window_minutes": 10080,
                          "resets_at": future + 86400},
        }
        wins = ai_usage.parse_codex_rate_limits(rl)
        kinds = by_kind(wins)
        self.assertEqual(kinds["5h"][0]["remaining_pct"], 78.0)
        self.assertEqual(kinds["weekly"][0]["remaining_pct"], 94.0)

    def test_expired_window_counts_as_reset(self):
        past = int(time.time()) - 3600
        rl = {"primary": {"used_percent": 90.0, "window_minutes": 300,
                          "resets_at": past}}
        wins = ai_usage.parse_codex_rate_limits(rl)
        self.assertEqual(wins[0]["remaining_pct"], 100.0)


class AgyTests(unittest.TestCase):
    def test_usage_payload(self):
        wins, extras = ai_usage.parse_agy_usage_payload(load("agy_usage.json"))
        self.assertEqual([w["kind"] for w in wins], ["5h", "weekly"])
        kinds = by_kind(wins)
        self.assertAlmostEqual(kinds["weekly"][0]["remaining_pct"], 87.9, places=1)
        self.assertEqual(kinds["5h"][0]["remaining_pct"], 100.0)
        self.assertEqual(len(extras), 1)
        self.assertEqual(extras[0]["label"], "Claude and GPT models")
        self.assertEqual([w["kind"] for w in extras[0]["windows"]], ["5h", "weekly"])
        ek = by_kind(extras[0]["windows"])
        self.assertAlmostEqual(ek["weekly"][0]["remaining_pct"], 70.8, places=1)
        self.assertEqual(ek["5h"][0]["remaining_pct"], 95.0)

    def test_failure_status_rejected(self):
        with self.assertRaises(RuntimeError):
            ai_usage.parse_agy_usage_payload({"status": "FAILED", "command": {"name": "usage"}})

    def test_disabled_bucket_skipped(self):
        payload = {
            "status": "SUCCESS",
            "command": {
                "name": "usage",
                "data": {
                    "groups": [
                        {
                            "name": "Claude and GPT models",
                            "buckets": [
                                {"id": "3p-weekly", "window": "weekly", "remaining_fraction": 0},
                                {"id": "3p-5h", "window": "5h", "disabled": True, "remaining_fraction": 1},
                            ],
                        }
                    ]
                },
            },
        }
        wins, extras = ai_usage.parse_agy_usage_payload(payload)
        self.assertEqual(wins, [])
        self.assertEqual(len(extras), 1)
        self.assertEqual(len(extras[0]["windows"]), 1)
        self.assertEqual(extras[0]["windows"][0]["kind"], "weekly")
        self.assertEqual(extras[0]["windows"][0]["remaining_pct"], 0.0)


class MacOSAndMiscTests(unittest.TestCase):
    def test_extract_json_with_noise(self):
        obj = ai_usage.extract_json_object('noise {"a": {"b": 1}} tail')
        self.assertEqual(obj, {"a": {"b": 1}})

    def test_bar(self):
        self.assertEqual(ai_usage.bar(50, 10), "█████░░░░░")
        self.assertEqual(ai_usage.bar(0, 4), "░░░░")
        self.assertEqual(ai_usage.bar(130, 4), "████")

    def test_parse_keychain_json_plain(self):
        raw = '{"claudeAiOauth": {"accessToken": "tok_123"}}'
        obj = ai_usage.parse_keychain_json(raw)
        self.assertEqual(obj["claudeAiOauth"]["accessToken"], "tok_123")

    def test_parse_keychain_json_hex(self):
        payload = '{"claudeAiOauth": {"accessToken": "tok_hex_456"}}\n'
        hex_raw = payload.encode("utf-8").hex()
        obj = ai_usage.parse_keychain_json(hex_raw)
        self.assertEqual(obj["claudeAiOauth"]["accessToken"], "tok_hex_456")

    def test_parse_iso_fractional_variants(self):
        for s in (
            "2026-12-07T18:10:00Z",
            "2026-12-07T18:10:00.2Z",
            "2026-12-07T18:10:00.287926+00:00",
            "2026-12-07T18:10:00.123456789Z",
        ):
            dt = ai_usage.parse_iso(s)
            self.assertIsNotNone(dt, f"failed to parse {s}")
            self.assertEqual(dt.year, 2026)


if __name__ == "__main__":
    unittest.main(verbosity=2)
