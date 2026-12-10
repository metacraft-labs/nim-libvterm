#!/usr/bin/env bash
# Failure-only observation; counters alone do not attribute an earlier kill.
#
# Every item is collected on its own, so a missing or unreadable one never stops
# the rest. Each item that is not in the receipt is listed in unobserved.txt as
# `<item>=<reason>`; an absent file never reads as one nobody looked for. An
# item whose collection fails is also listed in collector-status.txt as
# `failed=<item> exit=<status>`, and the collector then exits 1.
# tests/test_linux_arm_bootstrap_receipt.sh
set -euo pipefail
source_root="$GITHUB_WORKSPACE/.reprobuild-src"
receipt_root="$GITHUB_WORKSPACE/.repro-bootstrap-resource"
test ! -e "$receipt_root"
mkdir "$receipt_root"
printf '%s\n' 'Historical compile exit comes from retained setup log; this later process is not that compiler.' > "$receipt_root/scope.txt"
trap 'printf "collection_exit=%s\n" "$?" >> "$receipt_root/collector-status.txt"' EXIT
: > "$receipt_root/unobserved.txt"
failed=0

# unobserved ITEM REASON
unobserved() {
  printf '%s=%s\n' "$1" "$2" >> "$receipt_root/unobserved.txt"
}

# failed_item ITEM STATUS REASON
failed_item() {
  printf 'failed=%s exit=%s\n' "$1" "$2" >> "$receipt_root/collector-status.txt"
  unobserved "$1" "$3"
  failed=1
}

# identity KEY COMMAND...: COMMAND's output is KEY in identity.txt.
identity() {
  local key="$1" value status=0
  shift
  value="$("$@")" || status=$?
  if test "$status" = 0; then
    printf '%s=%s\n' "$key" "$value" >> "$receipt_root/identity.txt"
  else
    failed_item "$key" "$status" "$* exited $status"
  fi
}

# capture FILE COMMAND...: COMMAND's output is the receipt file FILE.
capture() {
  local file="$1" status=0
  shift
  "$@" > "$receipt_root/$file" || status=$?
  if test "$status" != 0; then
    rm -f "$receipt_root/$file"
    failed_item "$file" "$status" "$* exited $status"
  fi
}

# hash_into FILE PATH: append the SHA-256 of PATH in the bootstrap source to the
# receipt file FILE. The item is FILE:PATH.
hash_into() {
  local item="$1:$2" status=0
  if test ! -f "$source_root/$2"; then
    unobserved "$item" "no regular file at $source_root/$2"
    return 0
  fi
  sha256sum "$source_root/$2" >> "$receipt_root/$1" || status=$?
  if test "$status" != 0; then
    failed_item "$item" "$status" "sha256sum $source_root/$2 exited $status"
  fi
}

# A cgroup path is followed only when it is absolute and has no . or .. segment.
followable() {
  case "$1" in /*) ;; *) return 1 ;; esac
  case "/$1/" in */../* | */./*) return 1 ;; esac
}

printf 'current_utc=%s\n' "$(date -u +%FT%TZ)" > "$receipt_root/identity.txt"
identity tested_checkout git -C "$GITHUB_WORKSPACE" rev-parse HEAD
if test -d "$source_root/.git"; then
  identity bootstrap_source git -C "$source_root" rev-parse HEAD
  capture bootstrap-source-status.txt git -C "$source_root" status --porcelain
  for relative in scripts/build_apps.sh Justfile; do
    hash_into bootstrap-input-sha256.txt "$relative"
  done
else
  for item in bootstrap_source bootstrap-source-status.txt bootstrap-input-sha256.txt:scripts/build_apps.sh bootstrap-input-sha256.txt:Justfile; do
    unobserved "$item" "no Git checkout at $source_root"
  done
fi
hash_into available-bootstrap-build-log-sha256.txt test-logs/build.log
capture current-process-cgroup.txt cat /proc/self/cgroup
capture current-process-limits.txt cat /proc/self/limits

# The counters come from the cgroup v2 directory of the membership just recorded.
group=''
refused=''
reason='no cgroup v2 entry in /proc/self/cgroup'
if test -f "$receipt_root/current-process-cgroup.txt"; then
  while IFS=: read -r hierarchy controllers member; do
    if test "$hierarchy" = 0 && test -z "$controllers"; then
      if followable "$member"; then group="/sys/fs/cgroup$member"; else refused="$member"; fi
    fi
  done < "$receipt_root/current-process-cgroup.txt"
else
  reason='the cgroup membership is unobserved'
fi
if test -n "$refused"; then
  group=''
  reason="refused cgroup v2 path $refused"
  failed_item observed-cgroup-path.txt 1 "$reason"
elif test -n "$group"; then
  printf '%s\n' "$group" > "$receipt_root/observed-cgroup-path.txt"
else
  unobserved observed-cgroup-path.txt "$reason"
fi
for counter in memory.events memory.events.local memory.max memory.high memory.current memory.peak pids.max pids.current cpu.stat cpu.max; do
  if test -z "$group"; then
    unobserved "$counter" "$reason"
  elif test -r "${group%/}/$counter"; then
    capture "$counter" cat "${group%/}/$counter"
  else
    unobserved "$counter" "not readable at ${group%/}/$counter"
  fi
done

for binary in repro reprobuild-nix-daemon; do
  hash_into available-bootstrap-binaries-sha256.txt "build/bin/$binary"
done
exit "$failed"
