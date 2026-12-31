#!/usr/bin/env bash
# =============================================================================
# make-monolithic.sh — Derive the monolithic kernel's fragment from the modular one
#
#   CONFIG_X=m          becomes CONFIG_X=y
#   CONFIG_MODULES=y    becomes CONFIG_MODULES=n
#   CONFIG_MODULE_*     is blanked: these options do not exist without modules
#
# Lines are never added or removed, so line numbers reported by check-config.sh
# also apply to the original file.
#
# Usage:  make-monolithic.sh <fragment> <output file>
# =============================================================================
set -euo pipefail

if [[ $# -ne 2 || ! -r "$1" || "$1" -ef "$2" ]]; then
    echo "Usage: $0 <fragment> <output file> (must be different files)" >&2
    exit 2
fi

sed -E \
    -e 's/^(CONFIG_[A-Za-z0-9_]+)=m([[:space:]#]|$)/\1=y\2/' \
    -e 's/^CONFIG_MODULES=y/CONFIG_MODULES=n/' \
    -e 's/^(# )?CONFIG_MODULE_[A-Za-z0-9_]+(=| is not set).*//' \
    "$1" > "$2"
