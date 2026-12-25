#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Copyright (c) 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
#
# Drives the built library through boj-invoke, the program the host uses, and
# checks what the Zig tests cannot: mounts, short names, and system calls.
#   BOJ_INVOKE_CLI  path of boj-invoke (required)
#   IDRIS2          path of idris2 0.8.0 (its check is skipped, and said so, if missing)
# The mount checks need root, and strace is used if it is there.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
cli=${BOJ_INVOKE_CLI:?set BOJ_INVOKE_CLI to the boj-invoke binary}
so=${LOCAL_FILES_SO:-$here/ffi/zig-out/lib/liblocal_files_mcp.so} # broken_copies.sh sets its own
test -f "$so" || { echo "build it first: cd ffi && zig build" >&2; exit 1; }
work=$(mktemp -d)
cleanup() { umount "$work/in/mnt" "$work/ntfs" 2>/dev/null || true; rm -rf --one-file-system "$work"; }
trap cleanup EXIT
mkdir -p "$work/in/mnt" "$work/out" "$work/ntfs"
echo 'inside' >"$work/in/a.txt"; echo KEEPOUT >"$work/in/.env"; echo KEEPOUT >"$work/out/secret.txt"
unset LOCAL_FILES_ROOTS
count=0 skipped=()
expect() { # name wanted roots tool args
    local got
    got=$(env ${3:+LOCAL_FILES_ROOTS="$3"} "$cli" "$so" invoke "$4" "$5" 2>&1 || true)
    case $got in
        *KEEPOUT*) echo "FAIL $1: a secret came out: $got" >&2; exit 1 ;;
        *"$2"*) count=$((count + 1)) ;;
        *) echo "FAIL $1: wanted $2, got $got" >&2; exit 1 ;;
    esac
}
in="work=$work/in"

expect 'off by default' '"error":"off"' '' read_file '{"folder":"work","path":"a.txt"}'
expect 'reads what is allowed' '"text":"inside\n"' "$in" read_file '{"folder":"work","path":"a.txt"}'
expect 'dot-dot' '"error":"outside"' "$in" read_file '{"folder":"work","path":"../out/secret.txt"}'
expect 'secret file' '"error":"protected"' "$in" read_file '{"folder":"work","path":".env"}'
expect 'a whole home' '"error":"folder_too_wide"' "home=$HOME" list_folder '{"folder":"home"}'
expect 'the tools it does not have' '"error":"invoke-failed","rc":-1' "$in" write_file '{"folder":"work","path":"a.txt"}'

# The manifest and the library offer the same tools.
while read -r t; do
    expect "manifest tool $t is known" '"ok":' "$in" "$t" '{"folder":"work"}'
done < <(grep -oE '^      "name": "[a-z_]+"' "$here/cartridge.json" | cut -d'"' -f4)

if mount --bind "$work/out" "$work/in/mnt" 2>/dev/null; then
    expect 'another file system mounted inside' '"error":"outside"' "$in" read_file '{"folder":"work","path":"mnt/secret.txt"}'
    expect 'nor by a search' '"results":[]' "$in" search_text '{"folder":"work","query":"KEEP"}'
    umount "$work/in/mnt"
else skipped+=('mounts (needs root)'); fi

# On a Windows drive a file also answers to a short name that no listing shows.
if command -v mkntfs ntfs-3g setfattr >/dev/null && truncate -s 8M "$work/disk" && mkntfs -F -Q "$work/disk" >/dev/null 2>&1 && ntfs-3g "$work/disk" "$work/ntfs" 2>/dev/null; then
    mkdir "$work/ntfs/in"; echo KEEPOUT >"$work/ntfs/in/credentials.json"; echo inside >"$work/ntfs/in/Long name.txt"
    setfattr -h -n system.ntfs_dos_name -v 'CREDEN~1.JSO' "$work/ntfs/in/credentials.json"
    grep -q KEEPOUT "$work/ntfs/in/CREDEN~1.JSO" || { echo "FAIL: the short name does not work here, so the check proves nothing" >&2; exit 1; }
    expect 'short name of a secret' '"error":"not_found"' "ntfs=$work/ntfs/in" read_file '{"folder":"ntfs","path":"CREDEN~1.JSO"}'
    expect 'the listed name' '"text":"inside\n"' "ntfs=$work/ntfs/in" read_file '{"folder":"ntfs","path":"Long name.txt"}'
    umount "$work/ntfs"
else skipped+=('short names on NTFS (needs root, ntfs-3g and setfattr)'); fi

if command -v strace >/dev/null; then
    for call in 'read_file {"folder":"work","path":"a.txt"}' 'list_folder {"folder":"work"}' 'search_text {"folder":"work","query":"inside"}'; do
        env LOCAL_FILES_ROOTS="$in" strace -f -o "$work/calls" "$cli" "$so" invoke "${call%% *}" "${call#* }" >/dev/null
        # After the library is loaded: nothing written, run, sent or removed.
        if grep -E '(socket|connect|sendto|unlink|rename|mkdir|link|chmod|chown|truncate|fork|execve)(at|at2|v)?\(|O_(WRONLY|RDWR|CREAT|TRUNC)' "$work/calls" | grep -v 'readlink' | tail -n +2 | grep .; then
            echo "FAIL: ${call%% *} did more than read" >&2; exit 1
        fi
        count=$((count + 1))
    done
else skipped+=('system calls (needs strace)'); fi

if [ -n "${IDRIS2:-}" ]; then
    cp -r "$here/abi" "$work/abi"
    (cd "$work/abi" && "$IDRIS2" --exec main Table.idr) | diff - "$here/ffi/decision_table.txt"
    count=$((count + 1))
else skipped+=('the table from the proof (needs IDRIS2)'); fi

echo "$count checks passed"
for s in ${skipped[@]+"${skipped[@]}"}; do echo "NOT RUN: $s"; done
