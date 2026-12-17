#!/bin/bash
# Quits any running OmniPresence instance, found by bundle id (no Apple Events, so no Automation prompt).
set -uo pipefail
BUNDLE_ID="${1:-com.omnipresence.mac}"

pids() { lsappinfo list 2>/dev/null | awk -v id="\"$BUNDLE_ID\"" '
  /bundleID=/ { found = (index($0, "bundleID=" id) > 0) }
  found && /pid = / { for (i = 1; i <= NF; i++) if ($i == "pid") { print $(i + 2); found = 0 } }'; }

running="$(pids)"
[ -z "$running" ] && exit 0
echo "==> Quitting running $BUNDLE_ID (pid $running)"
kill $running 2>/dev/null
for _ in $(seq 1 50); do
  [ -z "$(pids)" ] && exit 0
  sleep 0.1
done
kill -9 $(pids) 2>/dev/null || true
