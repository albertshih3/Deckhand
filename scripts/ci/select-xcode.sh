#!/usr/bin/env bash
# Selects the newest Xcode installed on the CI runner.
# Writes available=true|false to $GITHUB_OUTPUT depending on whether it meets
# REQUIRED_XCODE_MAJOR (the project format and SDKs need Xcode 27+).
set -euo pipefail
REQUIRED_XCODE_MAJOR=${REQUIRED_XCODE_MAJOR:-27}

latest=$(ls -d /Applications/Xcode_*.app 2>/dev/null | sort -V | tail -1 || true)
[[ -n "${latest}" ]] || latest=/Applications/Xcode.app
echo "Selecting ${latest}"
sudo xcode-select -s "${latest}/Contents/Developer"
xcodebuild -version

major=$(xcodebuild -version | awk '/^Xcode/ {split($2, v, "."); print v[1]}')
if (( major >= REQUIRED_XCODE_MAJOR )); then
  echo "available=true" >> "${GITHUB_OUTPUT:-/dev/null}"
else
  echo "::warning title=Xcode ${REQUIRED_XCODE_MAJOR} unavailable::Runner has Xcode ${major}; skipping this Xcode build/test. It will run automatically once the hosted runner ships Xcode ${REQUIRED_XCODE_MAJOR}."
  echo "available=false" >> "${GITHUB_OUTPUT:-/dev/null}"
fi
