"""Stream Xcode output and annotate the first named XCTest failure in GitHub Actions."""
from datetime import datetime, timezone
import re
import sys


# Use only XCTest's selector in the annotation. Assertion messages can contain field values.
_CASE = rb"-\[(\w+)\.(\w+) (\w+)\]"
ASSERTION = re.compile(rb"^.+:\d+(?::\d+)?: error: " + _CASE + rb" : ")
TIMEOUT = re.compile(rb"^Test Case '" + _CASE + rb"' exceeded execution time allowance of ")
FAILED = re.compile(rb"^Test Case '" + _CASE + rb"' failed \(")


def stream(source, destination):
    annotated = False
    for line in source:
        destination.write(line)
        if not annotated:
            match = ASSERTION.match(line) or TIMEOUT.match(line) or FAILED.match(line)
            if match:
                selector = b"/".join(match.groups())
                stamp = datetime.now(timezone.utc).strftime("%H:%M:%S UTC").encode()
                destination.write(b"::error title=First XCTest failure::" + selector + b" at " + stamp +
                                  b". The suite is continuing to collect results.\n")
                annotated = True
        destination.flush()


if __name__ == "__main__":
    stream(sys.stdin.buffer, sys.stdout.buffer)
