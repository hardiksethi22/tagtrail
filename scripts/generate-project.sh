#!/bin/bash
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
MIN_XCODEGEN="2.46.0"
XCODEGEN="${XCODEGEN:-$(command -v xcodegen || true)}"
[[ -n "$XCODEGEN" || ! -x /opt/homebrew/bin/xcodegen ]] || XCODEGEN=/opt/homebrew/bin/xcodegen

if [[ -z "$XCODEGEN" ]]; then
    echo "error: XcodeGen >= $MIN_XCODEGEN is required; install it and rerun make project." >&2
    exit 1
fi

version="$("$XCODEGEN" --version | sed -E 's/^Version: //')"
if [[ "$(printf '%s\n%s\n' "$MIN_XCODEGEN" "$version" | sort -V | head -1)" != "$MIN_XCODEGEN" ]]; then
    echo "error: expected XcodeGen >= $MIN_XCODEGEN, found $version ($XCODEGEN)." >&2
    exit 1
fi

cd "$ROOT"
"$XCODEGEN" generate --spec project.yml --project "$ROOT"
