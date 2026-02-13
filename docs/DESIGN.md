# pbr-tun: Policy-Based Routing for TUN Interfaces — Design Document

> **Version**: 1.0.0
> **Date**: 2026-02-10
> **Status**: Release

---

## Table of Contents

1. [Overview](#1-overview)
2. [Goals](#2-goals)
3. [Architecture](#3-architecture)
4. [UCI Configuration Schema](#4-uci-configuration-schema)
5. [Mark Allocation & Loop Prevention](#5-mark-allocation--loop-prevention)
6. [nftables Integration](#6-nftables-integration)
7. [Routing & Strict Enforcement](#7-routing--strict-enforcement)
8. [Service Lifecycle](#8-service-lifecycle)
9. [Commit-Confirm-Revert Mechanism](#9-commit-confirm-revert-mechanism)
10. [Package File Layout](#10-package-file-layout)
11. [Error Handling & Logging](#11-error-handling--logging)
12. [Future Work](#12-future-work)

---

## 1. Overview

`pbr-tun` is a lightweight OpenWrt package that provides policy-based routing
for TUN/WireGuard tunnel interfaces. It routes **LAN traffic** and **the
router's own traffic** through specified tunnel interfaces based on
**IP address, port, and fwmark rules**.

Core safety mechanisms:

- **Mark-based loop prevention** — prevents VPN encapsulated traffic from being
  re-routed back into the tunnel.
- **Strict enforcement** — drops traffic when the target tunnel is down via
  dual-layer protection (routing blackhole + nftables reject).
- **Commit-Confirm-Revert** — automatically rolls back configuration changes if
  the operator does not confirm them within a timeout window, surviving reboots.
- **Zero residual guarantee** — when the service is stopped, **all** routing
  tables, ip rules, and nftables rules are completely removed.

---

## 2. Goals

| # | Goal |
|---|------|
| G1 | Route LAN traffic through TUN interfaces based on src/dest IP, port, fwmark |
| G2 | Route router-originated (OUTPUT chain) traffic through TUN interfaces |
| G3 | Prevent traffic loops by coordinating fwmarks with VPN client processes |
| G4 | Support multiple simultaneous TUN interfaces with independent marks and routing tables |
| G5 | Provide a Commit-Confirm-Revert safety mechanism for configuration changes |
| G6 | React to interface up/down events via hotplug, gated by service active state and managed interface list |
| G7 | Generate atomic nft file with fw4 reload survival via procd trigger |
| G8 | Clean integration with procd service management |
| G9 | Guarantee zero residual state when service is stopped |
| G10 | Built-in bypass rules — protect management access (SSH/HTTP) and non-routable traffic (broadcast, multicast, local) from policy routing |
| G11 | Validate address family consistency — prevent cross-family mixing between src_addr and dest_addr |

---

## 3. Architecture

### 3.1 Data Flow

LAN traffic is evaluated in **PREROUTING**; router-originated traffic in
**OUTPUT**. Chain placement is automatically determined by `src_addr`
(see [Section 4.2](#42-policy-section-config-policy)).

```
                           ┌──────────────┐
                           │  LAN Clients │
                           └──────┬───────┘
                                  │ (PREROUTING)
                                  ▼
                    ┌─────────────────────────────┐
                    │   nftables: pbr_tun table   │
                    │                             │
                    │  1. marked? → accept        │
                    │  2. bypass? → accept        │
                    │  3. match policy → set mark │
                    │  4. no match → accept       │
                    └─────────────┬───────────────┘
                                  │
                    ┌─────────────▼───────────────┐
                    │     ip rule (fwmark match)   │
                    │                              │
                    │  mark=0x00020000 → table 220 │
                    │  mark=0x00030000 → table 221 │
                    │  (no match)    → main table  │
                    └─────────────┬────────────────┘
                                  │
              ┌───────────────────┼───────────────────┐
              ▼                   ▼                    ▼
        ┌──────────┐      ┌────────────┐       ┌──────────┐
        │ tun0/wg0 │      │  tun1/wg1  │       │   WAN    │
        └──────────┘      └────────────┘       └──────────┘
```

VPN encapsulated traffic and unmatched traffic naturally fall through to
the kernel's **main** routing table (which contains the default WAN route),
so no dedicated WAN routing table or ip rule is needed.

Router-originated traffic follows the same logic via the **OUTPUT** chain.

### 3.2 Component Overview

```
┌─────────────────────────────────────────────────────────────────┐
│                           pbr-tun                               │
│                                                                 │
│  ┌──────────────┐  ┌───────────────┐  ┌──────────────────────┐ │
│  │  init script  │  │  hotplug      │  │  nft file            │ │
│  │  (procd)      │  │  script       │  │  generator           │ │
│  │  start/stop   │  │  ifup/ifdown  │  │  chains/sets/rules   │ │
│  │  commit       │  │  noclobber    │  │                      │ │
│  │  confirm      │  │  debounce     │  └──────────────────────┘ │
│  │  revert       │  │  iface filter │                           │
│  └──────────────┘  └───────────────┘  ┌──────────────────────┐ │
│                                        │  ip rule             │ │
│                     ┌───────────────┐  │  manager             │ │
│                     │  routing      │  └──────────────────────┘ │
│                     │  table mgr    │                           │
│                     └───────────────┘                           │
│                                                                 │
│  ┌──────────────────────────────────────────────────────────┐   │
│  │           Commit-Confirm-Revert Engine                    │   │
│  │  /usr/share/pbr-tun/backup.conf     (persistent backup)  │   │
│  │  /usr/share/pbr-tun/rollback.flag   (persistent flag)    │   │
│  │  /var/run/pbr-tun.revert.pid        (timer PID)          │   │
│  └──────────────────────────────────────────────────────────┘   │
└─────────────────────────────────────────────────────────────────┘
```

---

## 4. UCI Configuration Schema

Configuration file: `/etc/config/pbr-tun`

### 4.1 Global Section (`config globals 'globals'`)

| Option | Type | Default | Description |
|--------|------|---------|-------------|
| `enabled` | boolean | `0` | Master switch for the service |
| `verbosity` | integer | `2` | Log level: 0=silent, 1=errors+warnings, 2=info, 3=debug |
| `strict_enforcement` | boolean | `1` | Drop traffic when target tunnel is down |
| `ipv6_enabled` | boolean | `0` | Enable IPv6 policy routing support |
| `mark_mask` | hex | `0x00ff0000` | Firewall mark mask for all pbr-tun marks (bits 16-23) |
| `mark_offset` | integer | `2` | First mark slot assigned to tunnel interfaces (must be >= 2; slots 0-1 reserved) |
| `rt_table_offset` | integer | `220` | Starting routing table ID (range: 1-252) |
| `rule_priority` | integer | `1000` | Starting ip rule priority (incremented per interface) |
| `revert_delay` | integer | `60` | Commit-Confirm-Revert timeout in seconds (0=disabled) |

### 4.2 Policy Section (`config policy`)

Each policy defines a traffic matching rule and the target interface.

| Option | Type | Default | Description |
|--------|------|---------|-------------|
| `name` | string | *(required)* | Human-readable policy name |
| `enabled` | boolean | `1` | Enable/disable this policy |
| `interface` | string | *(required)* | Target tunnel interface name (e.g., `vpn_tokyo`). Device and gateway resolved via ubus at runtime |
| `match_mark` | string | | Packet mark match: `VALUE[/MASK]`. Supports `!` negation |
| `src_addr` | string | | Source filter: `local`, `!local`, IP/CIDR/Range, or empty. Determines chain placement (see below) |
| `dest_addr` | string | | Destination IPs/CIDRs/Ranges. Supports `!` negation |
| `src_port` | string | | Source ports/ranges. Supports `!` negation |
| `dest_port` | string | | Destination ports/ranges. Supports `!` negation |
| `proto` | string | `auto` | Protocol: `tcp`, `udp`, `tcp udp`, or `auto` (auto = tcp+udp when ports specified, otherwise protocol-agnostic) |

All matching fields support **negation** with the `!` prefix and
**space-separated lists** for multiple values. Address fields additionally
support **IP ranges** (e.g., `192.168.1.100-192.168.1.200`).

> **`match_mark` semantics**: Matches the packet's existing fwmark (set by
> cgroups, conntrack, or other subsystems). The optional `/MASK` specifies
> which bits to compare. Use marks **outside** the `mark_mask` bit range to
> avoid conflicts.

#### Chain Determination via `src_addr`

The nftables chain a policy is placed into is **automatically determined**
by `src_addr`. There is no separate `chain` option.

| `src_addr` | Prerouting | Output | Prerouting src filter |
|------------|:---:|:---:|----------------------|
| *(empty)* | ✓ | ✓ | *(none)* |
| `local` | — | ✓ | — |
| `!local` | ✓ | — | *(none)* |
| IP / CIDR / Range | ✓ | — | `saddr == ...` |
| `!`IP / CIDR / Range | ✓ | ✓ | `saddr != ...` |

Rule: **Positive values** (`local`, IP/CIDR/Range) narrow scope to **one chain**.
**Negated values** and **empty** expand scope. `!local` excludes the router,
yielding prerouting only. `!`IP/CIDR/Range excludes specific addresses but
still includes the router, yielding both chains.

> In the **output** chain, no `src_addr` filter is applied — the source is
> always the router itself.

#### Interface Auto-Discovery & Auto-Assignment

No `config interface` sections exist. At startup, the service scans enabled
policies, deduplicates `interface` values (preserving first-appearance order),
resolves device/gateway via ubus, and auto-assigns marks and routing tables:

| Interface (by order) | Mark | Routing Table |
|----------------------|------|---------------|
| 1st unique interface | `(mark_offset + 0) × mark_step` | `rt_table_offset + 0` |
| 2nd unique interface | `(mark_offset + 1) × mark_step` | `rt_table_offset + 1` |
| *n*-th interface | `(mark_offset + n - 1) × mark_step` | `rt_table_offset + (n-1)` |

Where `mark_step` is the lowest set bit of `mark_mask` (e.g., `0x00010000`
for the default mask `0x00ff0000`).

> **Mark slot 0** (`0x00000000`) = unmarked traffic (default routing).
> Slots `1` through `mark_offset - 1` are reserved (e.g. for VPN
> process bypass, see [Section 5.2](#52-loop-prevention)). Tunnel
> interfaces start from slot `mark_offset` (default `2`).

#### IPv6 Address Handling

When `ipv6_enabled=1`, address fields (`src_addr`, `dest_addr`) accept both
IPv4 and IPv6 values. The address family is auto-detected per value:

| Value | Detection | Family |
|-------|-----------|--------|
| `192.168.1.0/24` | Contains `.` | IPv4 |
| `fd00::/64` | Contains `:` | IPv6 |
| `192.168.1.100-192.168.1.200` | Contains `.` and `-` | IPv4 range |
| `fd00::100-fd00::200` | Contains `:` and `-` | IPv6 range |
| `::ffff:x.x.x.x` | IPv4-mapped IPv6 | IPv6 |
| `local` / `!local` | Keyword | Both families |
| *(empty)* | — | Both families |

A single policy can mix IPv4 and IPv6 addresses in a space-separated list.
The generator splits them into separate per-family nft sets and emits one
nft rule per address family. Policies without address filters (port-only,
mark-only) are family-agnostic and match both IPv4 and IPv6.

**Cross-family validation**: If `src_addr` contains only IPv4 addresses and
`dest_addr` contains only IPv6 addresses (or vice versa), the policy is
rejected at config load time to prevent nonsensical rules.

### 4.3 Example Configuration

```uci
# /etc/config/pbr-tun

config globals 'globals'
    option enabled '1'
    option verbosity '2'
    option strict_enforcement '1'
    option mark_mask '0x00ff0000'
    option mark_offset '2'
    option rt_table_offset '220'
    option rule_priority '1000'

# Interfaces are auto-discovered from policies:
#   vpn_tokyo  → mark 0x00020000, table 220 (1st unique)
#   vpn_london → mark 0x00030000, table 221 (2nd unique)

# --- src_addr=IP/CIDR → prerouting only ---

config policy
    option name 'LAN subnet to Tokyo'
    option interface 'vpn_tokyo'
    option src_addr '192.168.1.0/24'

# --- src_addr=local → output only ---

config policy
    option name 'Router DNS via Tokyo'
    option interface 'vpn_tokyo'
    option src_addr 'local'
    option dest_port '53'
    option proto 'tcp udp'

# --- src_addr=!local → prerouting only ---

config policy
    option name 'LAN-only HTTPS to London'
    option interface 'vpn_london'
    option src_addr '!local'
    option dest_port '443'
    option proto 'tcp'

# --- src_addr=IP range → prerouting only ---

config policy
    option name 'Guest range to London'
    option interface 'vpn_london'
    option src_addr '192.168.1.100-192.168.1.200'
    option dest_port '!22'
    option proto 'tcp'

# --- src_addr=!IP/CIDR → prerouting + output ---

config policy
    option name 'All except NAS to Tokyo'
    option interface 'vpn_tokyo'
    option src_addr '!192.168.1.100'
    option dest_port '80 443'
    option proto 'tcp'

# --- match_mark: match cgroup-marked traffic ---

config policy
    option name 'Cgroup marked to London'
    option interface 'vpn_london'
    option match_mark '0x00000001/0x0000000F'
    option src_addr '!local'

# --- src_addr=(empty) → prerouting + output ---

config policy
    option name 'All DNS via London'
    option interface 'vpn_london'
    option dest_port '53'
    option proto 'tcp udp'
```

**VPN Client-Side Configuration (user responsibility):**

VPN client processes must mark their own encapsulated traffic with any
fwmark value that has **non-zero bits within `mark_mask`** and does **not**
equal any tunnel's assigned mark. The simplest choice is any value in
mark slot 1 (bits 16-23 = `0x01`):

```
# WireGuard: option fwmark '0x00010000'   (in /etc/config/network)
# OpenVPN:   option mark '0x00010000'     (in /etc/config/openvpn)
```

> Values like `0x00010086` or `0x00010002` also work — the lower 16 bits
> are outside `mark_mask` and are ignored by pbr-tun, free for SQM/QoS use.

---

## 5. Mark Allocation & Loop Prevention

### 5.1 Mark Space Design

All marks managed by `pbr-tun` share a common **mask** (`mark_mask`,
default `0x00ff0000`). This reserves 8 bits (positions 16-23) for up to
**254 distinct mark values** within the masked region.

```
Bit layout (32-bit fwmark):

  31  ...  24  23  ...  16  15  ...  8   7  ...  0
 [  unused   ] [ pbr-tun  ] [  available for SQM/QoS  ]
               [ 8 bits   ]

Mark slot assignments (auto-assigned at startup, default mark_offset=2):
  slot 0                    →  Unmarked traffic (default routing)
  slot 1 .. mark_offset-1   →  Reserved (VPN bypass, other subsystems)
  slot mark_offset           →  1st unique interface from policies
  slot mark_offset+1         →  2nd unique interface from policies
  ...

Example with mark_mask=0x00ff0000, mark_offset=2:
  0x00000000  (slot 0)  →  Unmarked
  0x00010000  (slot 1)  →  Reserved for VPN bypass
  0x00020000  (slot 2)  →  1st tunnel interface
  0x00030000  (slot 3)  →  2nd tunnel interface

Example with mark_mask=0x00ff0000, mark_offset=5 (avoid conflict):
  0x00050000  (slot 5)  →  1st tunnel interface
  0x00060000  (slot 6)  →  2nd tunnel interface
```

| Concern | Mitigation |
|---------|------------|
| SQM/QoS marks | Default `mark_mask` uses upper bits (16-23); SQM typically uses lower bits |
| ConnTrack marks | pbr-tun operates on `meta mark` (packet mark), not `ct mark` |
| Mark overflow | Validated at startup: mark must not exceed `mark_mask` value |

### 5.2 Loop Prevention

VPN encapsulated traffic must exit via WAN, not re-enter the tunnel.
Loop prevention relies on two mechanisms working together:

1. **VPN process self-marks** its outgoing encapsulated packets with a
   fwmark that has non-zero bits within `mark_mask` (e.g., `0x00010000`).
   WireGuard `fwmark`, OpenVPN `mark`, or `SO_MARK` can be used.
2. **pbr-tun skip rule**: first rule in every hook chain — if the packet
   already carries any mark within `mark_mask`, accept immediately:
   `meta mark & mark_mask != 0 → accept`.

After being accepted by nftables without modification, the VPN packet
enters ip rule evaluation. Since its mark (e.g., `0x00010000`) does not
match any tunnel's ip rule (tunnels use `0x00020000`, `0x00030000`, ...),
it falls through to the kernel's **main** routing table, which contains
the default WAN route. No dedicated WAN routing table is needed.

### 5.3 Flow Example

```
Scenario: vpn_tokyo → mark=0x00020000, table=220
          vpn_london → mark=0x00030000, table=221

LAN packet (192.168.1.50 → 8.8.8.8:443):
  1. PREROUTING → mark & mark_mask == 0 (unmarked) → match policy → set 0x00020000
  2. ip rule → fwmark 0x00020000 → table 220 → tun0 → enters tunnel

VPN encapsulated packet (router → vpn-server:1194):
  1. OpenVPN sets SO_MARK = 0x00010000
  2. OUTPUT → mark & mark_mask != 0 → accept (skip, not re-marked)
  3. ip rule → 0x00010000 ≠ 0x00020000, ≠ 0x00030000 → no match
  4. Falls through to main table → exits via WAN ✓ No loop

Router DNS query (router → 8.8.8.8:53):
  1. OUTPUT → mark & mark_mask == 0 (unmarked)
  2. Match "Router DNS via Tokyo" → set 0x00020000
  3. ip rule → table 220 → exits via tun0
```

---

## 6. nftables Integration

### 6.1 Approach

`pbr-tun` generates a single atomic nft file on **tmpfs** and loads it
directly via `nft -f`. The file is **not** installed into fw4's
`ruleset-post/` directory, ensuring no persistent artifacts remain after
reboot or unexpected power loss.

| Path | Purpose |
|------|---------|
| `/var/run/pbr-tun.nft` | Generated nft file on tmpfs (validated then loaded directly) |

> **Why tmpfs instead of `ruleset-post/`?** A persistent nft file in
> `ruleset-post/` survives unexpected power loss. On next boot, fw4
> (START ~19) loads the stale file before pbr-tun (START=99) has created
> ip rules and routing tables — causing traffic to be marked with no
> corresponding routes (policy bypass / privacy leak). A corrupt partial
> write could even prevent fw4 from starting entirely. Using tmpfs
> eliminates this class of problems: after any reboot, tmpfs is empty
> and fw4 loads nothing.

### 6.2 Generated nftables Structure

**Naming convention** — All nft objects live inside `table inet pbr_tun`.
Chain and set names omit the `pbr_tun_` prefix since the table already
provides the namespace:

| Object | Naming pattern | Example |
|--------|---------------|---------|
| Builtin hook chain | `builtin_<hookpoint>` | `builtin_prerouting`, `builtin_output` |
| Policy chain | `policy_<hookpoint>` | `policy_prerouting`, `policy_output` |
| Enforcement chain | `strict_enforcement` | — |
| Address set (IPv4) | `<iface>_p<N>_v4_<field>[_neg]` | `vpn_tokyo_p0_v4_src`, `vpn_tokyo_p4_v4_src_neg` |
| Address set (IPv6) | `<iface>_p<N>_v6_<field>[_neg]` | `vpn_tokyo_p1_v6_src` |

> **Set naming**: `<N>` in `_p<N>_` is the global policy index (0-based),
> allowing multiple policies targeting the same interface to maintain
> independent address sets without collision.

Policy chain placement is determined by `src_addr`
(see [Section 4.2](#42-policy-section-config-policy)).

```nft
# /var/run/pbr-tun.nft
# Auto-generated by pbr-tun — do not edit manually.

table inet pbr_tun {

    # ═══════════════════════════════════════════
    #  Section 1: Named Sets (per-policy)
    # ═══════════════════════════════════════════

    # --- vpn_tokyo ---
    # Set names include policy index (p<N>) to allow per-policy address sets

    set vpn_tokyo_p0_v4_src {
        type ipv4_addr
        flags interval
        auto-merge
        elements = { 192.168.1.0/24 }
    }

    set vpn_tokyo_p4_v4_src_neg {
        type ipv4_addr
        flags interval
        auto-merge
        elements = { 192.168.1.100 }
    }

    # (IPv6 sets only if ipv6_enabled=1)
    set vpn_tokyo_p0_v6_src {
        type ipv6_addr
        flags interval
        auto-merge
        elements = { fd00::/64 }
    }

    # ═══════════════════════════════════════════
    #  Section 2: Builtin Hook Chains (system bypass logic)
    # ═══════════════════════════════════════════

    chain builtin_prerouting {
        type filter hook prerouting priority mangle - 1; policy accept;

        # Skip already-marked traffic (loop prevention, Section 5.2)
        meta mark & 0x00ff0000 != 0 accept

        # Skip non-routable: local (covers SSH/HTTP/DNS to router),
        # broadcast (DHCP, ARP), multicast (mDNS, IGMP, SSDP)
        fib daddr type { local, broadcast, multicast } accept

        jump policy_prerouting
    }

    chain builtin_output {
        type route hook output priority mangle - 1; policy accept;

        # Skip already-marked traffic (loop prevention, Section 5.2)
        meta mark & 0x00ff0000 != 0 accept

        # Skip broadcast/multicast output (mDNS, IGMP, DHCPv6)
        fib daddr type { broadcast, multicast } accept

        # Skip local service responses — without this, reply packets
        # from sshd/uhttpd/dnsmasq would be re-routed through tunnel
        tcp sport { 22, 53, 80 } accept
        udp sport { 53, 67, 68 } accept

        jump policy_output
    }

    # ═══════════════════════════════════════════
    #  Section 3: Policy Chains (policy-based routing rules)
    # ═══════════════════════════════════════════

    chain policy_prerouting {
        # Guard: return immediately if already marked (re-entrant safety)
        meta mark & 0x00ff0000 != 0 return

        # "LAN subnet to Tokyo" (src_addr=192.168.1.0/24)
        ip saddr @vpn_tokyo_p0_v4_src \
            meta mark set meta mark & 0xff00ffff | 0x00020000 accept

        # "LAN-only HTTPS to London" (src_addr=!local, dest_port=443)
        tcp dport 443 \
            meta mark set meta mark & 0xff00ffff | 0x00030000 accept

        # "Guest range to London" (src_addr=range, dest_port=!22)
        ip saddr 192.168.1.100-192.168.1.200 tcp dport != 22 \
            meta mark set meta mark & 0xff00ffff | 0x00030000 accept

        # "All except NAS to Tokyo" (src_addr=!IP → both chains)
        ip saddr != @vpn_tokyo_p4_v4_src_neg tcp dport { 80, 443 } \
            meta mark set meta mark & 0xff00ffff | 0x00020000 accept

        # "Cgroup marked to London" (match_mark, src_addr=!local)
        meta mark & 0x0000000f == 0x00000001 \
            meta mark set meta mark & 0xff00ffff | 0x00030000 accept

        # "All DNS via London" (src_addr=empty → both chains)
        meta l4proto { tcp, udp } th dport 53 \
            meta mark set meta mark & 0xff00ffff | 0x00030000 accept
    }

    chain policy_output {
        # Guard: return immediately if already marked (re-entrant safety)
        meta mark & 0x00ff0000 != 0 return

        # "Router DNS via Tokyo" (src_addr=local)
        meta l4proto { tcp, udp } th dport 53 \
            meta mark set meta mark & 0xff00ffff | 0x00020000 accept

        # "All except NAS to Tokyo" (both chains, no src filter)
        tcp dport { 80, 443 } \
            meta mark set meta mark & 0xff00ffff | 0x00020000 accept

        # "All DNS via London" (both chains)
        meta l4proto { tcp, udp } th dport 53 \
            meta mark set meta mark & 0xff00ffff | 0x00030000 accept
    }

    # ═══════════════════════════════════════════
    #  Section 4: Strict Enforcement (Section 7.3)
    # ═══════════════════════════════════════════

    # Reject rules are dynamically added for each DOWN tunnel.
    # Only hooks forward — output is protected by the routing-layer
    # blackhole (see Section 7.3).
    chain strict_enforcement {
        type filter hook forward priority filter + 1; policy accept;

        # Example: if vpn_london (wg1) is down:
        # meta mark & 0x00ff0000 == 0x00030000 reject
    }
}
```

> **Policy chain guard rule**: Each policy chain begins with
> `meta mark & mark_mask != 0 return`. This provides re-entrant safety —
> if a packet somehow enters the policy chain already marked, it is
> immediately returned without further processing.

> **Prerouting bypass design**: `fib daddr type local` skips all traffic
> destined for the router's own addresses. This is simpler and more correct
> than port-specific bypass — the `local` routing table (priority 0) always
> delivers such traffic regardless of fwmark rules, so marking it would be
> wasteful.

> **Output service bypass**: Unlike prerouting, the output chain cannot
> use `fib daddr type local` — the destination is a remote client, not the
> router itself. The sport-based bypass protects response traffic from
> critical router services: SSH (22), DNS (53), HTTP (80), and DHCP (67/68).

> **Bitwise mark preservation**: The mark action uses
> `meta mark set meta mark & ~mask | target` instead of
> `meta mark set target`. This preserves bits **outside** `mark_mask`
> (e.g., lower 16 bits used by SQM/QoS or cgroup marks), ensuring
> pbr-tun only modifies its own bit range.

### 6.3 Generation & Loading

1. Write complete nft file to `/var/run/pbr-tun.nft`
2. Delete existing table: `nft delete table inet pbr_tun` (ignore errors)
3. Validate: `nft -c -f /var/run/pbr-tun.nft`
4. Load: `nft -f /var/run/pbr-tun.nft`

> The explicit delete-before-load ensures no stale chains or sets remain
> from a previous session, even if the table structure has changed.

---

## 7. Routing & Strict Enforcement

### 7.1 Table Allocation

| Resource | Strategy |
|----------|----------|
| 1st unique interface | `rt_table_offset + 0` (default: 220) |
| *n*-th unique interface | `rt_table_offset + (n-1)` |
| Max tunnel interfaces | `252 - rt_table_offset` (default: 32) |

On startup, the service validates that all auto-assigned table IDs fall
within the valid range [1, 252] and that marks do not exceed `mark_mask`.

### 7.2 Per-Interface Setup

For each unique interface discovered from policies, the service resolves
device/gateway via ubus (preferring `l3_device` over `device`), then creates:

```bash
# Example: vpn_tokyo → mark=0x00020000, table=220, device=tun0, gw=10.8.0.1

# 1. Record table ID in tmpfs tracking file (/var/run/pbr-tun.tables)

# 2. Persistent blackhole fallback (always present when strict_enforcement=1)
#    Uses 'replace' to be idempotent across reloads
ip -4 route replace blackhole default table 220 metric 9999

# 3. Default route through tunnel (only added when interface is UP)
#    With gateway:
ip -4 route replace default via 10.8.0.1 dev tun0 table 220 metric 10
#    Without gateway (point-to-point, e.g. WireGuard):
ip -4 route replace default dev tun0 scope global table 220 metric 10

# 4. IP rule: fwmark → routing table (priority incremented per interface)
ip -4 rule add fwmark 0x00020000/0x00ff0000 lookup 220 priority 1000
```

> **Device-only routes**: When no gateway is available (common with
> WireGuard), `scope global` is explicitly set. Without this, the kernel
> defaults to `scope link`, causing the FIB lookup to skip the route for
> forwarded traffic (`flowi4_scope=0 < scope_link=253`), letting the
> blackhole win even when the tunnel is up.

When `ipv6_enabled=1`, all ip rules and routes are mirrored with `ip -6`.
IPv4 and IPv6 share the same fwmark values, routing table IDs, and ip rule
priorities. If a tunnel has no IPv6 gateway, IPv6 routes are skipped for
that interface.

### 7.3 Strict Enforcement

When `strict_enforcement=1`, two layers prevent traffic from leaking to
WAN when a tunnel is down:

**Routing layer (primary)** — A persistent blackhole route (`metric 9999`)
is added to every tunnel routing table at startup. It coexists with the
real tunnel route (`metric 10`). When the tunnel device is destroyed (e.g.,
OpenVPN tun teardown), the kernel auto-purges the device-bound route, but
the blackhole persists — **no timing gap**, no fallthrough to WAN. For
router-originated traffic, the blackhole returns `EHOSTUNREACH` to the
local socket.

**nftables layer (defense-in-depth, forward only)** — The
`strict_enforcement` chain adds a reject rule for each down tunnel's mark,
providing ICMP feedback to LAN clients. Router-originated traffic does not
need a separate nft hook — the blackhole route is functionally equivalent.

| Tunnel state | Routing table content | nft reject rule |
|-------------|----------------------|-----------------|
| UP | `default via gw dev tun metric 10` + `blackhole default metric 9999` | *(none)* |
| DOWN | `blackhole default metric 9999` | `meta mark & mark_mask == mark reject` |

When `strict_enforcement=0`: no blackhole fallback is added. If the tunnel
goes down and its route is purged, traffic falls through to the main
routing table (WAN).

### 7.4 Cleanup

```bash
# Per managed interface (discovered from /var/run/pbr-tun.tables):
# Remove ALL ip rules for this table (loop handles duplicates)
while ip -4 rule del lookup $rt_table 2>/dev/null; do :; done
while ip -6 rule del lookup $rt_table 2>/dev/null; do :; done

ip -4 route flush table $rt_table
ip -6 route flush table $rt_table

# Tracking file:
rm -f /var/run/pbr-tun.tables
```

---

## 8. Service Lifecycle

### 8.1 Procd Integration

File: `/etc/init.d/pbr-tun`

The init script follows the standard OpenWrt procd pattern. It sets up
routing infrastructure (nft rules, ip rules, routing tables) and exits —
**no persistent daemon**.

Since there is no long-running process, procd cannot track the service
via its instance mechanism. A **state file** (`/var/run/pbr-tun.state`)
on tmpfs is used to track whether the service is active. The `service_running()`
function checks this file to report status to procd.

```shell
#!/bin/sh /etc/rc.common

USE_PROCD=1
START=99
STOP=01

ACTIVE_STATE="/var/run/pbr-tun.state"

extra_command "commit"  "Apply config with revert timer (usage: commit [seconds])"
extra_command "confirm" "Confirm the current configuration"
extra_command "revert"  "Revert to last confirmed configuration"
```

### 8.2 Service Actions

| Action | Type | Description |
|--------|------|-------------|
| `start` | `start_service()` | Clean stale state → load config → check revert flag → generate nft → setup routes → write state file |
| `stop` | `stop_service()` | Cancel revert timer → remove **all** nft rules, ip rules, routing tables → remove state file (zero residual) |
| `restart` | procd built-in | stop + start |
| `reload` | `reload_service()` | Re-read config → regenerate nft + refresh routes (no full teardown) |
| `commit` | `extra_command` | Apply config with revert timer (see Section 9) |
| `confirm` | `extra_command` | Cancel revert timer, save config as confirmed |
| `revert` | `extra_command` | Restore confirmed config and restart |
| `status` | `status_service()` | Display current state: interfaces, marks, routes, policies, pending commit |
| `enabled` | procd built-in | Check/set boot-time enable |

### 8.3 Start Sequence

```
start_service():
    1. Clean stale state: nft delete table inet pbr_tun; rm -f state/nft/tracking files
    2. Load globals from UCI config
    3. Check enabled=1, else exit
    4. Check rollback.flag → revert if exists, then reload globals
    5. Re-check enabled=1 (config may have changed after revert)
    6. Run _apply_config pipeline:
       a. Check required binaries (nft, ip, jsonfilter, ubus)
       b. Scan enabled policies → deduplicate interfaces → auto-assign marks/tables
       c. Validate config (rt_table range, mark overflow)
       d. Resolve interfaces via ubus (l3_device, device, gateway, status)
       e. Per interface: routing table + ip rule + blackhole (if strict) + route (if UP)
       f. Generate, validate, and load nft file
       g. Write managed interface list to tmpfs
       h. Auto-save config as known-good backup (unless commit pending)
    7. Write state file with timestamp
```

> **Step 1 is unconditional** (runs even before the enabled check). This
> cleans up any stale nft table and state file from a prior session.

### 8.4 Stop Sequence

Must guarantee **zero residual state**:

```
stop_service():
    1. Load globals (best-effort, for logging)
    2. Cancel revert timer (if running)
    3. Delete nft table and tmpfs nft file
    4. Per interface: remove all ip rules, flush routing table
    5. Remove tmpfs tracking file (/var/run/pbr-tun.tables)
    6. Remove state file, lock file, managed ifaces file
```

### 8.5 Reload Sequence

```
reload_service() → _do_reload():
    1. Check state file exists (skip if not active)
    2. Clean nft table, ip rules, routing tables, tracking file
    3. Reload globals from UCI config
    4. Check enabled=1 (if disabled, perform full state cleanup)
    5. Run _apply_config pipeline (same as start step 6)
```

### 8.6 Hotplug

File: `/etc/hotplug.d/iface/70-pbr-tun`

The hotplug script reacts to `ifup`/`ifdown` events with the following
gate checks:

1. **Service active** — state file must exist (`/var/run/pbr-tun.state`)
2. **Managed interface** — the triggering interface must be in the managed
   list (`/var/run/pbr-tun.ifaces`); unrelated interfaces are ignored
3. **Debounce** — uses `noclobber` (`set -C`) flag file to coalesce rapid
   events; only the first event in a burst triggers a reload, subsequent
   events are silently merged

```shell
#!/bin/sh
# /etc/hotplug.d/iface/70-pbr-tun

[ -f /var/run/pbr-tun.state ] || exit 0

case "$ACTION" in
    ifup|ifdown) ;;
    *) exit 0 ;;
esac

# Skip unmanaged interfaces
MANAGED_IFACES="/var/run/pbr-tun.ifaces"
if [ -f "$MANAGED_IFACES" ]; then
    case " $(cat "$MANAGED_IFACES") " in
        *" $INTERFACE "*) ;;
        *) exit 0 ;;
    esac
fi

DEBOUNCE_FLAG="/var/run/pbr-tun.hotplug.pending"
DEBOUNCE_SECONDS=2

# Atomic test-and-create via noclobber; losers exit (merged into winner's reload)
if ( set -C; echo "$$" > "$DEBOUNCE_FLAG" ) 2>/dev/null; then
    logger -t pbr-tun -p info \
        "Hotplug: $ACTION on $INTERFACE ($DEVICE); debouncing ${DEBOUNCE_SECONDS}s"
    sleep "$DEBOUNCE_SECONDS"
    rm -f "$DEBOUNCE_FLAG"
    /etc/init.d/pbr-tun reload
else
    logger -t pbr-tun -p debug \
        "Hotplug: $ACTION on $INTERFACE ($DEVICE); merged into pending reload"
fi
```

On `ifup`, `reload_service()` adds the real tunnel route (the blackhole
fallback already exists). On `ifdown` with `strict_enforcement`, the
kernel auto-purges the device-bound route and the **blackhole catches
traffic immediately** — the nft reject rule is added on the subsequent
reload as defense-in-depth.

### 8.7 Procd Triggers

```shell
service_triggers() {
    procd_add_reload_trigger "pbr-tun"
    procd_add_reload_trigger "firewall"
}
```

- **`pbr-tun` trigger**: reload when UCI config changes.
- **`firewall` trigger**: reload when fw4 restarts (fw4 reload flushes
  all nft tables including pbr-tun's).

---

## 9. Commit-Confirm-Revert Mechanism

### 9.1 Purpose

Network configuration changes can render a router unreachable. This mechanism
automatically reverts if the operator does not confirm within a timeout,
surviving reboots via persistent flag files.

### 9.2 State Machine

```
                                ┌─────────────┐
              ┌────────────────►│  CONFIRMED   │◄──────────────────┐
              │                 └──────┬───────┘                    │
              │                  commit (edit + apply)              │
              │                        ▼                            │
              │                 ┌──────────────┐                    │
          "confirm"             │   PENDING    │              timeout /
          command               │ Timer active │              reboot
              │                 │ Flag on disk │                    │
              │                 └──────┬───────┘                    │
              │              ┌─────────┴─────────┐                  │
              │              ▼                   ▼                  │
              │     ┌──────────────┐    ┌──────────────┐           │
              └─────│  CONFIRM     │    │  REVERT      │───────────┘
                    └──────────────┘    └──────────────┘
```

### 9.3 Files

| File | Storage | Purpose |
|------|---------|---------|
| `/etc/config/pbr-tun` | persistent | Active UCI configuration |
| `/usr/share/pbr-tun/backup.conf` | overlay | Last confirmed (known-good) backup |
| `/usr/share/pbr-tun/rollback.flag` | overlay | Flag: unconfirmed change exists |
| `/var/run/pbr-tun.revert.pid` | tmpfs | PID of the background revert timer |

> **Why persistent flag?** If the router reboots during the confirmation window,
> the tmpfs timer is lost. The persistent flag ensures `start_service()` knows
> to revert on next boot.

### 9.4 Workflows

**Commit** (`/etc/init.d/pbr-tun commit [timeout_seconds]`):

1. Acquire service lock
2. Load globals; determine timeout (argument or `revert_delay`)
3. If timeout=0: apply without timer and return
4. Verify backup.conf exists (must have been created by a prior start/reload)
5. Cancel any existing revert timer
6. Write rollback flag: `echo "$(date +%s) $timeout" > rollback.flag`
7. Apply: start or reload service (depending on current state)
8. Start background timer: `( sleep $timeout && _do_revert ) &`
9. Save timer PID; log warning with countdown

**Confirm** (`/etc/init.d/pbr-tun confirm`):

1. Acquire service lock
2. Check `rollback.flag` exists; exit if not ("Nothing to confirm")
3. Kill revert timer (validates PID via `/proc/$pid/comm` before killing)
4. Copy current config to `backup.conf`
5. Remove rollback flag

**Revert** (automatic on timeout/reboot, or `/etc/init.d/pbr-tun revert`):

1. Acquire service lock (manual) or run directly (automatic)
2. Cancel revert timer
3. Copy `backup.conf` → `/etc/config/pbr-tun`
4. Remove rollback flag and timer PID file
5. Restart service

**Boot-time safety:** `start_service()` checks `rollback.flag` **first**.
If present, restores from `backup.conf` before proceeding. If no backup
exists but flag is present, the flag is cleared and startup continues
with current config.

### 9.5 Edge Cases

| Scenario | Behavior |
|----------|----------|
| Commit while another commit is pending | Kill existing timer, start new one |
| Confirm with no pending commit | Print "Nothing to confirm" and exit |
| Revert with no confirmed backup | Log error, keep current config |
| Power loss after flag written | Reverts on next boot |
| Service not started before commit | Commit requires existing backup; log error and abort |
| PID reuse after reboot | Timer kill validates `/proc/$pid/comm` matches shell/sleep |

---

## 10. Package File Layout

```
pbr-tun/
├── Makefile              # OpenWrt package definition + local build entry
├── package.mk            # Local development build system
├── rules.mk              # Local development build rules
├── docs/
│   ├── DESIGN.md         # This document
│   └── USER-GUIDE.md     # User manual
├── root/
│   ├── etc/
│   │   ├── config/
│   │   │   └── pbr-tun          # Default UCI configuration
│   │   ├── hotplug.d/
│   │   │   └── iface/
│   │   │       └── 70-pbr-tun   # Interface hotplug handler
│   │   └── init.d/
│   │       └── pbr-tun          # Procd service script
│   └── usr/
│       └── share/
│           └── pbr-tun/
│               └── .gitkeep     # Persistent storage directory
└── README.md
```

**Runtime files** (tmpfs — automatically cleaned on reboot):

| Path | Purpose |
|------|---------|
| `/var/run/pbr-tun.state` | Service active indicator (contains start timestamp) |
| `/var/run/pbr-tun.nft` | Generated nft file |
| `/var/run/pbr-tun.tables` | Managed routing table IDs and names (cleanup source) |
| `/var/run/pbr-tun.ifaces` | Managed interface names (hotplug filter source) |
| `/var/run/pbr-tun.revert.pid` | Revert timer PID |
| `/var/run/pbr-tun.lock` | Service operation lock |
| `/var/run/pbr-tun.hotplug.pending` | Hotplug debounce flag (noclobber) |

**Persistent files** (overlay):

| Path | Purpose |
|------|---------|
| `/usr/share/pbr-tun/backup.conf` | Confirmed config backup |
| `/usr/share/pbr-tun/rollback.flag` | Revert-pending flag (timestamp + timeout) |

---

## 11. Error Handling & Logging

All log messages use `logger -t pbr-tun` with syslog priorities:
`err` (fatal), `warn` (degraded), `info` (normal), `debug` (verbosity ≥ 3).

| Check | Stage | Action on Failure |
|-------|-------|-------------------|
| `nft` / `ip` / `jsonfilter` / `ubus` binary exists | start | Abort with error |
| `mark_mask` is valid non-zero hex | config load | Abort with error |
| `mark_offset` >= 2 | config load | Abort with error |
| rt_table IDs in range [1, 252] | interface discovery | Abort with error |
| Mark does not exceed `mark_mask` | interface discovery | Abort with error |
| Valid `proto` value | policy parse | Skip policy with warning |
| Valid `src_port` / `dest_port` syntax | policy parse | Skip policy with warning |
| Valid `src_addr` / `dest_addr` (no shell metacharacters) | policy parse | Skip policy with warning |
| Address family consistency (src vs dest) | policy parse | Skip policy with warning |
| Valid `match_mark` syntax | policy parse | Skip policy with warning |
| Policy has `interface` field | policy parse | Skip policy with warning |
| Interface resolvable via ubus | resolve | Warn (may appear via hotplug later) |
| nft file validation (`nft -c -f`) | apply | Abort, do not load |

```shell
# Defensive coding pattern:
_check_binaries() {
    local bin
    for bin in nft ip jsonfilter ubus; do
        command -v "$bin" >/dev/null 2>&1 || {
            log_msg err "Required binary '$bin' not found"
            return 1
        }
    done
    return 0
}
```

---

## 12. Future Work

| Item | Priority | Description |
|------|----------|-------------|
| Health check / probe | Medium | Periodic connectivity probe through each tunnel; auto-failover |
| IPv6 full support | Medium | Full testing and validation of IPv6 policy routing |
| LuCI web interface | Medium | LuCI 2.0 (JS) view for configuration management |
| UCI validation schema | Low | Formal UCI validation rules |

---

## Appendix A: CLI Quick Reference

```bash
# Enable and start the service
uci set pbr-tun.globals.enabled='1'
uci commit pbr-tun
/etc/init.d/pbr-tun start

# Enable at boot
/etc/init.d/pbr-tun enable

# Apply config changes with 1-minute safety timer
/etc/init.d/pbr-tun commit 60

# Confirm the changes (after verifying connectivity)
/etc/init.d/pbr-tun confirm

# Manually revert to last confirmed config
/etc/init.d/pbr-tun revert

# Check service status
/etc/init.d/pbr-tun status

# Reload after config changes (without safety timer)
/etc/init.d/pbr-tun reload

# View active routing rules
ip rule show
ip route show table 220

# View nftables rules
nft list table inet pbr_tun

# View logs
logread -e pbr-tun
```
