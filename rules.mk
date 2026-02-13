# SPDX-License-Identifier: MIT
#
# Local Development Rules
# Simulates OpenWrt rules.mk for standalone builds
#

# Build system paths (absolute)
TOPDIR := $(shell pwd)
INCLUDE_DIR := $(TOPDIR)

# Export variables for sub-makefiles
export TOPDIR INCLUDE_DIR

# Prevent parallel build issues
.NOTPARALLEL:

# Default shell
SHELL := /bin/bash

# Silent mode (use V=1 for verbose output)
ifndef V
  Q := @
  MAKEFLAGS += --no-print-directory
endif

# Common build flags
CFLAGS ?= -O2 -Wall
LDFLAGS ?=

# Export build flags
export CFLAGS LDFLAGS
