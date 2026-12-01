# ==============================================================================
# ArxOS ISO Builder — Docker Environment
# Provides a complete Linux build environment on any OS (Windows/macOS/Linux).
#
# Usage:
#   docker build -t arxos-builder .
#   docker run --privileged -v ./output:/project/output arxos-builder
#
# The ISO will appear in ./output/arxos-0.1.0-x86_64.iso
# ==============================================================================

FROM alpine:3.21

LABEL maintainer="ArxOS Build System"
LABEL description="Containerized ISO build environment for ArxOS"

# Install all build dependencies
RUN apk add --no-cache \
    bash coreutils findutils grep sed \
    wget curl tar gzip xz cpio \
    squashfs-tools xorriso \
    syslinux isolinux \
    sudo shadow \
    && mkdir -p /project

# Copy full project into the container
COPY . /project/
WORKDIR /project

# Make scripts executable
RUN chmod +x scripts/*.sh

# Default command: build the ISO
CMD ["bash", "scripts/quick_iso.sh"]
