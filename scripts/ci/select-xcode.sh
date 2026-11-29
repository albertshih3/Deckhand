#!/usr/bin/env bash
# Selects the newest Xcode installed on the CI runner and prints its version.
set -euo pipefail
latest=$(ls -d /Applications/Xcode_*.app 2>/dev/null | sort -V | tail -1 || true)
if [[ -z "${latest}" ]]; then
  latest=/Applications/Xcode.app
fi
echo "Selecting ${latest}"
sudo xcode-select -s "${latest}/Contents/Developer"
xcodebuild -version
