# SPDX-License-Identifier: MIT
#
# pbr-tun -- Policy-Based Routing for TUN Interfaces
#

# Set build system paths for local development
TOPDIR ?= $(shell pwd)
INCLUDE_DIR ?= $(TOPDIR)

include $(TOPDIR)/rules.mk

PKG_NAME:=pbr-tun
PKG_VERSION:=1.0.0
PKG_RELEASE:=1
PKG_LICENSE:=MIT
PKG_MAINTAINER:=Wind4

include $(INCLUDE_DIR)/package.mk

define Package/pbr-tun
  SECTION:=net
  CATEGORY:=Network
  TITLE:=Policy-Based Routing for TUN/WireGuard interfaces
  DEPENDS:=+nftables +ip-full +jsonfilter +kmod-nft-fib
  PKGARCH:=all
endef

define Package/pbr-tun/description
  Lightweight policy-based routing for TUN/WireGuard tunnel interfaces.
  Routes LAN and router-originated traffic through specified tunnels based
  on IP address, port, and fwmark rules. Includes mark-based loop prevention,
  strict enforcement, and a commit-confirm-revert safety mechanism.
endef

define Package/pbr-tun/conffiles
/etc/config/pbr-tun
endef

define Package/pbr-tun/install
	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_CONF) ./root/etc/config/pbr-tun $(1)/etc/config/pbr-tun

	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) ./root/etc/init.d/pbr-tun $(1)/etc/init.d/pbr-tun

	$(INSTALL_DIR) $(1)/etc/hotplug.d/iface
	$(INSTALL_DATA) ./root/etc/hotplug.d/iface/70-pbr-tun \
		$(1)/etc/hotplug.d/iface/70-pbr-tun

	$(INSTALL_DIR) $(1)/usr/share/pbr-tun
endef

$(eval $(call BuildPackage,pbr-tun))
