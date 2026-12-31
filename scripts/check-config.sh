#!/usr/bin/env bash
# =============================================================================
# check-config.sh — Verify that every fragment line took effect in a .config
#
# olddefconfig silently drops or overrides requested symbols whose dependencies
# are unmet, that were renamed or removed, or that another symbol selects.
# Those features would be missing from the built kernel, so fail instead.
#
# Usage:  check-config.sh <fragment> <resolved .config>
# Exit:   0 = all lines took effect, 1 = mismatches (listed), 2 = usage error
# =============================================================================
set -euo pipefail

usage() {
    echo "Usage: $0 <fragment> <resolved .config> (both must be readable)" >&2
    exit 2
}

[[ $# -eq 2 ]] || usage
for f in "$@"; do
    [[ -f "$f" && -r "$f" ]] || usage
done
fragment="$1"
config="$2"

awk '
    # First file: resolved .config. Unset symbols are absent or "is not set".
    NR == FNR {
        if (/^CONFIG_[A-Za-z0-9_]+=/) {
            eq = index($0, "=")
            have[substr($0, 1, eq - 1)] = substr($0, eq + 1)
        }
        next
    }
    # Second file: the fragment, in either "CONFIG_X=v" or "# CONFIG_X is not set" form.
    /^# CONFIG_[A-Za-z0-9_]+ is not set/ { check($2, "n"); next }
    /^CONFIG_[A-Za-z0-9_]+=/ {
        eq = index($0, "=")
        want = substr($0, eq + 1)
        if (want ~ /^"/) {
            match(want, /^"([^"\\]|\\.)*"/)
            want = substr(want, 1, RLENGTH)
        } else {
            sub(/[ \t\r]*(#.*)?$/, "", want)
        }
        check(substr($0, 1, eq - 1), want)
    }
    function check(sym, want,    got) {
        if (sym in wanted) {
            printf "  %s:%d: %s already set on line %d\n", FILENAME, FNR, sym, line[sym]
            bad++
        } else {
            order[++total] = sym
        }
        line[sym] = FNR
        wanted[sym] = want
    }
    END {
        for (i = 1; i <= total; i++) {
            sym = order[i]
            got = (sym in have) ? have[sym] : "n"
            if (got != wanted[sym]) {
                printf "  %s:%d: %s=%s requested, got %s\n", FILENAME, line[sym], sym, wanted[sym], got
                bad++
            }
        }
        if (!total) { print "[config-check] FAILED: no CONFIG_ lines in fragment"; exit 1 }
        if (bad) {
            printf "[config-check] FAILED: %d problem(s) in %d requested options.\n", bad, total
            print "Check the symbol in the kernel Kconfig: unmet dependency, renamed/removed, or selected elsewhere."
            exit 1
        }
        printf "[config-check] OK: all %d requested options took effect.\n", total
    }
' "$config" "$fragment"
