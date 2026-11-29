#!/usr/bin/env bash
# Prints an xcodebuild -destination for the newest available iPhone simulator.
set -euo pipefail
id=$(xcrun simctl list devices available -j | python3 -c '
import json, re, sys
data = json.load(sys.stdin)["devices"]
def version(runtime):
    m = re.search(r"\.iOS-(\d+)-(\d+)", runtime)
    return (int(m.group(1)), int(m.group(2))) if m else (0, 0)
runtimes = sorted((r for r in data if ".iOS-" in r), key=version)
for runtime in reversed(runtimes):
    for d in data[runtime]:
        if d["name"].startswith("iPhone"):
            print(d["udid"]); sys.exit(0)
sys.exit("No available iPhone simulator found")
')
echo "id=${id}"
