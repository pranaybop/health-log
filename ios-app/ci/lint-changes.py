"""Check added lines in handwritten Swift files against the PR's base commit."""
import json
import os
from pathlib import Path
import re
import subprocess
import sys


def git(*args):
    return subprocess.check_output(["git", *args])


def main(base):
    paths = git("diff", "--name-only", "-z", "--diff-filter=ACMR", base, "--",
                ":(glob)ios-app/**/*.swift", ":(exclude,glob)**/WhoopRS/**").split(b"\0")
    files = [os.fsdecode(path) for path in paths if path]
    if not files:
        print("No changed handwritten Swift files.")
        return 0

    changes = {}
    for path in files:
        patch = git("diff", "--no-color", "--unified=0", "--no-ext-diff", base, "--", path)
        ranges = re.findall(rb"^@@ -[0-9,]+ \+(\d+)(?:,(\d+))? @@", patch, re.MULTILINE)
        changes[Path(path).resolve()] = [range(int(start), int(start) + int(count or 1))
                                         for start, count in ranges]

    report = subprocess.check_output([
        "swiftlint", "lint", "--quiet", "--lenient", "--no-cache", "--reporter", "json",
        "--only-rule", "force_unwrapping", "--only-rule", "force_cast", "--only-rule", "force_try",
        *files,
    ])
    failed = False
    for issue in json.loads(report):
        path = Path(issue["file"]).resolve()
        line = issue["line"]
        if any(line in span for span in changes[path]):
            print(f'{path.relative_to(Path.cwd())}:{line}: {issue["rule_id"]}: {issue["reason"]}')
            failed = True
    print(f"Checked new lines in {len(files)} handwritten Swift file(s).")
    return int(failed)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
