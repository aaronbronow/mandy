#!/usr/bin/env bash

# 🌿 Mandy (Manual Discovery) Installer
# This script downloads and installs the latest Mandy binaries.

set -e

# --- Configuration ---
OWNER="aaronbronow"
REPO="mandy"
INSTALL_PREFIX="${PREFIX:-/usr/local}"
BINARY_DIR="$INSTALL_PREFIX/bin"
VERSION="${MANDY_VERSION:-latest}"

# Colors
GREEN='\033[0;32m'
BLUE='\033[0;34m'
RED='\033[0;31m'
NC='\033[0m' # No Color

echo -e "${BLUE}🌿 Installing Mandy (Manual Discovery)...${NC}"

# --- Dependency Check ---
echo -n "Checking for YAMLScript (ys)... "
if command -v ys >/dev/null 2>&1; then
    echo -e "${GREEN}Found${NC}"
else
    echo -e "${RED}Not Found${NC}"
    echo -e "  Note: Mandy works best with YAMLScript. Install it via: source <(curl -sL https://in-1.cc) --local ys"
fi

# --- Platform Detection ---
OS="$(uname -s | tr '[:upper:]' '[:lower:]')"
ARCH="$(uname -m)"

case "$ARCH" in
    x86_64) ARCH="x64" ;;
    arm64|aarch64) ARCH="arm64" ;;
    *) echo -e "${RED}Unsupported architecture: $ARCH${NC}"; exit 1 ;;
esac

TARGET="${OS}-${ARCH}"
echo -e "Detected platform: ${BLUE}${TARGET}${NC}"

# --- Download & Install ---
TEMP_DIR=$(mktemp -d)
if [ "$VERSION" = "latest" ]; then
    LATEST_TAG="$(curl -fsSL "https://api.github.com/repos/${OWNER}/${REPO}/releases/latest" 2>/dev/null | sed -n 's/.*"tag_name":[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1 || true)"
    RELEASE_VER="${LATEST_TAG#v}"
    RELEASE_VER="${RELEASE_VER:-0.6.0}"
    TARBALL="mandy-v${RELEASE_VER}-${TARGET}.tar.gz"
    URL="https://github.com/${OWNER}/${REPO}/releases/latest/download/${TARBALL}"
else
    RELEASE_VER="${VERSION#v}"
    TARBALL="mandy-v${RELEASE_VER}-${TARGET}.tar.gz"
    URL="https://github.com/${OWNER}/${REPO}/releases/download/${VERSION}/${TARBALL}"
fi

echo -e "Downloading pre-compiled native binary from ${BLUE}${URL}${NC}..."

NATIVE_MANDY=""
NATIVE_UI=""

if [ "${MANDY_FROM_SOURCE:-0}" != "1" ] && curl -L --fail -o "${TEMP_DIR}/${TARBALL}" "$URL"; then
    echo "Extracting pre-compiled native binaries..."
    tar -xzf "${TEMP_DIR}/${TARBALL}" -C "$TEMP_DIR"
    NATIVE_MANDY="$TEMP_DIR/bin/mandy"
    NATIVE_UI="$TEMP_DIR/bin/mandy-ui"
else
    echo -e "${BLUE}Pre-compiled tarball unavailable or source build requested; compiling native binaries (GraalVM + Bun)...${NC}"
    if ! command -v git >/dev/null 2>&1 || ! command -v make >/dev/null 2>&1; then
        echo -e "${RED}git and make are required to compile Mandy natively from source.${NC}"
        rm -rf "$TEMP_DIR"
        exit 1
    fi
    git clone --depth 1 "https://github.com/${OWNER}/${REPO}.git" "${TEMP_DIR}/src"
    (cd "${TEMP_DIR}/src" && make build)
    NATIVE_MANDY="${TEMP_DIR}/src/mandy"
    NATIVE_UI="${TEMP_DIR}/src/bin/mandy-ui"
fi

if [ ! -x "$NATIVE_MANDY" ] || [ ! -x "$NATIVE_UI" ]; then
    echo -e "${RED}Native binary build/extraction failed.${NC}"
    rm -rf "$TEMP_DIR"
    exit 1
fi

echo -e "Installing native binaries to ${GREEN}${BINARY_DIR}${NC}..."
if [ ! -w "$BINARY_DIR" ]; then
    echo "Requesting sudo permissions to install to $BINARY_DIR"
    sudo mkdir -p "$BINARY_DIR"
    sudo mv "$NATIVE_MANDY" "$NATIVE_UI" "$BINARY_DIR/"
else
    mkdir -p "$BINARY_DIR"
    mv "$NATIVE_MANDY" "$NATIVE_UI" "$BINARY_DIR/"
fi

# --- Cleanup ---
rm -rf "$TEMP_DIR"

echo -e "\n${GREEN}Successfully installed Mandy v${RELEASE_VER}!${NC}"
echo -e "Run ${BLUE}mandy --help${NC} to get started."
