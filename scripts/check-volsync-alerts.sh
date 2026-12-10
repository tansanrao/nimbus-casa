#!/usr/bin/env bash
set -euo pipefail

root=$(git rev-parse --show-toplevel)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
yq '.spec' "$root/kubernetes/apps/volsync-system/volsync/app/prometheusrule.yaml" > "$tmp/volsync-rules.yaml"
cp "$root/scripts/tests/volsync-alerts.yaml" "$tmp/tests.yaml"
"${PROMTOOL:-promtool}" check rules "$tmp/volsync-rules.yaml"
"${PROMTOOL:-promtool}" test rules "$tmp/tests.yaml"
