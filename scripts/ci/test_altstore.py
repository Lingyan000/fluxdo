"""AltStore 重跑要保留历史版本，且不得把旧版本推到首位。"""

import subprocess
import unittest
from unittest.mock import patch

from altstore import load_source, update_source


class AltStoreTest(unittest.TestCase):
    def test_retry_preserves_history_and_sorts_numerically(self):
        source = {"apps": [{"versions": [{"version": "1.2.10", "size": 12}]}]}
        update_source(source, "v1.2.9", 8, "旧说明")
        update_source(source, "v1.2.9", 9, "更新\n\n" + "长" * 1500)
        latest, current = source["apps"][0]["versions"]
        self.assertEqual(latest, {"version": "1.2.10", "size": 12})
        self.assertEqual(current["size"], 9)
        self.assertEqual(current["localizedDescription"], "更新")
        self.assertIn("/v1.2.9/fluxdo-unsigned.ipa", current["downloadURL"])

    def test_network_failure_never_resets_history(self):
        with patch("altstore.subprocess.check_output", side_effect=subprocess.CalledProcessError(1, "git")):
            with self.assertRaises(subprocess.CalledProcessError):
                load_source()

    def test_prerelease_or_empty_ipa_is_rejected(self):
        for tag, size in [("v1.0.0-rc.1", 10), ("v1.0.0", 0)]:
            with self.assertRaises(ValueError):
                update_source({}, tag, size, "")
