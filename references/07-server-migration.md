# Phase 8 / Maintenance Reference — Server Migration SOP (Zero-Reinstall Cutover)

Because every Claude client on macOS is pinned to the local loopback sidecar (`127.0.0.1:17898`), migrating to a new residential/ISP VPS (or dedicated static residential proxy) does **NOT** require rebuilding browsers, LaunchAgents, Desktop wrappers, MDM profiles, LuLu rules, or CLI settings.

---

## 1. What Stays 100% Untouched vs What Changes

### Zero-Touch (Do NOT Reinstall or Recreate)
- Local port `127.0.0.1:17898` and LaunchAgent (`com.claude.egress.plist`)
- Dedicated browser (`Claude 专用浏览器.app` / `~/.local/bin/claude-browser`)
- Claude Desktop (`Claude 桌面端（家宽）.app` / `~/.local/bin/claude-desktop`)
- macOS MDM Configuration Profile (`egressProxyUrl = http://127.0.0.1:17898`)
- LuLu kernel firewall rules (`/Applications/Claude.app/*` → allow `127.0.0.1:17898` only)
- Claude Code CLI fail-closed wrapper (`~/.local/bin/claude`), `~/.claude/settings.json`, Orca, and T3 Code
- *(Only exception: if migrating to a **different country**, update `TZ=<NEW_TARGET_TZ>` in `~/.local/bin/claude-browser` and `~/.local/bin/claude-desktop`.)*

### Only 3 Things Change
1. **New VPS**: Deploy `clash-egress` (SSH + `nftables` source-IP lock) and optional mobile `sing-box` (VLESS+Reality).
2. **Mac Sidecar**: Replace server IP / SSH private key / host-key in `~/.config/claude-egress/config.yaml` and kickstart the LaunchAgent — **all Mac clients switch simultaneously**.
3. **Mobile Clash (if used)**: Regenerate & AirDrop-import updated local YAML(s) with the new server IP / UUID / Reality public-key / short-id.

---

## 2. Step-by-Step Safe Migration Playbook

### Step M1 — Pre-Verify the New Candidate IP (Before Touching Live Config!)
1. Provision the new residential/ISP VPS (or dedicated static residential proxy) — **do NOT log into Claude yet**.
2. Run IP purity verification:
   ```bash
   python3 scripts/verify_ip_purity.py <NEW_EGRESS_IP>
   ```
   Confirm `hosting: false`, `proxy: false`, clean ISP/residential ASN, and Anthropic supported country.
3. On a **dual-IP VPS** (separate optimized ingress IP + native residential egress IP), test both ports `22` and `443` directly over physical NIC (e.g., `nc -b en0 -vz -G 4 <IP> 22`) before committing.

### Step M2 — Deploy Server-Side Egress on the New VPS
Follow [02-server-egress-setup.md](02-server-egress-setup.md) on the new VPS to configure:
- `clash-egress` SSH user + `Match User clash-egress ... Match all` + `nftables` source-IP lock to `<NEW_EGRESS_IP>`
- Optional `sing-box` VLESS+Reality (TCP 443, `inet4_bind_address: <NEW_EGRESS_IP>`) for mobile

### Step M3 — Ephemeral End-to-End Dry Run (Zero Downtime on Live `17898`)
Before modifying `~/.config/claude-egress/config.yaml`, run a temporary Mihomo instance on an ephemeral port (e.g., `17894`, with `SAFE_PATHS="$HOME/.config/claude-egress"`) pointing to the **new** VPS:
```bash
curl -4sS -x http://127.0.0.1:17894 --max-time 10 https://www.cloudflare.com/cdn-cgi/trace | grep -E '^(ip|loc)='
curl -4sS -x http://127.0.0.1:17894 --max-time 10 -o /dev/null -w "%{http_code}\n" https://api.anthropic.com/
```
Confirm `ip=<NEW_EGRESS_IP>` and `api.anthropic.com` responds cleanly over the physical NIC (`interface-name: <PHYS_IF>`). Shut down the ephemeral Mihomo process afterwards.

### Step M4 — Clean Multi-Device Cutover (Anti-Ban Discipline)
Never run the same Claude account concurrently on the old IP and new IP!
1. **Quit all Claude clients first**:
   - Quit `Claude 专用浏览器.app` (Chrome Beta), `Claude.app` (Desktop), and any active `claude` CLI / Orca / T3 Claude sessions.
   - Swipe-quit the Claude App on iOS/Android.
2. **Swap `~/.config/claude-egress/config.yaml` on Mac**:
   - Back up the old config (`cp -p config.yaml config.yaml.bak.<YYYYMMDD>`).
   - Update `<NEW_INGRESS_IP>`, new SSH private key path (`chmod 600`), and new `host-key` (`ssh-ed25519 ...`), keeping `interface-name: <PHYS_IF>` and direct `#<PHYS_IF>` DNS intact.
   - Validate and restart the sidecar:
     ```bash
     "<MIHOMO_BIN>" -t -d "$HOME/.config/claude-egress" -f "$HOME/.config/claude-egress/config.yaml"
     launchctl kickstart -k "gui/$(id -u)/com.claude.egress"
     ```
   - Verify live `127.0.0.1:17898` exits strictly via `<NEW_EGRESS_IP>`.
3. **Update Mobile Clash YAML(s)**:
   - Regenerate local YAMLs (`chmod 600`) with the new VPS `<NEW_INGRESS_IP>`, `uuid`, `public-key`, and `short-id`.
   - AirDrop to iOS and overwrite/replace the old profiles so the phone can never accidentally reconnect to the old IP.
4. **If Changing Countries**:
   - Update `TZ=<NEW_TARGET_TZ>` in `~/.local/bin/claude-browser` and `~/.local/bin/claude-desktop`.
5. **Cool-Down & Verification**:
   - Wait **6–12 hours** (e.g., overnight) if migrating across countries so Anthropic sees a natural network move instead of impossible travel.
   - Run the full audit:
     ```bash
     bash scripts/audit_mac_isolation.sh <NEW_EGRESS_IP> 17898
     ```
   - Open Claude on Mac and mobile; verify `https://ip.net.coffee/claude/` inside the dedicated browser shows `<NEW_EGRESS_IP>`.
   - **Never switch back to the old IP** once cutover is complete.

---

## 3. Dual-IP VPS Pitfall: Before Dropping a Paid Acceleration/Ingress IP

Some providers attach two public IPs to one VPS:
- A **native residential/ISP IP** (`<EGRESS_IP>`, seen by Anthropic)
- An optional **China-optimized acceleration/ingress IP** (`<INGRESS_IP>`, lower latency from mainland China)

**NEVER drop `<INGRESS_IP>` in the cloud console before testing `<EGRESS_IP>` directly first!**
1. Probe `<EGRESS_IP>` over physical NIC (`en0`):
   ```bash
   ping -b en0 -c 4 -W 2000 <EGRESS_IP>
   nc -b en0 -vz -G 5 <EGRESS_IP> 22
   nc -b en0 -vz -G 5 <EGRESS_IP> 443
   ```
2. On many dual-IP VPS plans, **port `22` (SSH) is blocked or unbound on `<EGRESS_IP>`** while port `443` (VLESS+Reality) may stay reachable at higher latency/packet loss (e.g., 300–450 ms, 20%+ loss).
3. If deciding to drop `<INGRESS_IP>`:
   - First migrate Mac `17898` and mobile YAMLs to `<EGRESS_IP>` (via VLESS+Reality or an opened SSH port with relay acceleration), **live-test completely without `<INGRESS_IP>`**, confirm out-of-band console access works, and ONLY THEN release `<INGRESS_IP>` — double-checking you never click drop/switch on `<EGRESS_IP>`!
