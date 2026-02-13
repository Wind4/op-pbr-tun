# pbr-tun User Guide

> **Version**: 1.0.0
> **Date**: 2026-02-10

---

## Table of Contents

1. [Introduction](#1-introduction)
2. [Installation](#2-installation)
3. [Configuration Reference](#3-configuration-reference)
4. [Getting Started](#4-getting-started)
5. [Policy Examples](#5-policy-examples)
6. [VPN Client Setup](#6-vpn-client-setup)
7. [Safe Configuration Changes](#7-safe-configuration-changes)
8. [Service Management](#8-service-management)
9. [Diagnostics & Monitoring](#9-diagnostics--monitoring)
10. [Troubleshooting](#10-troubleshooting)
11. [Advanced Topics](#11-advanced-topics)
12. [FAQ](#12-faq)

---

## 1. Introduction

### What is pbr-tun?

`pbr-tun` is an OpenWrt package that lets you selectively route traffic
through VPN tunnels (WireGuard, OpenVPN, or any TUN-based interface).
Instead of sending all traffic through a VPN, you can define **policies**
that specify which traffic goes through which tunnel based on:

- **Source IP address** — Route specific LAN devices or subnets
- **Destination IP address** — Route traffic to specific remote networks
- **Port and protocol** — Route specific services (e.g., DNS, HTTPS)
- **Packet mark (fwmark)** — Route traffic marked by cgroups or other subsystems

### How It Works

1. You define policies in `/etc/config/pbr-tun`
2. Each policy specifies traffic matching criteria and a target tunnel interface
3. `pbr-tun` automatically creates nftables rules to mark matching packets
4. Marked packets are routed through the corresponding tunnel via ip rules
5. Unmatched traffic continues through the normal WAN route

### Key Concepts

- **Policy**: A rule that matches traffic and assigns it to a tunnel
- **Interface**: A tunnel interface defined in OpenWrt's network config (e.g., a WireGuard or OpenVPN interface)
- **Mark**: An internal fwmark value auto-assigned to each tunnel; used to route packets
- **Strict enforcement**: When enabled, traffic is dropped (not leaked to WAN) if the target tunnel is down
- **Commit-confirm-revert**: A safety mechanism that auto-reverts config changes if you don't confirm them

---

## 2. Installation

### Prerequisites

- OpenWrt 23.05 or later (nftables-based firewall)
- A working VPN tunnel interface (WireGuard, OpenVPN, etc.)

### Install from IPK

```bash
# Transfer the package to your router
scp pbr-tun_1.0.0-1_all.ipk root@192.168.1.1:/tmp/

# Install
ssh root@192.168.1.1
opkg install /tmp/pbr-tun_1.0.0-1_all.ipk
```

### Install from Release Tarball

```bash
# Extract the tarball
tar -xzf pbr-tun-1.0.0-1.tar.gz

# Copy files to router
scp -r pbr-tun-1.0.0/root/* root@192.168.1.1:/

# Set permissions
ssh root@192.168.1.1
chmod +x /etc/init.d/pbr-tun
```

### Verify Installation

```bash
# Check that the service script is in place
ls -la /etc/init.d/pbr-tun

# Check that the config file exists
cat /etc/config/pbr-tun

# Verify dependencies
which nft ip jsonfilter ubus
```

---

## 3. Configuration Reference

The configuration file is `/etc/config/pbr-tun`. It contains two types
of sections: one `globals` section and one or more `policy` sections.

### 3.1 Global Options

```uci
config globals 'globals'
    option enabled '1'
    option verbosity '2'
    option strict_enforcement '1'
    option ipv6_enabled '0'
    option mark_mask '0x00ff0000'
    option mark_offset '2'
    option rt_table_offset '220'
    option rule_priority '1000'
    option revert_delay '60'
```

| Option | Default | Description |
|--------|---------|-------------|
| `enabled` | `0` | Master switch. Set to `1` to enable the service. |
| `verbosity` | `2` | Log verbosity: `0`=silent, `1`=errors/warnings, `2`=info, `3`=debug |
| `strict_enforcement` | `1` | When `1`, traffic is dropped if the target tunnel is down. When `0`, traffic falls through to WAN. |
| `ipv6_enabled` | `0` | Set to `1` to enable IPv6 policy routing. |
| `mark_mask` | `0x00ff0000` | Bit mask for fwmark values. Advanced users only. |
| `mark_offset` | `2` | Starting mark slot for tunnels. Must be >= 2. Advanced users only. |
| `rt_table_offset` | `220` | Starting routing table ID. Range: 1-252. |
| `rule_priority` | `1000` | Starting ip rule priority. |
| `revert_delay` | `60` | Default timeout (seconds) for commit-confirm-revert. `0` disables. |

> **Tip:** Most users only need to change `enabled`, `strict_enforcement`,
> and `verbosity`. The mark and routing table options have safe defaults.

### 3.2 Policy Options

```uci
config policy
    option name 'My Policy'
    option enabled '1'
    option interface 'vpn_tokyo'
    option src_addr '192.168.1.0/24'
    option dest_addr ''
    option src_port ''
    option dest_port '443'
    option proto 'tcp'
    option match_mark ''
```

| Option | Default | Description |
|--------|---------|-------------|
| `name` | *(required)* | Human-readable name for this policy |
| `enabled` | `1` | Set to `0` to disable this policy without deleting it |
| `interface` | *(required)* | Target tunnel interface name (must match an interface in `/etc/config/network`) |
| `src_addr` | *(empty)* | Source address filter (see below) |
| `dest_addr` | *(empty)* | Destination address filter (see below) |
| `src_port` | *(empty)* | Source port(s) filter |
| `dest_port` | *(empty)* | Destination port(s) filter |
| `proto` | `auto` | Protocol: `tcp`, `udp`, `tcp udp`, or `auto` |
| `match_mark` | *(empty)* | Match existing packet fwmark |

#### Address Filters (`src_addr`, `dest_addr`)

| Value | Meaning |
|-------|---------|
| *(empty)* | Match all addresses |
| `192.168.1.0/24` | Match a subnet (CIDR notation) |
| `192.168.1.50` | Match a single IP |
| `192.168.1.100-192.168.1.200` | Match an IP range |
| `!192.168.1.100` | Match everything **except** this IP |
| `192.168.1.50 192.168.1.60` | Match multiple IPs (space-separated) |
| `local` | Match only router-originated traffic (src_addr only) |
| `!local` | Match only LAN traffic, not router-originated (src_addr only) |

When `ipv6_enabled=1`, IPv6 addresses are also accepted (e.g., `fd00::/64`).
IPv4 and IPv6 addresses can be mixed in the same field.

#### Port Filters (`src_port`, `dest_port`)

| Value | Meaning |
|-------|---------|
| *(empty)* | Match all ports |
| `443` | Match a single port |
| `80 443` | Match multiple ports (space-separated) |
| `1024-65535` | Match a port range |
| `!22` | Match everything **except** port 22 |

#### Protocol (`proto`)

| Value | Meaning |
|-------|---------|
| `auto` | Automatically selects `tcp udp` when ports are specified; otherwise matches all protocols |
| `tcp` | Match TCP only |
| `udp` | Match UDP only |
| `tcp udp` | Match both TCP and UDP |

#### Packet Mark (`match_mark`)

Match packets that already have a specific fwmark (set by cgroups, conntrack,
or other subsystems):

| Value | Meaning |
|-------|---------|
| `0x00000001` | Match exact mark value |
| `0x00000001/0x0000000F` | Match mark value with mask |
| `!0x00000001` | Match everything except this mark |

> **Important:** Use marks **outside** the `mark_mask` bit range to avoid
> conflicts with pbr-tun's own marks.

#### How `src_addr` Determines Chain Placement

The `src_addr` value automatically determines whether the policy applies to
LAN traffic (prerouting), router traffic (output), or both:

| `src_addr` | LAN traffic | Router traffic |
|------------|:-----------:|:--------------:|
| *(empty)* | Yes | Yes |
| `local` | No | Yes |
| `!local` | Yes | No |
| IP/CIDR/Range | Yes | No |
| `!`IP/CIDR/Range | Yes | Yes |

---

## 4. Getting Started

### Step 1: Set Up Your VPN Tunnel

First, ensure you have a working VPN tunnel. For example, a WireGuard
interface named `vpn_tokyo` in `/etc/config/network`:

```uci
config interface 'vpn_tokyo'
    option proto 'wireguard'
    option private_key '...'
    # ... WireGuard configuration ...

    # CRITICAL: Set fwmark for loop prevention
    option fwmark '0x00010000'
```

> **The fwmark setting on your VPN client is mandatory.** Without it,
> VPN encapsulated traffic will be re-routed into the tunnel, creating
> an infinite loop. See [Section 6](#6-vpn-client-setup) for details.

### Step 2: Configure pbr-tun

Edit `/etc/config/pbr-tun`:

```uci
config globals 'globals'
    option enabled '1'
    option verbosity '2'
    option strict_enforcement '1'

config policy
    option name 'LAN to VPN'
    option interface 'vpn_tokyo'
    option src_addr '192.168.1.0/24'
```

This routes all traffic from the 192.168.1.0/24 subnet through `vpn_tokyo`.

### Step 3: Start the Service

```bash
# Enable at boot
/etc/init.d/pbr-tun enable

# Start the service
/etc/init.d/pbr-tun start

# Verify it's running
/etc/init.d/pbr-tun status
```

Expected status output:

```
Status:  ACTIVE
Since:   2026-02-10 14:30:00
Enforce: strict
IPv6:    no

Interfaces (1):
  vpn_tokyo        wg0      10.0.0.1         table 220  UP

Policies (1):
   1. LAN to VPN                     -> vpn_tokyo        [lan]
```

### Step 4: Verify Routing

From a LAN client (e.g., 192.168.1.50):

```bash
# Check your public IP — should show the VPN exit IP
curl ifconfig.me

# Trace the route
traceroute 8.8.8.8
```

From the router:

```bash
# View ip rules
ip rule show
# Should show: 1000: from all fwmark 0x20000/0xff0000 lookup 220

# View routing table
ip route show table 220
# Should show: default via 10.0.0.1 dev wg0 metric 10
#              blackhole default metric 9999

# View nftables rules
nft list table inet pbr_tun
```

---

## 5. Policy Examples

### Route a Specific Device Through VPN

```uci
config policy
    option name 'Smart TV via VPN'
    option interface 'vpn_london'
    option src_addr '192.168.1.50'
```

### Route Only HTTPS Traffic Through VPN

```uci
config policy
    option name 'HTTPS via VPN'
    option interface 'vpn_tokyo'
    option src_addr '192.168.1.0/24'
    option dest_port '443'
    option proto 'tcp'
```

### Route Router's Own DNS Through VPN

```uci
config policy
    option name 'Router DNS via VPN'
    option interface 'vpn_tokyo'
    option src_addr 'local'
    option dest_port '53'
    option proto 'tcp udp'
```

### Route All DNS (LAN + Router) Through VPN

```uci
config policy
    option name 'All DNS via VPN'
    option interface 'vpn_tokyo'
    option dest_port '53'
    option proto 'tcp udp'
```

### Route All LAN Traffic Except One Device

```uci
config policy
    option name 'All except NAS'
    option interface 'vpn_tokyo'
    option src_addr '!192.168.1.100'
```

### Route a Range of IPs

```uci
config policy
    option name 'Guest devices'
    option interface 'vpn_london'
    option src_addr '192.168.1.100-192.168.1.200'
```

### Route LAN Traffic Only (Exclude Router)

```uci
config policy
    option name 'LAN only HTTPS'
    option interface 'vpn_london'
    option src_addr '!local'
    option dest_port '443'
    option proto 'tcp'
```

### Route Traffic to Specific Destinations

```uci
config policy
    option name 'Streaming services'
    option interface 'vpn_london'
    option dest_addr '198.51.100.0/24 203.0.113.0/24'
```

### Match Cgroup-Marked Traffic

```uci
config policy
    option name 'Cgroup apps via VPN'
    option interface 'vpn_london'
    option match_mark '0x00000001/0x0000000F'
    option src_addr '!local'
```

### Multiple Tunnels

```uci
# First unique interface → mark 0x00020000, table 220
config policy
    option name 'Work traffic'
    option interface 'vpn_work'
    option src_addr '192.168.1.10'

# Second unique interface → mark 0x00030000, table 221
config policy
    option name 'Personal traffic'
    option interface 'vpn_personal'
    option src_addr '192.168.1.20'
```

### Exclude Specific Ports

```uci
config policy
    option name 'All except SSH'
    option interface 'vpn_tokyo'
    option src_addr '192.168.1.0/24'
    option dest_port '!22'
    option proto 'tcp'
```

---

## 6. VPN Client Setup

### Why Fwmark Is Required

`pbr-tun` marks packets to route them through tunnels. Without special
handling, the VPN's own encapsulated packets would also be marked and
routed back into the tunnel — creating an infinite loop.

The solution: your VPN client must mark its encapsulated packets with a
fwmark that `pbr-tun` recognizes as "already handled." Any value with
non-zero bits within `mark_mask` (default: bits 16-23) works, as long as
it doesn't equal a tunnel's assigned mark.

The recommended value is `0x00010000` (mark slot 1, which is reserved for
this purpose).

### WireGuard

In `/etc/config/network`:

```uci
config interface 'vpn_tokyo'
    option proto 'wireguard'
    option private_key '...'
    option fwmark '0x00010000'
    # ... rest of WireGuard config ...
```

### OpenVPN

In `/etc/config/openvpn`:

```uci
config openvpn 'vpn_tokyo'
    option enabled '1'
    option mark '0x00010000'
    # ... rest of OpenVPN config ...
```

### Other VPN Clients

Any VPN client that supports `SO_MARK` socket option can be used. Set the
mark to `0x00010000` or any value where bits 16-23 are non-zero.

### Multiple VPN Clients

All VPN clients can share the same bypass mark (`0x00010000`). The lower
16 bits are outside `mark_mask` and can be used freely for other purposes
(SQM, QoS):

```
0x00010000  — Standard bypass mark
0x00010001  — Also works (lower bits ignored by pbr-tun)
0x00010086  — Also works
```

---

## 7. Safe Configuration Changes

### The Problem

When you change routing configuration on a remote router, a mistake can
make the router unreachable. You'd need physical access to fix it.

### The Solution: Commit-Confirm-Revert

`pbr-tun` includes a safety mechanism inspired by Juniper's
`commit confirmed`:

1. **Edit** your configuration
2. **Commit** with a timeout — changes are applied with an automatic revert timer
3. **Test** connectivity
4. **Confirm** if everything works — or wait for automatic revert

### Workflow

```bash
# Step 1: Edit the configuration
uci set pbr-tun.@policy[0].interface='vpn_new'
uci commit pbr-tun

# Step 2: Apply with a 60-second safety timer
/etc/init.d/pbr-tun commit 60

# Step 3: Test connectivity (you have 60 seconds)
ping 8.8.8.8
curl ifconfig.me

# Step 4a: If everything works, confirm
/etc/init.d/pbr-tun confirm

# Step 4b: If something is wrong, just wait — config auto-reverts in 60s
# Or manually revert immediately:
/etc/init.d/pbr-tun revert
```

### What Happens on Reboot?

If the router reboots during the confirmation window (before you confirm),
the configuration is automatically reverted on the next boot. This is
ensured by a persistent flag file on the overlay filesystem.

### Custom Timeout

```bash
# 30-second timer
/etc/init.d/pbr-tun commit 30

# 5-minute timer
/etc/init.d/pbr-tun commit 300

# Use the default from revert_delay option
/etc/init.d/pbr-tun commit
```

---

## 8. Service Management

### Starting and Stopping

```bash
/etc/init.d/pbr-tun start     # Start the service
/etc/init.d/pbr-tun stop      # Stop and clean up everything
/etc/init.d/pbr-tun restart   # Full restart (stop + start)
/etc/init.d/pbr-tun reload    # Reload config without full teardown
```

### Boot Management

```bash
/etc/init.d/pbr-tun enable    # Start automatically at boot
/etc/init.d/pbr-tun disable   # Don't start at boot
```

### Status

```bash
/etc/init.d/pbr-tun status
```

Example output:

```
Status:  ACTIVE
Since:   2026-02-10 14:30:00
Enforce: strict
IPv6:    no

Interfaces (2):
  vpn_tokyo        wg0      10.0.0.1         table 220  UP
  vpn_london       wg1      10.0.1.1         table 221  DOWN

Policies (3):
   1. LAN to Tokyo                   -> vpn_tokyo        [lan]
   2. Router DNS via Tokyo           -> vpn_tokyo        [local]
   3. All DNS via London             -> vpn_london       [all]

PENDING COMMIT: auto-revert in 45s
```

The scope column shows where the policy applies:
- `[lan]` — LAN traffic only (prerouting chain)
- `[local]` — Router traffic only (output chain)
- `[all]` — Both LAN and router traffic

### Reload vs Restart

- **`reload`**: Re-reads config and refreshes rules/routes. Faster, but
  requires the service to already be active.
- **`restart`**: Full stop (zero-residual cleanup) followed by start.
  Use when you want a clean slate.

---

## 9. Diagnostics & Monitoring

### View Logs

```bash
# All pbr-tun logs
logread -e pbr-tun

# Follow logs in real-time
logread -e pbr-tun -f

# Increase verbosity for debugging
uci set pbr-tun.globals.verbosity='3'
uci commit pbr-tun
/etc/init.d/pbr-tun reload
```

### View Active Rules

```bash
# IP rules (fwmark → routing table mapping)
ip rule show
# Example output:
# 1000: from all fwmark 0x20000/0xff0000 lookup 220
# 1001: from all fwmark 0x30000/0xff0000 lookup 221

# Routing table for a specific tunnel
ip route show table 220
# Example output:
# default via 10.0.0.1 dev wg0 metric 10
# blackhole default metric 9999

# nftables rules
nft list table inet pbr_tun
```

### Verify Traffic Flow

```bash
# Watch packets being marked (requires conntrack)
conntrack -E -p tcp --dport 443

# Check packet counters in nftables
nft list chain inet pbr_tun policy_prerouting

# Test from a specific source
ip route get 8.8.8.8 mark 0x00020000
```

---

## 10. Troubleshooting

### Service Won't Start

**Symptom:** `/etc/init.d/pbr-tun start` exits silently.

**Check:**
```bash
# Is it enabled?
uci get pbr-tun.globals.enabled
# Must be '1'

# Check logs for errors
logread -e pbr-tun

# Verify dependencies
which nft ip jsonfilter ubus
```

### Traffic Not Being Routed Through Tunnel

**Symptom:** Traffic from LAN clients still goes through WAN.

**Check:**
1. Is the tunnel interface up?
   ```bash
   /etc/init.d/pbr-tun status
   # Check that the interface shows "UP"
   ```

2. Is the policy matching correctly?
   ```bash
   nft list table inet pbr_tun
   # Look for your policy in the chain rules
   ```

3. Is the ip rule in place?
   ```bash
   ip rule show
   # Should see fwmark rules for your tunnel
   ```

4. Is the routing table correct?
   ```bash
   ip route show table 220
   # Should show a default route through the tunnel device
   ```

5. Did you set fwmark on your VPN client?
   ```bash
   # Check WireGuard
   wg show
   # fwmark should be set
   ```

### Routing Loop (No Internet)

**Symptom:** All traffic stops working after enabling pbr-tun.

**Cause:** VPN client is not marking its encapsulated packets.

**Fix:** Set fwmark on your VPN client:
```bash
# WireGuard
uci set network.vpn_tokyo.fwmark='0x00010000'
uci commit network
/etc/init.d/network reload
```

### Traffic Leaking to WAN When Tunnel Is Down

**Symptom:** Traffic goes through WAN instead of being blocked when the
tunnel is down.

**Check:**
```bash
# Is strict enforcement enabled?
uci get pbr-tun.globals.strict_enforcement
# Must be '1'

# Check for blackhole route
ip route show table 220
# Should show: blackhole default metric 9999
```

### Cannot Access Router (SSH/HTTP) After Enabling

**Symptom:** Cannot SSH or access LuCI on the router.

This should not happen — `pbr-tun` has built-in bypass rules for:
- All traffic destined to the router's own IPs (prerouting: `fib daddr type local`)
- SSH (port 22), DNS (port 53), HTTP (port 80), DHCP (ports 67/68) responses (output chain)

**If it does happen:**
1. Wait for commit-confirm-revert to auto-revert (if you used `commit`)
2. Reboot the router (reverts if rollback flag was set)
3. Access via serial console and run `/etc/init.d/pbr-tun stop`

### Hotplug Not Triggering Reload

**Symptom:** Tunnel comes up but traffic isn't routed through it.

**Check:**
```bash
# Is the interface in the managed list?
cat /var/run/pbr-tun.ifaces
# Should contain your interface name

# Check hotplug logs
logread -e pbr-tun | grep -i hotplug

# Manual reload
/etc/init.d/pbr-tun reload
```

### nft Validation Error

**Symptom:** Logs show "nft validation failed."

**Check:**
```bash
# View the generated nft file
cat /var/run/pbr-tun.nft

# Try validating manually
nft -c -f /var/run/pbr-tun.nft
```

Common causes:
- Invalid address format in policy
- Conflicting nft table from another package

---

## 11. Advanced Topics

### 11.1 Mark Space and Coexistence

`pbr-tun` uses bits 16-23 of the 32-bit fwmark by default (`mark_mask=0x00ff0000`).
This leaves bits 0-15 and 24-31 free for other subsystems:

```
Bit layout (32-bit fwmark):
  31  ...  24  23  ...  16  15  ...  8   7  ...  0
 [  unused   ] [ pbr-tun  ] [  available for SQM/QoS  ]
```

- **SQM/QoS**: Typically uses lower bits — no conflict with defaults
- **ConnTrack marks**: `pbr-tun` uses packet marks (`meta mark`), not conntrack marks (`ct mark`)
- **Other policy routing**: Adjust `mark_mask` and `mark_offset` to avoid overlap

### 11.2 Custom Mark Offset

If you have other subsystems using mark slots 2-4, increase `mark_offset`:

```uci
config globals 'globals'
    option mark_offset '5'
```

Now tunnel interfaces start from slot 5 (`0x00050000`), leaving slots 2-4
for other uses.

### 11.3 IPv6 Policy Routing

Enable IPv6 support:

```uci
config globals 'globals'
    option ipv6_enabled '1'

config policy
    option name 'IPv6 LAN to VPN'
    option interface 'vpn_tokyo'
    option src_addr 'fd00::/64'
```

When enabled:
- All ip rules and routes are mirrored with `ip -6`
- Address fields accept both IPv4 and IPv6 values
- A single policy can mix IPv4 and IPv6 addresses (they're split into separate nft rules)
- Cross-family mixing between `src_addr` and `dest_addr` is rejected (e.g., IPv4 src + IPv6 dest)

### 11.4 Routing Table Selection

The default `rt_table_offset=220` is chosen to avoid conflicts with common
table IDs. If you have conflicts:

```bash
# Check existing routing tables
ip rule show
cat /etc/iproute2/rt_tables

# Adjust offset if needed
uci set pbr-tun.globals.rt_table_offset='230'
uci commit pbr-tun
/etc/init.d/pbr-tun restart
```

Valid range: 1-252. Each tunnel uses one table ID, assigned sequentially.

### 11.5 How Strict Enforcement Works

When `strict_enforcement=1`, two layers protect against traffic leaks:

1. **Routing layer**: A `blackhole default metric 9999` route is always
   present in each tunnel's routing table. When the tunnel is up, the real
   route (`metric 10`) wins. When the tunnel goes down, the blackhole catches
   all traffic immediately — no timing gap.

2. **nftables layer**: A `reject` rule in the `strict_enforcement` chain
   sends ICMP unreachable to LAN clients when their traffic matches a down
   tunnel. This provides user-visible feedback.

### 11.6 Understanding the Generated nft Rules

View the generated rules:

```bash
nft list table inet pbr_tun
```

The table structure:
- `builtin_prerouting` / `builtin_output`: System bypass rules (loop prevention, local/broadcast/multicast skip, service port bypass)
- `policy_prerouting` / `policy_output`: Your policy rules
- `strict_enforcement`: Reject rules for down tunnels

Each policy rule uses bitwise mark operations to preserve other subsystems' marks:
```
meta mark set meta mark & 0xff00ffff | 0x00020000
```
This clears only the pbr-tun bits (16-23) and sets the tunnel's mark, leaving
all other bits untouched.

---

## 12. FAQ

### Q: Can I use pbr-tun with OpenVPN?

**A:** Yes. Any TUN-based VPN works. Just make sure to set the `mark` option
in your OpenVPN config to `0x00010000` for loop prevention.

### Q: Can I route traffic through multiple VPN tunnels simultaneously?

**A:** Yes. Define policies with different `interface` values. Each unique
interface gets its own mark and routing table automatically.

### Q: What happens if I don't set fwmark on my VPN client?

**A:** Traffic will loop — VPN packets will be re-routed into the tunnel
indefinitely. The VPN connection will fail. Always set fwmark.

### Q: Does pbr-tun survive a firewall restart?

**A:** Yes. A procd trigger watches for firewall config changes and
automatically reloads pbr-tun's nftables rules.

### Q: Does pbr-tun persist across reboots?

**A:** The service starts at boot if enabled (`/etc/init.d/pbr-tun enable`).
All runtime state (nft rules, ip rules, routes) is recreated on each start.
No stale state persists on tmpfs after reboot.

### Q: Can I use pbr-tun alongside other policy routing packages?

**A:** Yes, but be careful about mark and routing table conflicts. Adjust
`mark_mask`, `mark_offset`, and `rt_table_offset` to avoid overlap with
other packages.

### Q: How many tunnel interfaces can I use?

**A:** With the default `mark_mask=0x00ff0000` and `mark_offset=2`, you can
have up to 253 tunnel interfaces. The practical limit is also constrained by
routing table IDs (max 252 - `rt_table_offset`).

### Q: What's the performance impact?

**A:** Minimal. `pbr-tun` uses nftables (kernel-space packet processing) and
ip rules (kernel-space routing). There is no userspace packet processing.
The service itself is not a daemon — it configures the kernel and exits.

### Q: Can I disable strict enforcement for a specific tunnel?

**A:** Not currently. `strict_enforcement` is a global setting. It's planned
for a future release to support per-interface enforcement.

### Q: How do I completely remove pbr-tun?

**A:**
```bash
/etc/init.d/pbr-tun stop
/etc/init.d/pbr-tun disable
opkg remove pbr-tun
# Or manually:
rm -f /etc/init.d/pbr-tun /etc/hotplug.d/iface/70-pbr-tun
rm -rf /usr/share/pbr-tun
# Optionally remove config:
rm -f /etc/config/pbr-tun
```
