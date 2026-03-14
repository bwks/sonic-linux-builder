#!/usr/bin/env bash
#
# Build a SONiC Virtual Switch (VS) image with ZTP enabled.
#
set -euo pipefail

trap 'echo "ERROR: Build failed at line $LINENO (exit $?)" >&2' ERR

# ── Defaults ─────────────────────────────────────────────────────────────────
BUILD_DIR="./sonic-buildimage"
BRANCH="202505"
JOBS="$(nproc)"
REPO_URL="https://github.com/sonic-net/sonic-buildimage.git"

# ── Usage ────────────────────────────────────────────────────────────────────
usage() {
    cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Build a SONiC VS image with Zero Touch Provisioning (ZTP) enabled.

Options:
  -d <dir>      Build directory (default: $BUILD_DIR)
  -b <branch>   Git branch to build (default: $BRANCH)
  -j <jobs>     Parallel build jobs (default: $JOBS)
  -h            Show this help message
EOF
    exit 0
}

# ── Argument parsing ────────────────────────────────────────────────────────
while getopts "d:b:j:h" opt; do
    case "$opt" in
        d) BUILD_DIR="$OPTARG" ;;
        b) BRANCH="$OPTARG" ;;
        j) JOBS="$OPTARG" ;;
        h) usage ;;
        *) usage ;;
    esac
done

# ── Prerequisite checks ────────────────────────────────────────────────────
echo "==> Checking prerequisites..."

for cmd in git docker make uv; do
    if ! command -v "$cmd" &>/dev/null; then
        echo "ERROR: '$cmd' is not installed or not in PATH." >&2
        exit 1
    fi
done

if ! docker info &>/dev/null; then
    echo "ERROR: Docker daemon is not running." >&2
    exit 1
fi

# Disk space warning (check filesystem of target parent directory)
parent_dir="$(cd "$(dirname "$BUILD_DIR")" 2>/dev/null && pwd)" || parent_dir="$(pwd)"
avail_gb=$(df --output=avail -BG "$parent_dir" 2>/dev/null | tail -1 | tr -dc '0-9')
if [[ -n "$avail_gb" ]] && (( avail_gb < 300 )); then
    echo "WARNING: Only ${avail_gb}GB disk space available. SONiC builds typically need ~300GB." >&2
fi

# RAM warning
total_ram_kb=$(awk '/^MemTotal:/ {print $2}' /proc/meminfo 2>/dev/null || echo 0)
total_ram_gb=$(( total_ram_kb / 1024 / 1024 ))
if (( total_ram_gb < 8 )); then
    echo "WARNING: Only ${total_ram_gb}GB RAM detected. At least 8GB is recommended." >&2
fi

# ── Load overlay module if needed ───────────────────────────────────────────
if ! grep -q '^overlay ' /proc/modules 2>/dev/null; then
    echo "==> Loading overlay kernel module..."
    sudo modprobe overlay
fi

# ── Create Python venv ──────────────────────────────────────────────────────
echo "==> Setting up Python virtual environment..."
uv venv .venv
# shellcheck source=/dev/null
source .venv/bin/activate
uv pip install jinjanator

# ── Clone or reuse repo ─────────────────────────────────────────────────────
if [[ -d "$BUILD_DIR/.git" ]]; then
    echo "==> Reusing existing clone at $BUILD_DIR"
    cd "$BUILD_DIR"
    current_branch="$(git rev-parse --abbrev-ref HEAD)"
    if [[ "$current_branch" != "$BRANCH" ]]; then
        echo "    Switching from '$current_branch' to '$BRANCH'..."
        git checkout "$BRANCH"
    fi
    git pull
else
    echo "==> Cloning sonic-buildimage (branch: $BRANCH)..."
    git clone --branch "$BRANCH" --recurse-submodules "$REPO_URL" "$BUILD_DIR"
    cd "$BUILD_DIR"
fi

# ── Fix Docker build networking ────────────────────────────────────────────
# The SONiC build hooks (pre_run_buildinfo) modify the container's apt sources
# and network configuration in a way that breaks DNS resolution under Docker
# BuildKit's default network sandbox. Using --network=host fixes this.
# Also override the default Azure mirrors with deb.debian.org for reliability.
export MIRROR_URLS="http://deb.debian.org/debian/"
export MIRROR_SECURITY_URLS="http://deb.debian.org/debian-security/"

if ! grep -q -- '--network=host' Makefile.work; then
    echo "==> Patching Makefile.work to use --network=host for Docker builds..."
    sed -i 's/docker build --no-cache/docker build --no-cache --network=host/g' Makefile.work
fi

# ── Initialize ──────────────────────────────────────────────────────────────
echo "==> Running make init..."
make init

# ── Configure platform ──────────────────────────────────────────────────────
# Skip legacy Debian environments (Buster/Bullseye) and build only with Bookworm
echo "==> Configuring platform VS..."
make configure PLATFORM=vs NOBUSTER=1 NOBULLSEYE=1 NOSTRETCH=1 NOJESSIE=1

# ── Enable ZTP ──────────────────────────────────────────────────────────────
echo "==> Enabling ZTP in rules/config..."
CONFIG_FILE="rules/config"

if grep -q '^ENABLE_ZTP = y' "$CONFIG_FILE"; then
    echo "    ZTP is already enabled."
elif grep -q '^#.*ENABLE_ZTP' "$CONFIG_FILE"; then
    echo "    Uncommenting ENABLE_ZTP..."
    sed -i 's/^#\s*ENABLE_ZTP\s*=.*/ENABLE_ZTP = y/' "$CONFIG_FILE"
else
    echo "    Appending ENABLE_ZTP = y..."
    echo 'ENABLE_ZTP = y' >> "$CONFIG_FILE"
fi

# Verify
if ! grep -q '^ENABLE_ZTP = y' "$CONFIG_FILE"; then
    echo "ERROR: Failed to enable ZTP in $CONFIG_FILE" >&2
    exit 1
fi

# ── Build ───────────────────────────────────────────────────────────────────
echo "==> Building SONiC VS image (jobs: $JOBS)..."
make SONIC_BUILD_JOBS="$JOBS" NOBUSTER=1 NOBULLSEYE=1 NOSTRETCH=1 NOJESSIE=1 target/sonic-vs.img.gz

# ── Report ──────────────────────────────────────────────────────────────────
OUTPUT="target/sonic-vs.img.gz"
if [[ -f "$OUTPUT" ]]; then
    SIZE=$(du -h "$OUTPUT" | cut -f1)
    echo ""
    echo "==> Build complete!"
    echo "    Image: $(pwd)/$OUTPUT"
    echo "    Size:  $SIZE"
else
    echo "ERROR: Expected output file '$OUTPUT' not found." >&2
    exit 1
fi
