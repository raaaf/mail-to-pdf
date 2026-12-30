#!/usr/bin/env bash
# Local verification: the design-kit guard on the app sources, then a build. Tests are not run here.
# Usage: scripts/verify-local.sh   (any directory)
set -euo pipefail

root_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root_dir"

# SHA-256 of scripts/guard.sh in design-kit at tag 0.30.0. Update together with the kit version in project.yml.
expected_guard_sha="b77c6410792683a41092ffb04def20b18db4e10581b7b8951386c7936aedcab2"
actual_guard_sha="$(shasum -a 256 scripts/guard.sh | cut -d' ' -f1)"
if [ "$actual_guard_sha" != "$expected_guard_sha" ]; then
  echo "verify-local: scripts/guard.sh differs from design-kit 0.30.0 (copy it from the kit and update expected_guard_sha)" >&2
  exit 1
fi

bash scripts/guard.sh App scripts/guard-allowlist.txt

xcodegen generate
xcodebuild -project MailToPDF.xcodeproj -scheme MailToPDF build -destination 'platform=macOS' -quiet
echo "verify-local: ok"
