# ArxOS - GNU Makefile
# Orchestrates the build process for kernel, rootfs, and bootable ISO.

# --- Variables ---
BUILD_DIR      := build
OUTPUT_DIR     := output
SCRIPTS_DIR    := scripts
TESTS_DIR      := tests

KERNEL_VERSION := 6.12.28
ARCH           := x86_64
ISO_NAME       := arxos-0.1.0-$(ARCH).iso

# --- Phony Targets ---
.PHONY: all kernel rootfs iso quick-iso docker-iso test clean help

# --- Default Target ---
all: iso

# --- Build Targets ---

# Build the Linux kernel
kernel:
	@echo "==> Building Linux $(KERNEL_VERSION) for $(ARCH)..."
	@mkdir -p $(BUILD_DIR)
	@bash $(SCRIPTS_DIR)/build_kernel.sh $(KERNEL_VERSION) $(ARCH) $(BUILD_DIR)

# Bootstrap the root filesystem
rootfs:
	@echo "==> Bootstrapping base root filesystem..."
	@mkdir -p $(BUILD_DIR)/rootfs
	@sudo bash $(SCRIPTS_DIR)/bootstrap_rootfs.sh $(BUILD_DIR)/rootfs $(ARCH)

# Create the hybrid bootable ISO image
iso: kernel rootfs
	@echo "==> Generating bootable ISO image..."
	@mkdir -p $(OUTPUT_DIR)
	@sudo bash $(SCRIPTS_DIR)/create_iso.sh $(BUILD_DIR) $(OUTPUT_DIR)/$(ISO_NAME)
	@echo "==> Build complete. ISO available at $(OUTPUT_DIR)/$(ISO_NAME)"

# Quick ISO using Alpine's pre-built kernel (Linux only, requires root)
quick-iso:
	@echo "==> Building quick ISO with pre-built kernel..."
	@sudo bash $(SCRIPTS_DIR)/quick_iso.sh

# Docker-based ISO build (works on Windows/macOS/Linux)
docker-iso:
	@echo "==> Building ISO via Docker..."
	docker build -t arxos-builder .
	docker run --privileged --rm -v "$(CURDIR)/output:/project/output" arxos-builder
	@echo "==> ISO available at $(OUTPUT_DIR)/"

# Run automated security audits and tests
test:
	@echo "==> Running security audits and system tests..."
	@bash $(TESTS_DIR)/security_audit.sh

# Clean build artifacts
clean:
	@echo "==> Cleaning build and output directories..."
	@rm -rf $(BUILD_DIR) $(OUTPUT_DIR)
	@echo "==> Clean complete."

# Print help information
help:
	@echo "ArxOS Build System"
	@echo "------------------"
	@echo "Available targets:"
	@echo "  all        - Build kernel, rootfs, and ISO (default)"
	@echo "  kernel     - Compile the Linux kernel"
	@echo "  rootfs     - Bootstrap the base root filesystem"
	@echo "  iso        - Generate the bootable ISO image (depends on kernel, rootfs)"
	@echo "  quick-iso  - Fast ISO build using Alpine's pre-built kernel (Linux, root)"
	@echo "  docker-iso - Build ISO via Docker (works on Windows/macOS/Linux)"
	@echo "  test       - Run security audits and tests"
	@echo "  clean      - Remove build artifacts (build/ and output/ directories)"
	@echo "  help       - Show this help message"
	@echo ""
	@echo "Variables:"
	@echo "  KERNEL_VERSION: $(KERNEL_VERSION)"
	@echo "  ARCH:           $(ARCH)"

