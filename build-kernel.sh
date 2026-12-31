#!/usr/bin/env bash
# =============================================================================
# build-kernel.sh — Build a rolling-stable Linux kernel as an Ubuntu-ready .deb
#
# Usage:
#   ./build-kernel.sh [OPTIONS]
#
# Options:
#   --branch <stable|longterm|mainline>   Kernel branch to track  (default: stable)
#   --version <X.Y.Z>                     Pin to a specific version (overrides --branch)
#   --modular                             Build drivers as modules (default)
#   --monolithic                          Build everything into the kernel, no modules
#   --localversion <SUFFIX>               LOCALVERSION suffix (default: -kernel.org,
#                                         or -kernel.org-monolithic with --monolithic)
#   --jobs <N>                            Parallel make jobs (default: nproc)
#   --install-deps                        Install build dependencies via apt (requires root; exits after install)
#   --clean                               Clean build dir before building
#   --dry-run                             Resolve version and exit
#   --help                                Show this message
#
# Outputs:
#   out/modular/linux-image-<version><localver>_<version>-1_amd64.deb (also linux-headers)
#   out/monolithic/linux-image-... with --monolithic
#
# Prerequisites:
#   make, gcc, flex, bison, libssl-dev, libelf-dev, bc, dpkg-dev,
#   debhelper, fakeroot, ccache, rsync, gpg, libdw-dev, curl, jq, xz-utils,
#   dwarves (pahole, for CONFIG_DEBUG_INFO_BTF)
#
# =============================================================================
set -euo pipefail

# ---- Defaults ----
BRANCH="stable"
VERSION=""
LOCALVER=""
MODULAR=1
JOBS=""
CLEAN_BUILD=0
DRY_RUN=0
INSTALL_DEPS=0

# ---- Directories (relative to script location) ----
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC_DIR="${SCRIPT_DIR}/src"
CACHE_DIR="${SCRIPT_DIR}/cache"
OUT_DIR="${SCRIPT_DIR}/out"
KEYS_DIR="${SCRIPT_DIR}/keys"
CONFIG_DIR="${SCRIPT_DIR}/config"

# ---- Helpers ----
usage() {
    cat <<'EOF'
build-kernel.sh — Build a rolling-stable Linux kernel as an Ubuntu-ready .deb

Usage:
  ./build-kernel.sh [OPTIONS]

Options:
  --branch <stable|longterm|mainline>   Kernel branch to track  (default: stable)
  --version <X.Y.Z>                     Pin to a specific version (overrides --branch)
  --modular                             Build drivers as modules (default)
  --monolithic                          Build everything into the kernel, no modules
  --localversion <SUFFIX>               LOCALVERSION suffix (default: -kernel.org,
                                        or -kernel.org-monolithic with --monolithic)
  --jobs <N>                            Parallel make jobs (default: nproc)
  --install-deps                        Install build dependencies via apt (requires root; exits after install)
  --clean                               Clean build dir before building
  --dry-run                             Resolve version and exit
  --help                                Show this message
EOF
    exit 0
}

log()  { echo "[build] $*"; }
die()  { echo "[error] $*" >&2; exit 1; }

# ---- Argument parsing ----
while [[ $# -gt 0 ]]; do
    case "$1" in
        --branch)         BRANCH="$2";      shift 2 ;;
        --version)        VERSION="$2";     shift 2 ;;
        --modular)        MODULAR=1;        shift     ;;
        --monolithic)     MODULAR=0;        shift     ;;
        --localversion)   LOCALVER="$2";    shift 2 ;;
        --jobs)           JOBS="$2";        shift 2 ;;
        --install-deps)   INSTALL_DEPS=1;   shift     ;;
        --clean)          CLEAN_BUILD=1;    shift     ;;
        --dry-run)        DRY_RUN=1;        shift     ;;
        --help|-h)        usage ;;
        *)                die "Unknown option: $1 (try --help)" ;;
    esac
done

# Kernel variant: separate build/output locations
# so both variants can be built from one source tree and installed side by side.
FRAGMENT="${CONFIG_DIR}/kernel.fragment"
if [[ $MODULAR -eq 1 ]]; then
    BUILD_DIR="..build-modular"
    VARIANT="modular"
    LOCALVER="${LOCALVER:--kernel.org}"
else
    BUILD_DIR="..build"
    VARIANT="monolithic"
    LOCALVER="${LOCALVER:--kernel.org-monolithic}"
fi
OUT_DIR="${OUT_DIR}/${VARIANT}"

# Resolve jobs
if [[ -z "$JOBS" ]]; then
    JOBS="$(nproc 2>/dev/null || echo 4)"
fi

# ---- Install build dependencies (one-time) ----
if [[ $INSTALL_DEPS -eq 1 ]]; then
    log "Installing build dependencies..."
    sudo apt-get update -qq
    sudo apt-get install -y \
        build-essential flex bison libssl-dev libelf-dev bc \
        dpkg-dev debhelper fakeroot ccache rsync gpg libdw-dev \
        curl jq xz-utils dwarves
    log "Build dependencies installed."
    exit 0
fi

# ---- Resolve kernel version ----
resolve_version() {
    local url="https://www.kernel.org/releases.json"

    if [[ -n "$VERSION" ]]; then
        log "Using pinned kernel version: $VERSION"
        return 0
    fi

    log "Resolving latest $BRANCH kernel from $url..."

    # Always fetch a fresh copy — a stale cache would silently pin us to an
    # old version and defeat the point of tracking a rolling branch.
    local tmp_json="${CACHE_DIR}/releases.json.tmp"
    curl -fsSL -o "$tmp_json" "$url" || die "Failed to fetch releases.json"

    VERSION=$(jq -r --arg b "$BRANCH" \
        '[.releases[] | select(.moniker == $b)] | .[0].version // empty' \
        "$tmp_json" 2>/dev/null)
    if [[ -z "$VERSION" ]]; then
        die "Could not resolve version for branch '$BRANCH'. Try --version X.Y.Z"
    fi

    # Keep a provenance record of the snapshot this version was resolved from.
    if [[ ! -f "${CACHE_DIR}/releases-${VERSION}.json" ]]; then
        mv "$tmp_json" "${CACHE_DIR}/releases-${VERSION}.json"
        log "Saved releases snapshot: ${CACHE_DIR}/releases-${VERSION}.json"
    else
        rm -f "$tmp_json"
    fi

    log "Kernel version: $VERSION"
}

# ---- Download and verify tarball ----
fetch_tarball() {
    local ver="$1"
    local base_url="https://cdn.kernel.org/pub/linux/kernel"
    local major=$(echo "$ver" | cut -d. -f1)
    local tarball="linux-${ver}.tar.xz"
    local signature="linux-${ver}.tar.sign"

    log "Fetching linux-${ver}.tar.xz..."

    if [[ ! -f "${CACHE_DIR}/${tarball}" ]]; then
        mkdir -p "$CACHE_DIR"
        curl -fsSL -o "${CACHE_DIR}/${tarball}" "${base_url}/v${major}.x/${tarball}" || die "Failed to download $tarball"
    fi

    if [[ ! -f "${CACHE_DIR}/${signature}" ]]; then
        curl -fsSL -o "${CACHE_DIR}/${signature}" "${base_url}/v${major}.x/${signature}" || die "Failed to download $signature"
    fi

    # GPG verification is mandatory: the release-signing keyring must be present.
    if [[ ! -f "${KEYS_DIR}/kernel-release-signing.asc" ]]; then
        die "Missing keyring at ${KEYS_DIR}/kernel-release-signing.asc — GPG verification is mandatory"
    fi

    # kernel.org's .tar.sign is a signature for the uncompressed .tar archive,
    # not the .tar.xz or .tar.gz. Decompress for verification.
    local plain_tar="${CACHE_DIR}/linux-${ver}.tar"
    if [[ ! -f "$plain_tar" ]]; then
        log "Decompressing tarball for signature verification..."
        # Use -c (stdout) so unxz doesn't try to preserve the ownership of a
        # possibly root-owned cached tarball, which fails for non-root users.
        unxz -c "${CACHE_DIR}/${tarball}" > "$plain_tar" || die "Failed to decompress tarball for verification"
    fi

    # Verify signature against the kernel.org release-signing key
    log "Verifying GPG signature..."
    local tmp_gpg_home
    tmp_gpg_home=$(mktemp -d)
    gpg --homedir "$tmp_gpg_home" --batch --import "${KEYS_DIR}/kernel-release-signing.asc" >/dev/null 2>&1
    if gpg --homedir "$tmp_gpg_home" --batch --verify "${CACHE_DIR}/${signature}" "$plain_tar"; then
        log "Signature verified."
    else
        rm -rf "$tmp_gpg_home"
        die "GPG signature verification failed — check keys"
    fi
    rm -rf "$tmp_gpg_home"

    # Keep the decompressed .tar in cache — it will be used for extraction.
    # This ensures the verified file is the exact file that gets extracted.
}

# ---- Extract source tree ----
# Sets the global SRC_DIR (overwrites the default)
extract_source() {
    local ver="$1"
    local src_dir="${SRC_DIR}/linux-${ver}"

    log "Extracting source to ${src_dir}..."

    if [[ $CLEAN_BUILD -eq 1 && -d "$src_dir" ]]; then
        rm -rf "$src_dir"
    fi

    if [[ ! -d "$src_dir" ]]; then
        mkdir -p "$SRC_DIR"
        # Extract from the verified .tar file (not the .tar.xz) to ensure
        # we extract exactly what was verified.
        tar xf "${CACHE_DIR}/linux-${ver}.tar" -C "$SRC_DIR" || die "Extraction failed"
    else
        log "Source tree already exists at ${src_dir} (use --clean to rebuild)"
    fi

    SRC_DIR="$src_dir"
}

# ---- Configure the kernel ----
configure_kernel() {
    local src_dir="$1"
    log "Configuring kernel..."

    cd "$src_dir"

    # Start from defconfig
    make O="$BUILD_DIR" defconfig -j$JOBS >/dev/null 2>&1 || die "defconfig failed"

    # The fragment describes the modular kernel; derive the monolithic one from it
    if [[ $MODULAR -eq 0 ]]; then
        log "Converting ${FRAGMENT##*/} for a monolithic kernel (=m to =y)"
        "${SCRIPT_DIR}/scripts/make-monolithic.sh" "$FRAGMENT" "$BUILD_DIR/monolithic.fragment" \
            || die "make-monolithic.sh failed"
        FRAGMENT="$BUILD_DIR/monolithic.fragment"
    fi

    # Merge our config fragment
    log "Merging config fragment: ${FRAGMENT##*/}"
    scripts/kconfig/merge_config.sh -m -O "$BUILD_DIR" "$BUILD_DIR/.config" "$FRAGMENT" >/dev/null || die "merge_config.sh failed"

    # Finalize
    make O="$BUILD_DIR" olddefconfig -j$JOBS >/dev/null 2>&1 || die "olddefconfig failed"

    # Fail if any fragment line was silently dropped or overridden
    log "Checking that every fragment line took effect..."
    "${SCRIPT_DIR}/scripts/check-config.sh" "$FRAGMENT" "$BUILD_DIR/.config" \
        || die "Config check failed — fix the lines listed above in config/kernel.fragment"

    # Show key settings (use exact match to avoid false positives)
    log "CONFIG_MODULES=$(grep '^CONFIG_MODULES=' "$BUILD_DIR/.config" 2>/dev/null | head -1 | cut -d= -f2 || echo 'not set')"
    log "CONFIG_LOCALVERSION_AUTO=$(grep '^CONFIG_LOCALVERSION_AUTO=' "$BUILD_DIR/.config" 2>/dev/null | head -1 | cut -d= -f2 || echo 'not set')"
}

# ---- Build the kernel ----
build_kernel() {
    local src_dir="$1"
    log "Building kernel (make -j${JOBS})..."

    cd "$src_dir"

    make O="$BUILD_DIR" -j$JOBS all 2>&1 | tail -5 || die "Kernel build failed"

    log "Kernel built successfully."
}

# ---- Package as .deb ----
package_deb() {
    local src_dir="$1"
    local ver="$2"
    log "Packaging as .deb..."

    cd "$src_dir"

    # Ensure output directory exists
    mkdir -p "$OUT_DIR"

    # Remove stale packaging output from previous builds (e.g. built with a
    # different --localversion) so we can never pick up the wrong file below.
    rm -f "$src_dir"/linux-image-*.deb "$src_dir"/linux-libc-dev*.deb \
        "$src_dir"/linux-headers-*.deb "$src_dir"/*.buildinfo "$src_dir"/*.changes

    # Package version: <upstream>-<revision>
    local pkg_ver="${ver}-1"

    # Build the binary package
    # Note: dpkg-buildpackage writes its output (.deb, .buildinfo, .changes)
    # to the CWD, which is $src_dir here.
    # The nokerneldbg profile skips the very large -dbg package that
    # CONFIG_DEBUG_INFO would otherwise produce.
    DEB_BUILD_PROFILES="pkg.linux-upstream.nokerneldbg" \
    make O="$BUILD_DIR" bindeb-pkg \
        KDEB_PKGVERSION="${pkg_ver}" \
        LOCALVERSION="${LOCALVER}" \
        KDEB_SOURCE_COMPRESS=gzip \
        -j1 2>&1 | tail -10 || die "deb packaging failed"

    # Find the output .deb - dpkg-buildpackage outputs to the CWD (which is $src_dir)
    local deb
    deb=$(find "$src_dir" -maxdepth 1 -name 'linux-image-*.deb' 2>/dev/null | head -1)

    if [[ -z "$deb" || ! -f "$deb" ]]; then
        die "Could not find the output .deb file. Check the build log above."
    fi

    # Copy linux-image to out/
    local out_name
    out_name=$(basename "$deb")
    cp "$deb" "${OUT_DIR}/${out_name}"

    # Copy linux-libc-dev to out/ (if present)
    local libc_deb
    libc_deb=$(find "$src_dir" -maxdepth 1 -name 'linux-libc-dev*.deb' 2>/dev/null | head -1)
    if [[ -n "$libc_deb" && -f "$libc_deb" ]]; then
        cp "$libc_deb" "${OUT_DIR}/"
        log "Output: ${OUT_DIR}/$(basename "$libc_deb")"
    fi

    # Copy linux-headers to out/ (modular builds only; needed for DKMS)
    local hdr_deb
    hdr_deb=$(find "$src_dir" -maxdepth 1 -name 'linux-headers-*.deb' 2>/dev/null | head -1)
    if [[ -n "$hdr_deb" && -f "$hdr_deb" ]]; then
        cp "$hdr_deb" "${OUT_DIR}/"
        log "Output: ${OUT_DIR}/$(basename "$hdr_deb")"
    fi

    # Copy package metadata (.buildinfo/.changes) to out/
    local meta
    for meta in "$src_dir"/*.buildinfo "$src_dir"/*.changes; do
        if [[ -f "$meta" ]]; then
            cp "$meta" "${OUT_DIR}/"
            log "Output: ${OUT_DIR}/$(basename "$meta")"
        fi
    done

    log "Output: ${OUT_DIR}/${out_name}"
    echo ""
    echo "================================================================="
    echo "  Build complete!"
    echo "  Package:  ${OUT_DIR}/${out_name}"
    echo "  Version:  ${ver}${LOCALVER}"
    echo ""
    echo "  To install on a target:"
    echo "    scp ${OUT_DIR}/${out_name} <target>:"
    echo "    ssh <target> 'sudo apt install ./${out_name}'"
    echo "    ssh <target> 'sudo reboot'"
    echo "================================================================="
}

# ---- Main ----
main() {
    # Ensure all directories exist
    mkdir -p "$SRC_DIR" "$CACHE_DIR" "$OUT_DIR" "$KEYS_DIR" "$CONFIG_DIR"

    resolve_version

    if [[ $DRY_RUN -eq 1 ]]; then
        log "Version: $VERSION (branch=$BRANCH)"
        log "Would build linux-image-${VERSION}${LOCALVER}"
        log "Output dir: ${OUT_DIR}/"
        exit 0
    fi

    fetch_tarball "$VERSION"

    extract_source "$VERSION"

    configure_kernel "$SRC_DIR"
    build_kernel "$SRC_DIR"
    package_deb "$SRC_DIR" "$VERSION"
}

main "$@"
