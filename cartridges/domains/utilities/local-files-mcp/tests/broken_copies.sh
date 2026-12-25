#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Copyright (c) 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
#
# Do the escape tests notice when a safeguard is missing? Each line below breaks
# one safeguard in a throwaway copy and runs the tests there. They must fail, and
# in the test named. The copy in this repository is never changed.
#   ZIG=/path/to/zig JOBS=3 tests/broken_copies.sh      ONLY="4 11" runs just those
set -euo pipefail
ffi=$(cd "$(dirname "$0")/../ffi" && pwd)
export ZIG=${ZIG:-zig} ffi
work=$(mktemp -d)
export work
trap 'rm -rf "$work"' EXIT

# file | sed expression | words from the test that must fail
cat >"$work/list" <<'LIST'
beneath.zig|s/\.resolve = .*/.resolve = RESOLVE_BENEATH | RESOLVE_NO_XDEV,/|no way out by a link
beneath.zig|s/\.resolve = .*/.resolve = 0,/|no way out by a link
beneath.zig|s/return check(rc);$/if (check(rc)) |fd| { close(fd); } else |x| return x; return check(linux.openat(root, path, @bitCast(@as(u32, @truncate(how.flags))), 0));/|a file swapped for a link
local_files_ffi.zig|s/^    if (builtin\.is_test) if (worst_moment)/    const early = if (rel.len > 0) beneath.statEntry(root, rel) else null;\n&/;s/= beneath\.stat(fd) orelse {/= early orelse beneath.stat(fd) orelse {/|a swap at the worst moment
policy.zig|s/^pub fn relativeOk(path: \[\]const u8) bool {/&\n    if (path.len < MAX_PATH) return true;/|no way out by dot-dot
policy.zig|s/^pub fn isProtected(name: \[\]const u8) bool {/&\n    if (name.len > 0) return false;/|secret files are not read
policy.zig|s/glob(p, name) or glob(p, bare)/std.mem.eql(u8, p, name) or bare.len == 0/|secret files are not read
policy.zig|s/if (!unprotected) return .protected;//;s/    if (!inside)/    _ = unprotected;\n&/|every row agrees
local_files_ffi.zig|s/ or st\.nlink == 1)/ or st.nlink > 0)/|a second name for a secret
local_files_ffi.zig|s/beneath\.kind(st) == want and//|pipes and folders are not files
beneath.zig|s/\.NONBLOCK = true/.NONBLOCK = false/|nothing hangs
local_files_ffi.zig|s/|real| policy.tooWide(real, homePath(&home_buf))/|real| real.len == 0 and homePath(\&home_buf) == null/|a named folder that is itself a link
local_files_ffi.zig|s/policy.decide(all.len > 0,/policy.decide(true,/|off until a folder is named
policy.zig|s/or f.path\[0\] != '\/') return error.BadSetting/or f.path[0] != '\/') continue/;s/orelse return error.BadSetting/orelse continue/|off again if the setting is wrong
local_files_ffi.zig|s/^            if (policy.isProtected(e.name)) {/            if (false) {/|secret files are not read
local_files_ffi.zig|s/^        if (policy.isProtected(e.name)) {/        if (false) {/|secret files are not read
local_files_ffi.zig|s/^const MAX_BODY = .*/const MAX_BODY = 1 << 30;/|answers fit the host
local_files_ffi.zig|s/return std.unicode.utf8ValidateSlice(name);/return name.len > 0;/|odd file names
local_files_ffi.zig|s/^fn wholeCharacters(s: \[\]const u8) \[\]const u8 {/&\n    if (s.len > 0) return s;/|read in pieces that join up
local_files_ffi.zig|s/upto - (s\.query\.len - 1)/upto/|wherever the buffer happens to end
local_files_ffi.zig|s/beneath\.now() > s\.deadline/s.deadline == 1/|runs out of time
LIST
# These two need the mounts that integration_test.sh makes: root, ntfs-3g and boj-invoke.
if [ -n "${BOJ_INVOKE_CLI:-}" ] && [ "$(id -u)" = 0 ]; then cat >>"$work/list" <<'LIST'
beneath.zig|s/ | RESOLVE_NO_XDEV,/,/|FAIL another file system mounted inside
local_files_ffi.zig|s/if (spelling == \.from_caller) {/if (spelling == .from_caller and rel.len == 1) {/|FAIL short name of a secret
LIST
else echo "NOT RUN: two broken copies that need root and BOJ_INVOKE_CLI"; fi

try() { # number line
    IFS='|' read -r file rest <<<"$2"
    local want=${rest##*|} change=${rest%|*} d=$work/$1
    mkdir "$d"
    cp "$ffi"/*.zig "$ffi/decision_table.txt" "$d"
    sed -i "$change" "$d/$file"
    if cmp -s "$ffi/$file" "$d/$file"; then echo "NOT CHANGED  $1 $file: $change"; return 1; fi
    if [[ $want == FAIL* ]]; then
        (cd "$d" && "$ZIG" build -Doptimize=Debug) >"$d/log" 2>&1 || { echo "NOT COMPILED $1 $file: $change"; return 1; }
        if LOCAL_FILES_SO=$d/zig-out/lib/liblocal_files_mcp.so "$ffi/../tests/integration_test.sh" >"$d/log" 2>&1 || ! grep -qF -- "$want" "$d/log"; then
            echo "NOT NOTICED  $1 $file: $change"; tail -n 3 "$d/log"; return 1
        fi
        echo "noticed      $1 $file: $want"; return 0
    fi
    if (cd "$d" && timeout 300 "$ZIG" build test -Doptimize=Debug --summary all) >"$d/log" 2>&1; then
        echo "NOT NOTICED  $1 $file: $change"; return 1
    fi
    # A copy that does not compile proves nothing.
    if ! grep -q 'compile test.* success' "$d/log"; then echo "NOT COMPILED $1 $file: $change"; grep -m3 'error:' "$d/log"; return 1; fi
    local failed
    failed=$(grep -E "^error: '" "$d/log" || true)
    if [[ $failed != *"$want"* ]]; then
        echo "WRONG TEST   $1 $file: wanted '$want', got:"; echo "$failed"; return 1
    fi
    echo "noticed      $1 $file: $want"
    rm -rf "$d"
}
export -f try

# The control: the same tests pass on a copy that is not broken.
mkdir "$work/0" && cp "$ffi"/*.zig "$ffi/decision_table.txt" "$work/0"
(cd "$work/0" && "$ZIG" build test -Doptimize=Debug) || { echo "the tests fail before anything is broken"; exit 1; }

n=$(wc -l <"$work/list")
i=0
while IFS= read -r line; do
    i=$((i + 1))
    [[ -z "${ONLY:-}" || " $ONLY " == *" $i "* ]] || continue
    printf '%s\0%s\0' "$i" "$line"
done <"$work/list" | xargs -0 -n 2 -P "${JOBS:-3}" bash -c 'try "$1" "$2"' _ || { echo "some broken copies were not caught"; exit 1; }
echo "${ONLY:+numbers $ONLY of }$n broken copies: every one that was run was noticed"
