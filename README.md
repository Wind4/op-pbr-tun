# pbr-tun

Policy-Based Routing for TUN/WireGuard interfaces on OpenWrt.

## Overview

`pbr-tun` is a lightweight OpenWrt package that provides policy-based routing
for TUN/WireGuard tunnel interfaces. It routes LAN and router-originated
traffic through specified tunnels based on IP address, port, and fwmark rules.

**Key features:**

- **Policy-Based Routing** — Route traffic by source IP, destination IP, port, protocol, and fwmark
- **Automatic Interface Discovery** — No manual interface sections; tunnels are auto-discovered from policies
- **Mark-Based Loop Prevention** — Prevents VPN encapsulated traffic from re-entering the tunnel
- **Strict Enforcement** — Dual-layer protection (routing blackhole + nftables reject) drops traffic when the target tunnel is down
- **Commit-Confirm-Revert** — Safety mechanism auto-reverts config changes if not confirmed within a timeout, surviving reboots
- **Zero Residual Guarantee** — All routing tables, ip rules, and nftables rules are completely removed when the service stops
- **Hotplug Integration** — Automatic reconfiguration on interface up/down events with debounce and managed interface filtering
- **IPv6 Support** — Optional IPv6 policy routing with per-family address classification

## Requirements

- OpenWrt 23.05+ (nftables-based firewall)
- `nftables` — Packet filtering and marking
- `ip-full` — Full iproute2 utilities (ip rule, ip route)
- `jsonfilter` — JSON parsing for ubus interface resolution
- `kmod-nft-fib` — Kernel module for FIB lookups in nftables

## Quick Start

```bash
# Install the package
opkg install pbr-tun

# Edit configuration
vi /etc/config/pbr-tun

# Enable and start
uci set pbr-tun.globals.enabled='1'
uci commit pbr-tun
/etc/init.d/pbr-tun enable
/etc/init.d/pbr-tun start

# Verify
/etc/init.d/pbr-tun status
```

## Configuration

Edit `/etc/config/pbr-tun`:

```uci
config globals 'globals'
    option enabled '1'
    option verbosity '2'
    option strict_enforcement '1'
    option mark_mask '0x00ff0000'
    option mark_offset '2'
    option ipv6_enabled '0'
    option rt_table_offset '220'
    option rule_priority '1000'
    option revert_delay '60'

config policy
    option name 'LAN to VPN'
    option interface 'vpn_tokyo'
    option src_addr '192.168.1.0/24'

config policy
    option name 'Router DNS via VPN'
    option interface 'vpn_tokyo'
    option src_addr 'local'
    option dest_port '53'
    option proto 'tcp udp'
```

Interfaces are **auto-discovered** from policies — no separate interface
sections are needed. Marks and routing tables are auto-assigned based on
the order interfaces first appear in enabled policies.

**Important:** Your VPN client must mark its own encapsulated traffic to
prevent routing loops. Set fwmark to any value with non-zero bits within
`mark_mask` (e.g., `0x00010000`):

```
# WireGuard (/etc/config/network)
option fwmark '0x00010000'

# OpenVPN (/etc/config/openvpn)
option mark '0x00010000'
```

## Usage

```bash
# Service control
/etc/init.d/pbr-tun start       # Start the service
/etc/init.d/pbr-tun stop        # Stop (zero residual cleanup)
/etc/init.d/pbr-tun restart     # Full restart
/etc/init.d/pbr-tun reload      # Reload config without full teardown
/etc/init.d/pbr-tun status      # Show interfaces, policies, pending commits

# Safe configuration changes
/etc/init.d/pbr-tun commit 60   # Apply with 60s auto-revert timer
/etc/init.d/pbr-tun confirm     # Confirm changes (cancel revert timer)
/etc/init.d/pbr-tun revert      # Manually revert to last confirmed config

# Boot management
/etc/init.d/pbr-tun enable      # Enable at boot
/etc/init.d/pbr-tun disable     # Disable at boot

# Diagnostics
ip rule show                     # View active ip rules
ip route show table 220          # View tunnel routing table
nft list table inet pbr_tun      # View nftables rules
logread -e pbr-tun               # View service logs
```

## Build System

This package uses a dual-mode Makefile that works both in local development
and OpenWrt build environments.

### Local Development

```bash
make help          # Display available targets
make check         # Validate shell script syntax
make build         # Build and validate package
make release       # Create release tarball
make ipk           # Create IPK package (requires opkg-utils)
make clean         # Clean build artifacts
```

### OpenWrt SDK Build

```bash
# Copy package to OpenWrt SDK
cp -r pbr-tun /path/to/openwrt-sdk/package/

# Build with OpenWrt SDK
cd /path/to/openwrt-sdk
make package/pbr-tun/compile V=s

# Find the built IPK
find bin/ -name "pbr-tun*.ipk"
```

## Installation

### From IPK Package

```bash
scp pbr-tun_1.0.0-1_all.ipk root@192.168.1.1:/tmp/
ssh root@192.168.1.1 "opkg install /tmp/pbr-tun_1.0.0-1_all.ipk"
```

### Manual Installation

```bash
# Create release tarball
make release

# Extract and copy to router
tar -xzf build/release/pbr-tun-1.0.0-1.tar.gz
scp -r pbr-tun-1.0.0/root/* root@192.168.1.1:/

# Set permissions and enable
ssh root@192.168.1.1
chmod +x /etc/init.d/pbr-tun
/etc/init.d/pbr-tun enable
```

## Documentation

- **[User Guide](docs/USER-GUIDE.md)** — Complete user manual with examples and troubleshooting
- **[Design Document](docs/DESIGN.md)** — Technical architecture and implementation details

## License

MIT License

## Maintainer

Wind4

## Version

1.0.0-1
