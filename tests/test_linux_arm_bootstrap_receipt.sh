#!/usr/bin/env bash
# The Linux ARM bootstrap failure receipt
# (.github/scripts/linux-arm-bootstrap-resource-receipt.sh) collects every item
# it can and names every item it could not.
#
# The collector runs three times, each with GITHUB_WORKSPACE set to a scratch
# Git checkout:
#   (a) without .reprobuild-src;
#   (b) with a .reprobuild-src Git checkout that lacks scripts/build_apps.sh
#       and holds a build log and one of the two binaries;
#   (c) with a .reprobuild-src Git checkout that has no commit, so its head
#       cannot be read.
# Asserted each time: every cgroup counter, cpu.stat among them, is copied when
# this observer's cgroup v2 directory has it readable and is otherwise listed in
# unobserved.txt, never both; every absent source, log or binary item is listed
# in unobserved.txt; nothing absent or unreadable stops the collection; and
# collector-status.txt lists each item that failed and ends with a
# collection_exit equal to the collector's exit status, 0 unless an item failed.
#
#   bash tests/test_linux_arm_bootstrap_receipt.sh
set -euo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
COLLECTOR="$REPO/.github/scripts/linux-arm-bootstrap-resource-receipt.sh"
SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT
FAILURES=()
fail() { FAILURES+=("$*"); }
fatal() { echo "FAIL: $*" >&2; exit 1; }
# A Git hook exports GIT_DIR, which `git -C` does not override.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
[ "$(uname -s)" = Linux ] || fatal "the receipt reads Linux /proc and cgroup v2 files"

COUNTERS=(memory.events memory.events.local memory.max memory.high memory.current memory.peak pids.max pids.current cpu.stat cpu.max)
SOURCE_ITEMS=(bootstrap_source bootstrap-source-status.txt bootstrap-input-sha256.txt:scripts/build_apps.sh bootstrap-input-sha256.txt:Justfile)
LOG_ITEM=available-bootstrap-build-log-sha256.txt:test-logs/build.log
BINARY_ITEMS=(available-bootstrap-binaries-sha256.txt:build/bin/repro available-bootstrap-binaries-sha256.txt:build/bin/reprobuild-nix-daemon)
RECEIPT_FILES=" scope.txt identity.txt collector-status.txt unobserved.txt bootstrap-source-status.txt bootstrap-input-sha256.txt available-bootstrap-build-log-sha256.txt current-process-cgroup.txt current-process-limits.txt observed-cgroup-path.txt available-bootstrap-binaries-sha256.txt ${COUNTERS[*]} "

# This observer's cgroup v2 directory, empty without a cgroup v2 entry. The
# collector runs as a child of this shell, so in the same cgroup.
member="$(sed -n 's/^0:://p' /proc/self/cgroup)"
group="${member:+/sys/fs/cgroup$member}"

git_init() { git -c init.defaultBranch=main init -q "$1"; }
git_commit() { git -C "$1" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q --allow-empty -m "$2"; }

# collect CASE: run the collector for the scratch checkout $SCRATCH/CASE.
# Sets `status` to its exit status and `receipt` to its receipt directory.
collect() {
  status=0
  GITHUB_WORKSPACE="$SCRATCH/$1" bash "$COLLECTOR" > "$SCRATCH/$1.log" 2>&1 || status=$?
  receipt="$SCRATCH/$1/.repro-bootstrap-resource"
  [ -d "$receipt" ] || fatal "($1) the collector exited $status without a receipt directory: $(cat "$SCRATCH/$1.log")"
}

# marked ITEM: unobserved.txt lists ITEM with a reason.
marked() {
  [ -f "$receipt/unobserved.txt" ] && awk -v item="$1" '
    substr($0, 1, length(item) + 1) == item "=" && length($0) > length(item) + 1 { found = 1 }
    END { exit !found }' "$receipt/unobserved.txt"
}

# check_common CASE: what every receipt must hold.
check_common() {
  local case="$1" counter file
  [ -f "$receipt/scope.txt" ] || fail "($case) no scope.txt"
  grep -qx "tested_checkout=$(git -C "$SCRATCH/$case" rev-parse HEAD)" "$receipt/identity.txt" \
    || fail "($case) identity.txt does not name the tested checkout"
  for file in current-process-cgroup.txt current-process-limits.txt; do
    [ -s "$receipt/$file" ] || fail "($case) $file was not collected"
  done
  if [ -n "$group" ]; then
    [ "$(cat "$receipt/observed-cgroup-path.txt" 2> /dev/null)" = "$group" ] \
      || fail "($case) observed-cgroup-path.txt does not name $group"
  else
    marked observed-cgroup-path.txt || fail "($case) no cgroup v2 entry, but observed-cgroup-path.txt is not marked unobserved"
  fi
  for counter in "${COUNTERS[@]}"; do
    if [ -n "$group" ] && [ -r "$group/$counter" ]; then
      [ -s "$receipt/$counter" ] || fail "($case) $counter is readable at $group but was not collected"
      ! marked "$counter" || fail "($case) $counter was collected and is also marked unobserved"
    else
      marked "$counter" || fail "($case) $counter is neither collected nor marked unobserved"
      [ ! -e "$receipt/$counter" ] || fail "($case) $counter is marked unobserved but the receipt has it"
    fi
  done
  [ "$(tail -n 1 "$receipt/collector-status.txt" 2> /dev/null)" = "collection_exit=$status" ] \
    || fail "($case) collector-status.txt does not end with collection_exit=$status"
  if [ -f "$receipt/unobserved.txt" ]; then
    ! grep -vq '^[^=]\{1,\}=.' "$receipt/unobserved.txt" || fail "($case) unobserved.txt has a line that is not <item>=<reason>"
    [ -z "$(cut -d= -f1 "$receipt/unobserved.txt" | sort | uniq -d)" ] || fail "($case) unobserved.txt lists an item twice"
  else
    fail "($case) no unobserved.txt"
  fi
  for file in "$receipt"/*; do
    case "$RECEIPT_FILES" in
      *" ${file##*/} "*) ;;
      *) fail "($case) the receipt holds an unexpected entry ${file##*/}" ;;
    esac
  done
}

# (a) No bootstrap source checkout at all.
git_init "$SCRATCH/a"
git_commit "$SCRATCH/a" init
collect a
[ "$status" = 0 ] || fail "(a) the collector exited $status: $(tail -n 5 "$SCRATCH/a.log")"
check_common a
for item in "${SOURCE_ITEMS[@]}" "$LOG_ITEM" "${BINARY_ITEMS[@]}"; do
  marked "$item" || fail "(a) $item is absent but not marked unobserved"
done
! grep -q '^bootstrap_source=' "$receipt/identity.txt" || fail "(a) identity.txt names a bootstrap source that does not exist"

# (b) A source checkout without scripts/build_apps.sh, with a build log and
# only the repro binary.
git_init "$SCRATCH/b"
git_commit "$SCRATCH/b" init
src="$SCRATCH/b/.reprobuild-src"
git_init "$src"
printf 'build:\n    true\n' > "$src/Justfile"
git -C "$src" add Justfile
git_commit "$src" source
mkdir -p "$src/test-logs" "$src/build/bin"
printf 'compile log\n' > "$src/test-logs/build.log"
printf 'repro binary\n' > "$src/build/bin/repro"
collect b
[ "$status" = 0 ] || fail "(b) the collector exited $status: $(tail -n 5 "$SCRATCH/b.log")"
check_common b
grep -qx "bootstrap_source=$(git -C "$src" rev-parse HEAD)" "$receipt/identity.txt" \
  || fail "(b) identity.txt does not name the bootstrap source head"
if [ ! -f "$receipt/bootstrap-source-status.txt" ] \
  || [ "$(cat "$receipt/bootstrap-source-status.txt")" != "$(git -C "$src" status --porcelain)" ]; then
  fail "(b) bootstrap-source-status.txt is not the source's status"
fi
[ "$(cat "$receipt/bootstrap-input-sha256.txt" 2> /dev/null)" = "$(sha256sum "$src/Justfile")" ] \
  || fail "(b) bootstrap-input-sha256.txt does not hold exactly the Justfile hash"
marked bootstrap-input-sha256.txt:scripts/build_apps.sh || fail "(b) the absent scripts/build_apps.sh is not marked unobserved"
[ "$(cat "$receipt/available-bootstrap-build-log-sha256.txt" 2> /dev/null)" = "$(sha256sum "$src/test-logs/build.log")" ] \
  || fail "(b) the build log hash was not collected"
[ "$(cat "$receipt/available-bootstrap-binaries-sha256.txt" 2> /dev/null)" = "$(sha256sum "$src/build/bin/repro")" ] \
  || fail "(b) available-bootstrap-binaries-sha256.txt does not hold exactly the repro hash"
marked available-bootstrap-binaries-sha256.txt:build/bin/reprobuild-nix-daemon \
  || fail "(b) the absent reprobuild-nix-daemon is not marked unobserved"
for item in bootstrap_source bootstrap-source-status.txt bootstrap-input-sha256.txt:Justfile "$LOG_ITEM" available-bootstrap-binaries-sha256.txt:build/bin/repro; do
  ! marked "$item" || fail "(b) $item was collected but is marked unobserved"
done
! grep -q '^failed=' "$receipt/collector-status.txt" 2> /dev/null || fail "(b) absent evidence was recorded as a failed item"

# (c) A source checkout with no commit: reading its head fails, and the
# collection goes on.
git_init "$SCRATCH/c"
git_commit "$SCRATCH/c" init
git_init "$SCRATCH/c/.reprobuild-src"
collect c
[ "$status" != 0 ] || fail "(c) the source head could not be read, yet the collector exited 0"
check_common c
grep -qx 'failed=bootstrap_source exit=[1-9][0-9]*' "$receipt/collector-status.txt" 2> /dev/null \
  || fail "(c) collector-status.txt does not record the failed bootstrap_source"
marked bootstrap_source || fail "(c) the unread bootstrap_source is not marked unobserved"
! grep -q '^bootstrap_source=' "$receipt/identity.txt" || fail "(c) identity.txt names a source head that could not be read"
for item in bootstrap-input-sha256.txt:scripts/build_apps.sh bootstrap-input-sha256.txt:Justfile "$LOG_ITEM" "${BINARY_ITEMS[@]}"; do
  marked "$item" || fail "(c) $item is absent but not marked unobserved"
done

if [ "${#FAILURES[@]}" -ne 0 ]; then
  printf 'FAIL: %s\n' "${FAILURES[@]}" >&2
  exit 1
fi
echo "PASS: the bootstrap receipt collects every available item, cpu.stat included, and marks every missing one unobserved"
