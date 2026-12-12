# Phase 3 Reference — Mac Standalone Isolated Sidecar (`127.0.0.1:17898`)

Run a completely independent Mihomo instance dedicated **exclusively** to Claude clients. This guarantees:
- **Zero edits** to the user's main Clash Verge, Surge, Mihomo, macOS system proxy (`scutil --proxy`), or TUN.
- Claude's egress IP never changes even when the user switches daily proxy apps or nodes.
- Codex, Antigravity, daily browsers, and domestic apps never disconnect.

---

## Step 3.1 — Locate Mihomo Binary

Reuse an existing Mihomo binary if present (e.g., `/Applications/Clash Verge.app/Contents/MacOS/verge-mihomo`, or `brew install mihomo` → `/opt/homebrew/bin/mihomo`).

Confirm port `17898` is free (`lsof -nP -iTCP:17898 -sTCP:LISTEN`). Avoid colliding with common local proxy ports (e.g., `7890`, `7897`, `1080`, `10808`) or any existing local relay ports.

---

## Step 3.2 — Optional: Benchmark Backup TCP Relays (Sequentially!)

If the user has an existing Clash/Mihomo subscription with verified TCP/WS nodes (`vless/ws` or `trojan/ws`, `skip-cert-verify != true`, `tls: true`) and wants automatic failover if direct routing to `<INGRESS_IP>:22` fluctuates:
1. **Always test relay candidates sequentially (one at a time, NOT 8+ in parallel)** — bursting simultaneous SSH connections trips `sshd MaxStartups` and causes false failures.
2. Measure both **cold** and **warm** latency via an ephemeral temporary Mihomo process with `dialer-proxy: <RELAY_NAME>` chaining to SSH `<INGRESS_IP>:22`.
3. Pick **1–2 geographically diverse working relays** (e.g., one nearby Asia relay + one US/other-region relay) and force `udp: false` on each relay copy.
4. Note: Because the inner hop is SSH (`clash-egress`), airport TLS SNI sniffing does **not** break SSH chaining (unlike VLESS+Reality). Still verify every selected backup relay actually returns `<EGRESS_IP>`!

---

## Step 3.3 — Write `~/.config/claude-egress/config.yaml` (`chmod 600`)

Key design rules:
- **No `tun:`**, **no `mixed-port`**, **no `allow-lan`**.
- **TUN-Bypass Hardening (CRITICAL if the host runs any TUN-mode proxy app!)**:
  - When a daily proxy client (Clash Verge, Surge, Mihomo, etc.) runs in **TUN mode (`utun*`)**, it captures all non-loopback outbound sockets and hijacks system DNS into `198.18.0.x` Fake-IPs. If that daily TUN stalls after Mac sleep/wake or blocks port `22`, an unbound `17898` sidecar gets dragged down with it (`ERR_CONNECTION_CLOSED` / `SYN_SENT` via `172.19.x.x -> 198.18.x.x`).
  - Detect the host's active physical interface (`PHYS_IF=$(route -n get default | awk '/interface:/{print $2; exit}')`, typically `en0` on MacBook Wi-Fi).
  - Add `interface-name: <PHYS_IF>` **on each direct-dialing outbound proxy** (`residential-direct` and any `relay-backup-*` hops — NOT globally, so `127.0.0.1` loopback stays unaffected, and NOT on `dialer-proxy` chained hops).
  - Add a minimal direct `dns:` block (`enhanced-mode: redir-host`, `ipv6: false`) whose resolvers append `#<PHYS_IF>` (e.g., `223.5.5.5#en0`, `119.29.29.29#en0`) so backup relay domains resolve to real IPs directly over `<PHYS_IF>` instead of the host TUN's `198.18.0.x` Fake-IP pool. (Client traffic sent via HTTP `CONNECT` still forwards hostnames directly over SSH to the VPS for clean remote resolution.)
- `ipv6: false` (matches the IPv4-only server `nftables` lock).
- `external-controller-unix` bound to a private local socket (no extra TCP port).
- `proxy-groups` contains **only** the `fallback` group of VPS SSH paths (`[Direct, Backup1, Backup2]`), with `disable-udp: true` and **NO `DIRECT` or ordinary-node fallback**.
- First rule: `NETWORK,UDP,REJECT`. LAN/loopback rules use `no-resolve`. Final rule: `MATCH,Claude Fixed Residential`.

```yaml
# Claude-only isolated residential egress (<EGRESS_IP>)
# Never modifies the user's daily proxy app (Clash Verge, Surge, etc.) or macOS system proxy.
mode: rule
log-level: warning
allow-lan: false
bind-address: 127.0.0.1
ipv6: false
unified-delay: true
external-controller-unix: /Users/<USER>/.config/claude-egress/mihomo.sock

dns:
  enable: true
  ipv6: false
  use-hosts: false
  enhanced-mode: redir-host
  default-nameserver:
    - 223.5.5.5#<PHYS_IF>
    - 119.29.29.29#<PHYS_IF>
  nameserver:
    - 223.5.5.5#<PHYS_IF>
    - 119.29.29.29#<PHYS_IF>
  proxy-server-nameserver:
    - 223.5.5.5#<PHYS_IF>
    - 119.29.29.29#<PHYS_IF>

listeners:
  - name: claude-http
    type: http
    listen: 127.0.0.1
    port: 17898

proxies:
  # Optional internal relay hops (only used via dialer-proxy, never directly in proxy-groups)
  - name: relay-backup-1
    interface-name: <PHYS_IF>
    # ... verified vless/ws or trojan/ws node with udp: false ...
  - name: relay-backup-2
    interface-name: <PHYS_IF>
    # ... verified vless/ws or trojan/ws node with udp: false ...

  - name: residential-direct
    interface-name: <PHYS_IF>
    type: ssh
    server: <INGRESS_IP>
    port: 22
    username: clash-egress
    private-key: /Users/<USER>/.config/claude-egress/vps_egress_ed25519
    host-key:
      - "<SERVER_HOST_PUBKEY>"
    host-key-algorithms:
      - ssh-ed25519

  - name: residential-via-backup-1
    type: ssh
    server: <INGRESS_IP>
    port: 22
    username: clash-egress
    private-key: /Users/<USER>/.config/claude-egress/vps_egress_ed25519
    host-key:
      - "<SERVER_HOST_PUBKEY>"
    host-key-algorithms:
      - ssh-ed25519
    dialer-proxy: relay-backup-1

  - name: residential-via-backup-2
    type: ssh
    server: <INGRESS_IP>
    port: 22
    username: clash-egress
    private-key: /Users/<USER>/.config/claude-egress/vps_egress_ed25519
    host-key:
      - "<SERVER_HOST_PUBKEY>"
    host-key-algorithms:
      - ssh-ed25519
    dialer-proxy: relay-backup-2

proxy-groups:
  - name: Claude Fixed Residential
    type: fallback
    disable-udp: true
    url: https://cp.cloudflare.com/generate_204
    expected-status: 204
    interval: 60
    timeout: 12000
    lazy: false
    max-failed-times: 2
    proxies:
      - residential-direct
      - residential-via-backup-1
      - residential-via-backup-2

rules:
  - NETWORK,UDP,REJECT
  - DOMAIN,localhost,DIRECT
  - IP-CIDR,127.0.0.0/8,DIRECT,no-resolve
  - IP-CIDR,10.0.0.0/8,DIRECT,no-resolve
  - IP-CIDR,172.16.0.0/12,DIRECT,no-resolve
  - IP-CIDR,192.168.0.0/16,DIRECT,no-resolve
  - IP-CIDR6,::1/128,DIRECT,no-resolve
  - MATCH,Claude Fixed Residential
```

Validate before starting:
```bash
"<MIHOMO_BIN>" -t -d "$HOME/.config/claude-egress" -f "$HOME/.config/claude-egress/config.yaml"
```

---

## Step 3.4 — Install User LaunchAgent (`~/Library/LaunchAgents/com.claude.egress.plist`)

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.claude.egress</string>
  <key>ProgramArguments</key>
  <array>
    <string>/Applications/Clash Verge.app/Contents/MacOS/verge-mihomo</string>
    <string>-d</string>
    <string>/Users/<USER>/.config/claude-egress</string>
    <string>-f</string>
    <string>/Users/<USER>/.config/claude-egress/config.yaml</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>ThrottleInterval</key>
  <integer>5</integer>
  <key>StandardOutPath</key>
  <string>/Users/<USER>/.config/claude-egress/mihomo.log</string>
  <key>StandardErrorPath</key>
  <string>/Users/<USER>/.config/claude-egress/mihomo.log</string>
</dict>
</plist>
```

Load cleanly:
```bash
UID_NUM=$(id -u)
launchctl bootout "gui/$UID_NUM/com.claude.egress" 2>/dev/null || true
launchctl bootstrap "gui/$UID_NUM" "$HOME/Library/LaunchAgents/com.claude.egress.plist"
```

---

## Step 3.5 — Mandatory 4-Point Phase 3 Verification

Do **not** proceed to Phase 4 until all 4 checks pass:

1. **Live Egress Check**:
   ```bash
   curl -4sS -x http://127.0.0.1:17898 --max-time 10 https://www.cloudflare.com/cdn-cgi/trace | grep -E '^(ip|loc)='
   curl -4sS -x http://127.0.0.1:17898 --max-time 10 -o /dev/null -w "%{http_code}\n" https://api.anthropic.com/
   ```
   Confirm `ip=<EGRESS_IP>` and `api.anthropic.com` responds (HTTP 404 on `/` is expected TLS+HTTP success).

2. **Isolated Failover Test (Ephemeral Mihomo Clone)**:
   Clone `config.yaml` into a temp directory on an ephemeral port, break ONLY `residential-direct` (point its `server`/`port` to a closed local port), trigger a health check on the Unix control socket, and assert `curl` succeeds with `ip=<EGRESS_IP>` via `residential-via-backup-1`.

3. **Isolated Fail-Closed Test (Ephemeral Mihomo Clone)**:
   Break ALL residential SSH entries (point every SSH proxy to a closed local port) and assert `curl` exits **non-zero** with **no IP returned** (never leaks local or airport IP).

4. **Host Zero-Impact & TUN-Bypass Check**:
   Confirm `scutil --proxy` is unchanged, daily proxy apps (Clash Verge / Surge / etc.) and other AI tools (Codex / Antigravity) remain connected, and `lsof -nP -a -p <MIHOMO_PID> -i` shows outbound sockets bound to the physical LAN IP (e.g., `192.168.x.x` on `en0`), **NOT** a virtual TUN address (`172.19.x.x`) or Fake-IP (`198.18.x.x`). *(Note: if the user switches from Wi-Fi `en0` to a USB Ethernet dongle with Wi-Fi off, update `<PHYS_IF>` accordingly.)*
