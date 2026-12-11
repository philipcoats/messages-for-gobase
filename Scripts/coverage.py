#!/usr/bin/env python3
"""Code coverage from a test run, for a local test run.
    python3 Scripts/coverage.py <result.xcresult> [--markdown]
Prints the share of the app's own lines the tests ran (test files left out), then each app file."""
import json, subprocess, sys

result, markdown = sys.argv[1], "--markdown" in sys.argv
report = json.loads(subprocess.run(["xcrun", "xccov", "view", "--report", "--json", result],
                                   capture_output=True, text=True, check=True).stdout)
files = [f for target in report["targets"] for f in target["files"] if "Tests/" not in f["path"]]
covered = sum(f["coveredLines"] for f in files)
total = sum(f["executableLines"] for f in files)
share = f"{100 * covered / total:.1f}% ({covered}/{total} lines)" if total else "no app code ran"
if markdown:
    print(f"### Code coverage\n\nApp code: **{share}**\n\n| File | Coverage |\n|---|---|")
    for f in sorted(files, key=lambda f: f["name"]):
        print(f"| {f['name']} | {100 * f['lineCoverage']:.1f}% |")
else:
    print(share)
