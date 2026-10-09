#!/bin/bash
# Requires a logged-in macOS GUI session. No microphone, event tap or API calls.
set -euo pipefail
cd "$(dirname "$0")"
if [ "$#" -gt 1 ]; then
  echo "Usage: $0 [path-to-OverlayWindow.swift]" >&2
  exit 2
fi
source_path="${1:-Sources/Whisperer/UI/OverlayWindow.swift}"
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/whisperer-overlay-test.XXXXXX")"
trap 'rm -rf "$probe_dir"' EXIT

# Only move the real NSPanel offscreen. Keep production presentation logic intact.
if [ "$(grep -Fc 'panel = NSPanel(' "$source_path")" -ne 1 ]; then
  echo 'Expected one NSPanel constructor; update the harness for the new layout.' >&2
  exit 2
fi
sed 's/panel = NSPanel(/panel = ProbePanel(/' "$source_path" > "$probe_dir/OverlayWindow.swift"
xcrun swiftc -swift-version 5 -warnings-as-errors \
  -module-cache-path "$probe_dir/module-cache" \
  -o "$probe_dir/overlay-test" \
  Tests/OverlayRegression/main.swift "$probe_dir/OverlayWindow.swift"
"$probe_dir/overlay-test"
