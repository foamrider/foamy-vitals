#!/bin/bash
# Read one byte past the budget to detect a cut mount name. Only complete
# rows reach the QML collector, including the header used by its parser.
export LC_ALL=C
# Supervise df directly. If the shell collecting the pipeline disappears,
# TERM starts timeout's same one-second grace period for its df child.
setpriv --pdeathsig TERM timeout --kill-after=1s 3s df -P -k -l -T 2>/dev/null | head -c 65537 | awk '
  { bytes += length($0) + 1 }
  bytes > 65536 { exit 3 }
  NR > 1 && $1 !~ /^\/dev\// { next }
  ++rows > 65 { exit 3 }
  { print }
'
status=("${PIPESTATUS[@]}")
# Keep a capped prefix distinct from a mount that df could not read.
if ((status[2] == 3)); then
  exit 3
fi
if ((status[1] != 0 || status[2] != 0 || status[0] > 1)); then
  exit 2
fi
exit "${status[0]}"
