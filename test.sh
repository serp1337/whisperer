#!/bin/bash
# Command Line Tools ships Swift Testing outside the default framework search path.
# Its Foundation testing overlay has no Swift module; these tests do not use it.
set -euo pipefail
cd "$(dirname "$0")"

DEVELOPER_FRAMEWORKS="$(xcode-select -p)/Library/Developer/Frameworks"
swift test --disable-xctest \
  -Xswiftc -Xfrontend -Xswiftc -disable-cross-import-overlays \
  -Xswiftc -F -Xswiftc "${DEVELOPER_FRAMEWORKS}" \
  -Xlinker -rpath -Xlinker "${DEVELOPER_FRAMEWORKS}" \
  "$@"
