#!/usr/bin/env python3
"""Unit tests for LRCLIB lyrics parsing, matching, and caching in spotify_ctl.py."""

import importlib.util
import os
import sys
import tempfile
import unittest
from unittest import mock

PLUGIN_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SPEC = importlib.util.spec_from_file_location("spotify_ctl", os.path.join(PLUGIN_DIR, "spotify_ctl.py"))
spotify_ctl = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(spotify_ctl)


class LyricsTests(unittest.TestCase):
    def test_parse_lrc_multi_tags_and_sorting(self):
        raw = "\n".join([
            "[ar:Some Artist]",
            "[ti:Some Track]",
            "[00:12.50][01:02.00] Chorus line",
            "[00:05.25] First line\twith\x00ctrl",
            "[00:08.00]   ",
            "[00:05.25] First line with ctrl",
        ])
        parsed = spotify_ctl.parse_lrc(raw)
        self.assertEqual(len(parsed), 3)
        self.assertEqual(parsed[0], {"t": 5.25, "text": "First line with ctrl"})
        self.assertEqual(parsed[1], {"t": 12.5, "text": "Chorus line"})
        self.assertEqual(parsed[2], {"t": 62.0, "text": "Chorus line"})

    def test_pick_best_lrclib_match_prefers_synced_and_close_duration(self):
        candidates = [
            {"trackName": "Song", "artistName": "Artist", "duration": 200, "plainLyrics": "plain only"},
            {"trackName": "Song (Live)", "artistName": "Artist", "duration": 260, "syncedLyrics": "[00:01.00] wrong"},
            {"trackName": "Song", "artistName": "Artist", "duration": 201, "syncedLyrics": "[00:01.00] right"},
        ]
        picked = spotify_ctl.pick_best_lrclib_match(candidates, "Song", "Artist", 200)
        self.assertIsNotNone(picked)
        self.assertEqual(picked["syncedLyrics"], "[00:01.00] right")

    def test_cmd_lyrics_caches_synced_and_falls_back_to_search(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            with mock.patch.dict(os.environ, {"XDG_CACHE_HOME": tmpdir}):
                def fake_get(endpoint, query):
                    if endpoint == "/api/get":
                        return (404, None)
                    return (
                        200,
                        [
                            {
                                "trackName": "Rather Be",
                                "artistName": "Clean Bandit",
                                "duration": 228,
                                "syncedLyrics": "[00:01.00] Oh\n[00:10.50] If you gave me a chance",
                            }
                        ],
                    )

                with mock.patch.object(spotify_ctl, "lrclib_get_json", side_effect=fake_get) as mget:
                    first = spotify_ctl.cmd_lyrics(
                        '{"title":"Rather Be (feat. Jess Glynne)","artist":"Clean Bandit, Jess Glynne","duration":228}'
                    )
                    self.assertTrue(first["ok"])
                    self.assertEqual(first["status"], "synced")
                    self.assertEqual(first["source"], "lrclib")
                    self.assertEqual(len(first["lines"]), 2)
                    self.assertGreaterEqual(mget.call_count, 2)

                    mget.reset_mock()
                    second = spotify_ctl.cmd_lyrics(
                        '{"title":"Rather Be (feat. Jess Glynne)","artist":"Clean Bandit, Jess Glynne","duration":228}'
                    )
                    self.assertTrue(second["ok"])
                    self.assertEqual(second["status"], "synced")
                    self.assertEqual(second["source"], "cache")
                    self.assertEqual(mget.call_count, 0)

    def test_cmd_lyrics_network_error_not_cached(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            with mock.patch.dict(os.environ, {"XDG_CACHE_HOME": tmpdir}):
                with mock.patch.object(spotify_ctl, "lrclib_get_json", return_value=(0, None)):
                    res = spotify_ctl.cmd_lyrics('{"title":"No Net","artist":"Artist","duration":180}')
                    self.assertFalse(res["ok"])
                    self.assertEqual(res["status"], "error")
                    cache_dir = spotify_ctl.lyrics_cache_dir()
                    self.assertFalse(os.path.exists(cache_dir) and os.listdir(cache_dir))


if __name__ == "__main__":
    unittest.main()
