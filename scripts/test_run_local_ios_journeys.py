import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import run_local_ios_journeys as runner


class LocalJourneyTests(unittest.TestCase):
    def test_overlapping_journeys_run_once_and_require_exact_result_validation(self):
        first = "RoomInTheCartUITests/ExampleTests/testAdd"
        second = "RoomInTheCartTests/ExampleTests/testPersist"
        with TemporaryDirectory() as folder:
            root = Path(folder)
            (root / "scripts").mkdir()
            (root / "scripts/ios_shopper_regressions.json").write_text(json.dumps({
                "01 · Add groceries": [first], "Return to the list": [first, second]
            }))
            args = ["runner", "--device", "12345678-1234-1234-1234-123456789abc",
                    "--journey", "01", "--journey", "Return to the list", second]
            with patch.object(runner, "ROOT", root), patch("sys.argv", args), \
                    patch.object(runner.subprocess, "run") as native:
                # A green Xcode exit still fails verification if a selector never ran.
                native.side_effect = [runner.subprocess.CompletedProcess([], code) for code in [0, 0, 0, 1]]
                self.assertEqual(runner.main(), 1)
            calls = [call.args[0] for call in native.call_args_list]
            self.assertIn("platform=iOS Simulator,id=12345678-1234-1234-1234-123456789ABC", calls[0])
            hosted = (Path(__file__).parent / "run_ios_test_shard.sh").read_text()
            for flag in ("-test-timeouts-enabled", "-default-test-execution-time-allowance",
                         "-maximum-test-execution-time-allowance"):
                self.assertIn(f"{flag} {calls[0][calls[0].index(flag) + 1]}", hosted)
            self.assertEqual([s for s in calls[0] if s.startswith("-only-testing:")],
                             ["-only-testing:" + second, "-only-testing:" + first])
            self.assertIn("scripts/check_ios_test_results.py", calls[-1])
            self.assertEqual(calls[-1][calls[-1].index("--expected-count") + 1], "2")
            selection = calls[-1][calls[-1].index("--selectors") + 1]
            self.assertEqual(selection.read_text().splitlines(), [second, first])
