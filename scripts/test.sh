#!/usr/bin/env bash
# Tests of all packages, or of one: scripts/test.sh [AudioCore|Library|DesignSystem|Transcription] [arguments of swift test]
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)/ios/Packages
packages=(DesignSystem Library Transcription AudioCore)
if [[ $# -gt 0 && -d $root/$1 ]]; then
  packages=("$1")
  shift
fi
for package in "${packages[@]}"; do
  echo "== $package"
  if [[ $package == AudioCore && $# -eq 0 ]]; then
    # These listen to real players by the clock on the wall. Hundreds of tests beside them make them late, so each suite has a pass of its own.
    timed=(AVPlayerEngineTests SoundTapTests LiftTests)
    swift test --package-path "$root/$package" --skip "$(IFS='|'; echo "${timed[*]}")"
    for suite in "${timed[@]}"; do swift test --package-path "$root/$package" --skip-build --filter "$suite"; done
    continue
  fi
  swift test --package-path "$root/$package" "$@"
done
