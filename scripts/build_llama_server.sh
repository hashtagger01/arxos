#!/usr/bin/env bash
# Build a pinned llama.cpp server in the Alpine 3.21 rootfs without Edge repos.
set -euo pipefail

if [ "$#" -ne 3 ]; then
    echo "Usage: $0 ROOTFS PROJECT_DIR BUILD_DIR" >&2
    exit 2
fi

ROOTFS="$(realpath "$1")"
PROJECT_DIR="$(realpath "$2")"
BUILD_DIR="$(realpath -m "$3")"
LLAMA_COMMIT="fac2b15"
LLAMA_RELEASE="b13016"
LLAMA_SHA256="2ff4587a9f21da631355f8269bef860088a6d55ed033311f79d59bfdde5faf35"
ARCHIVE="${BUILD_DIR}/sources/llama.cpp-${LLAMA_RELEASE}.tar.gz"
VERSION_FILE="${ROOTFS}/usr/share/arxos/llama-server-version"

mkdir -p "${BUILD_DIR}/sources" "${ROOTFS}/usr/share/arxos"
if [ -x "${ROOTFS}/usr/bin/llama-server" ] && \
   [ "$(cat "$VERSION_FILE" 2>/dev/null || true)" = "$LLAMA_COMMIT" ]; then
    echo "[INFO] Reusing pinned llama-server ${LLAMA_RELEASE}."
    exit 0
fi

if [ ! -f "$ARCHIVE" ] || [ "$(sha256sum "$ARCHIVE" | awk '{print $1}')" != "$LLAMA_SHA256" ]; then
    rm -f "$ARCHIVE"
    wget -q --show-progress -O "$ARCHIVE" \
        "https://codeload.github.com/ggml-org/llama.cpp/tar.gz/${LLAMA_COMMIT}"
fi
echo "${LLAMA_SHA256}  ${ARCHIVE}" | sha256sum -c -

SOURCE_DIR="${ROOTFS}/tmp/arxos-llama-source"
BUILD_PATH="${ROOTFS}/tmp/arxos-llama-build"
rm -rf "$SOURCE_DIR" "$BUILD_PATH"
mkdir -p "$SOURCE_DIR"
tar -xzf "$ARCHIVE" --strip-components=1 -C "$SOURCE_DIR"

cleanup() {
    local ec=$?
    chroot "$ROOTFS" apk del .arxos-llama-build-deps >/dev/null 2>&1 || true
    rm -rf "$SOURCE_DIR" "$BUILD_PATH"
    return "$ec"
}
trap cleanup EXIT INT TERM

chroot "$ROOTFS" apk add --no-cache --virtual .arxos-llama-build-deps \
    build-base cmake linux-headers
chroot "$ROOTFS" cmake -S /tmp/arxos-llama-source -B /tmp/arxos-llama-build \
    -DCMAKE_BUILD_TYPE=Release \
    -DGGML_NATIVE=OFF \
    -DLLAMA_OPENSSL=OFF \
    -DLLAMA_BUILD_TESTS=OFF \
    -DLLAMA_BUILD_EXAMPLES=OFF \
    -DLLAMA_BUILD_TOOLS=ON \
    -DLLAMA_BUILD_SERVER=ON \
    -DLLAMA_BUILD_APP=OFF \
    -DLLAMA_BUILD_UI=OFF
chroot "$ROOTFS" cmake --build /tmp/arxos-llama-build --target llama-server \
    --parallel "${ARXOS_LLAMA_BUILD_JOBS:-2}"
install -m 0755 "${BUILD_PATH}/bin/llama-server" "${ROOTFS}/usr/bin/llama-server"
printf '%s\n' "$LLAMA_COMMIT" > "$VERSION_FILE"
echo "[INFO] Built llama-server ${LLAMA_RELEASE} from pinned commit ${LLAMA_COMMIT}."
