from io import BytesIO
import unittest
from annotate_xctest_failure import stream


class XCTestAnnotationTests(unittest.TestCase):
    def test_one_immediate_annotation_without_echoing_assertion_values(self):
        events = [
            b"Test Case '-[AppTests.Shop testSave]' started.\n",
            b"/some/file.swift:27: error: -[AppTests.Shop testSave] : saw private-note\n",
            b"Test Case '-[AppTests.Shop testSave]' failed (1.2 seconds).\n",
            b"remaining output\xff\n",
        ]
        out = BytesIO()

        def source():
            for event in events[:2]:
                yield event
            self.assertIn(b"::error title=First XCTest failure::AppTests/Shop/testSave", out.getvalue())
            yield from events[2:]

        stream(source(), out)
        annotations = [line for line in out.getvalue().splitlines(keepends=True) if line.startswith(b"::error")]
        self.assertEqual(len(annotations), 1)
        self.assertNotIn(b"private-note", annotations[0])
        self.assertEqual(out.getvalue().replace(annotations[0], b""), b"".join(events))

    def test_timeout_and_final_failure_identify_a_case_but_idle_and_success_do_not(self):
        for event in (b"Test Case '-[AppTests.Shop testSave]' exceeded execution time allowance of 12 minutes.\n",
                      b"Test Case '-[AppTests.Shop testSave]' failed (8 seconds).\n"):
            out = BytesIO()
            stream([event], out)
            self.assertIn(b"::error title=First XCTest failure::AppTests/Shop/testSave", out.getvalue())
        lines = [b"App animations complete notification not received\n",
                 b"Test Case '-[AppTests.Shop testSave]' passed (3.1 seconds).\n"]
        out = BytesIO()
        stream(lines, out)
        self.assertEqual(out.getvalue(), b"".join(lines))
