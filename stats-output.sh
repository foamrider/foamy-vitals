#!/bin/bash
# The caller's timeout covers the producer and both readers. Never publish a
# valid JSON prefix as a complete sample if either stream exceeds its limit.
set -o pipefail
# Run each pipeline's final function in its existing shell on this polling path.
shopt -s lastpipe

sample() {
  local LC_ALL=C
  head -c 1048576 || return 1
  if IFS= read -r -n 1 -d '' _; then
    return 1
  fi
}

diagnostics() {
  local LC_ALL=C message
  # EOF within 4 KiB is complete text. An extra byte or embedded NUL is invalid.
  if IFS= read -r -n 4097 -d '' message; then
    return 1
  fi
  printf '%s' "$message" >&2
}

# Descriptor 3 carries the original stdout while the inner pipe caps stderr.
{ "$@" 2>&1 >&3 | diagnostics; } 3>&1 | sample
