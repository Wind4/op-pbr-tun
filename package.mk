# SPDX-License-Identifier: MIT
#
# Local Development Package Build System
# Simulates OpenWrt package.mk for standalone builds
#

# Build system directories
TOPDIR ?= $(CURDIR)
INCLUDE_DIR ?= $(TOPDIR)
BUILD_DIR ?= $(TOPDIR)/build
PKG_BUILD_DIR ?= $(BUILD_DIR)/$(PKG_NAME)-$(PKG_VERSION)
RELEASE_DIR := $(BUILD_DIR)/release

# Color output for better readability (disable with NO_COLOR=1)
ifndef NO_COLOR
  COLOR_GREEN := \033[0;32m
  COLOR_BLUE := \033[0;34m
  COLOR_YELLOW := \033[0;33m
  COLOR_RED := \033[0;31m
  COLOR_RESET := \033[0m
else
  COLOR_GREEN :=
  COLOR_BLUE :=
  COLOR_YELLOW :=
  COLOR_RED :=
  COLOR_RESET :=
endif

# Exclude patterns for packaging
EXCLUDE_PATTERNS := \
	--exclude='.git' \
	--exclude='build' \
	--exclude='staging' \
	--exclude='*.swp' \
	--exclude='*.swo' \
	--exclude='*~' \
	--exclude='.cursor' \
	--exclude='.vscode' \
	--exclude='.idea'

# Default target
.PHONY: all
all: build

# Display package information
.PHONY: info
info:
	@printf "$(COLOR_BLUE)========================================$(COLOR_RESET)\n"
	@printf "$(COLOR_GREEN)Package:$(COLOR_RESET) $(PKG_NAME)\n"
	@printf "$(COLOR_GREEN)Version:$(COLOR_RESET) $(PKG_VERSION)-$(PKG_RELEASE)\n"
	@printf "$(COLOR_GREEN)License:$(COLOR_RESET) $(PKG_LICENSE)\n"
	@printf "$(COLOR_GREEN)Maintainer:$(COLOR_RESET) $(PKG_MAINTAINER)\n"
	@printf "$(COLOR_BLUE)========================================$(COLOR_RESET)\n"

# Prepare build directories
.PHONY: prepare
prepare:
	@printf "$(COLOR_YELLOW)>>> Preparing build environment...$(COLOR_RESET)\n"
	@mkdir -p $(BUILD_DIR) $(PKG_BUILD_DIR) $(RELEASE_DIR)

# Build phase - validate and prepare package
.PHONY: build
build: info prepare check
	@printf "$(COLOR_YELLOW)>>> Building package...$(COLOR_RESET)\n"
	@printf "$(COLOR_GREEN)✓ Build complete$(COLOR_RESET)\n"

# Validate shell scripts syntax
.PHONY: check
check:
	@printf "$(COLOR_YELLOW)>>> Validating shell scripts...$(COLOR_RESET)\n"
	@if [ -d root/etc/init.d ]; then \
		for script in root/etc/init.d/*; do \
			if [ -f "$$script" ]; then \
				sh -n "$$script" || exit 1; \
			fi; \
		done; \
		printf "$(COLOR_GREEN)✓ Init scripts OK$(COLOR_RESET)\n"; \
	fi
	@if [ -d root/etc/hotplug.d ]; then \
		find root/etc/hotplug.d -type f -exec sh -n {} \; || exit 1; \
		printf "$(COLOR_GREEN)✓ Hotplug scripts OK$(COLOR_RESET)\n"; \
	fi

# Create release package (tarball with README and root/)
.PHONY: release
release: build
	@printf "$(COLOR_YELLOW)>>> Creating release package...$(COLOR_RESET)\n"
	@tar -czf $(RELEASE_DIR)/$(PKG_NAME)-$(PKG_VERSION)-$(PKG_RELEASE).tar.gz \
		--transform='s,^,$(PKG_NAME)-$(PKG_VERSION)/,' \
		README.md root/ 2>/dev/null || \
		tar -czf $(RELEASE_DIR)/$(PKG_NAME)-$(PKG_VERSION)-$(PKG_RELEASE).tar.gz \
		README.md root/
	@printf "$(COLOR_GREEN)✓ Release package created:$(COLOR_RESET)\n"
	@printf "  $(RELEASE_DIR)/$(PKG_NAME)-$(PKG_VERSION)-$(PKG_RELEASE).tar.gz\n"
	@ls -lh $(RELEASE_DIR)/$(PKG_NAME)-$(PKG_VERSION)-$(PKG_RELEASE).tar.gz | awk '{print "  Size: " $$5}'

# Create IPK package for OpenWrt (requires proper environment)
.PHONY: ipk
ipk: build
	@printf "$(COLOR_YELLOW)>>> Creating IPK package...$(COLOR_RESET)\n"
	@if ! command -v opkg-build >/dev/null 2>&1; then \
		printf "$(COLOR_RED)Error: opkg-build not found$(COLOR_RESET)\n"; \
		printf "$(COLOR_YELLOW)Install opkg-utils: apt-get install opkg-utils$(COLOR_RESET)\n"; \
		exit 1; \
	fi
	@mkdir -p $(PKG_BUILD_DIR)/ipk/CONTROL
	@echo "Package: $(PKG_NAME)" > $(PKG_BUILD_DIR)/ipk/CONTROL/control
	@echo "Version: $(PKG_VERSION)-$(PKG_RELEASE)" >> $(PKG_BUILD_DIR)/ipk/CONTROL/control
	@echo "Architecture: all" >> $(PKG_BUILD_DIR)/ipk/CONTROL/control
	@echo "Maintainer: $(PKG_MAINTAINER)" >> $(PKG_BUILD_DIR)/ipk/CONTROL/control
	@echo "License: $(PKG_LICENSE)" >> $(PKG_BUILD_DIR)/ipk/CONTROL/control
	@echo "Section: net" >> $(PKG_BUILD_DIR)/ipk/CONTROL/control
	@echo "Description: Policy-Based Routing for TUN/WireGuard interfaces" >> $(PKG_BUILD_DIR)/ipk/CONTROL/control
	@mkdir -p $(PKG_BUILD_DIR)/ipk/etc/config
	@mkdir -p $(PKG_BUILD_DIR)/ipk/etc/init.d
	@mkdir -p $(PKG_BUILD_DIR)/ipk/etc/hotplug.d/iface
	@mkdir -p $(PKG_BUILD_DIR)/ipk/usr/share/pbr-tun
	@cp root/etc/config/pbr-tun $(PKG_BUILD_DIR)/ipk/etc/config/
	@cp root/etc/init.d/pbr-tun $(PKG_BUILD_DIR)/ipk/etc/init.d/
	@cp root/etc/hotplug.d/iface/70-pbr-tun $(PKG_BUILD_DIR)/ipk/etc/hotplug.d/iface/
	@chmod 755 $(PKG_BUILD_DIR)/ipk/etc/init.d/pbr-tun
	@chmod 644 $(PKG_BUILD_DIR)/ipk/etc/hotplug.d/iface/70-pbr-tun
	@chmod 600 $(PKG_BUILD_DIR)/ipk/etc/config/pbr-tun
	@opkg-build -Z gzip $(PKG_BUILD_DIR)/ipk $(BUILD_DIR)
	@printf "$(COLOR_GREEN)✓ IPK package created:$(COLOR_RESET)\n"
	@ls -1 $(BUILD_DIR)/*.ipk 2>/dev/null | tail -1

# Clean build artifacts
.PHONY: clean
clean:
	@printf "$(COLOR_YELLOW)>>> Cleaning build directory...$(COLOR_RESET)\n"
	@rm -rf $(BUILD_DIR)
	@printf "$(COLOR_GREEN)✓ Clean complete$(COLOR_RESET)\n"

# Help target
.PHONY: help
help:
	@printf "$(COLOR_BLUE)Available targets:$(COLOR_RESET)\n"
	@printf "  $(COLOR_GREEN)all$(COLOR_RESET)      - Build and validate package (default)\n"
	@printf "  $(COLOR_GREEN)info$(COLOR_RESET)     - Display package information\n"
	@printf "  $(COLOR_GREEN)build$(COLOR_RESET)    - Prepare and build package\n"
	@printf "  $(COLOR_GREEN)check$(COLOR_RESET)    - Validate shell script syntax\n"
	@printf "  $(COLOR_GREEN)release$(COLOR_RESET)  - Create release tarball\n"
	@printf "  $(COLOR_GREEN)ipk$(COLOR_RESET)      - Create IPK package (requires opkg-utils)\n"
	@printf "  $(COLOR_GREEN)clean$(COLOR_RESET)    - Remove build artifacts\n"
	@printf "\n"
	@printf "$(COLOR_BLUE)Examples:$(COLOR_RESET)\n"
	@printf "  make check          # Validate scripts\n"
	@printf "  make release        # Create release tarball\n"
	@printf "  make ipk            # Create IPK package\n"
	@printf "  NO_COLOR=1 make     # Disable color output\n"

# BuildPackage macro (simulates OpenWrt's package build system)
# This is called by $(eval $(call BuildPackage,package-name)) in the main Makefile
define BuildPackage
  # No-op for local builds - actual package building is done by OpenWrt SDK
endef
