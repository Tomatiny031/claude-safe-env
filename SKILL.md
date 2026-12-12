---
name: claude-safe-env
description: >-
  End-to-end guided setup, client hardening, and security audit for running Claude
  (Web, Desktop, Claude Code CLI, external agent workspaces like Orca/T3 Code, and
  iOS/mobile) through an isolated, fail-closed, fixed residential/ISP IP without
  touching or breaking the host's main proxy (Clash Verge, Surge, Mihomo, etc.) or
  other AI tools (Codex, Antigravity). Use when a user asks to set up a safe or
  anti-ban Claude environment, bind Claude to a static residential IP or VPS,
  isolate Claude proxies from other apps, clean old Claude login traces, or audit
  Claude proxy/WebRTC/extension/OAuth leaks.
---

# Claude Safe Environment (`claude-safe-env`)

Build a **strictly isolated, fail-closed, multi-device Claude environment** backed by a single dedicated residential/ISP egress IP, with **zero blast radius** on the user's daily proxy software, browser, OS locale/timezone, or other AI coding tools.

---

## Core Design Philosophy & Non-Negotiable Guardrails

Before executing any command, commit to these five rules:

1. **Zero Host Blast Radius (Never Touch Global Network)**
   - **NEVER** modify the user's main Clash Verge/Mihomo mode (`global` ↔ `rule`), main subscription scripts, macOS system proxy (`scutil --proxy`), TUN toggle, `/etc/hosts`, or global UDP rules.
   - Always isolate Claude onto its **own standalone loopback sidecar process** (e.g. `127.0.0.1:17898`) so daily browsers, daily proxy apps (Clash Verge, Surge, etc.), Codex, and Antigravity keep working even if the Claude egress drops.
2. **Fail-Closed Everywhere (Hard Cut on Failure)**
   - Every Claude path must terminate at the pinned residential/ISP server with host-key or Reality public-key verification and server-side source-IP binding.
   - If the residential server is unreachable or its egress IP changes, Claude **must fail immediately** — never fall back to direct local IP or shared airport nodes.
3. **One Fixed IP = One Main Account**
   - Guide the user to bind one clean residential/ISP IP to one main Claude account across all devices (Mac Web/Desktop/CLI + mobile). Discourage registering multiple test accounts or logging into previously banned accounts from the same IP.
4. **No Fabricated Billing Info / Compliant Subscriptions Only**
   - For account registration and paid subscriptions, guide the user to find and use official, compliant channels on their own. Never fabricate fake billing addresses or bypass payment/verification checks.
5. **Stage-Gate Execution & Real Verification**
   - Never batch all phases blindly. Complete each phase, run its verification check, report real observed results, and confirm before advancing.

---

## Phased Implementation Workflow

Work through Phases 0–7 in order. Skip Phase 5 if the user does not need mobile access. Load the linked reference file **on demand** when entering each phase.

### Phase 0 — Intake & Environment Discovery
Ask the user concise clarifying questions before modifying anything:
1. **Target devices & clients**: macOS Web (`claude.ai`), Claude Desktop, Claude Code CLI (and workspaces like Orca / T3 Code / IDE terminals), iOS/Android?
2. **Daily proxy setup**: What proxy app runs daily on the host (e.g., Clash Verge, Surge, Mihomo, ClashX, none)? Confirm it will **not** be altered.
3. **Residential/ISP exit readiness**: Do they already have a residential/ISP VPS (with SSH access), or do they need guidance selecting and verifying one?
4. **Existing banned-account traces**: Have they previously logged into a banned Claude account on Desktop, CLI, Chrome/Edge, or mobile?

### Phase 1 — Residential/ISP Server & IP Purity Selection (Guided)
Read [references/01-vps-ip-and-account-guide.md](references/01-vps-ip-and-account-guide.md).
- Guide the user to provision a lightweight Linux VPS (Ubuntu 24.04 LTS, 1–2 vCPU / 1–2 GB RAM is more than enough; prioritize **ISP/residential ASN + unlimited traffic** over large CPU/RAM).
- Distinguish **ingress IP** (low-latency entry for SSH/client dial) vs **egress IP** (fixed residential/ISP IP seen by Anthropic) on dual-IP VPSes.
- Run [scripts/verify_ip_purity.py](scripts/verify_ip_purity.py) on the candidate egress IP to check APNIC/RDAP ASN, `hosting: false`, `proxy: false`, and Anthropic reachability.
- Guide the user on account hygiene and **direct them to independently choose a compliant official subscription channel**.
- **Gate**: Confirm target country, timezone (e.g., `Asia/Seoul`), ingress IP, and verified residential/ISP egress IP.

### Phase 2 — Server-Side Hard-Locked Egress Deployment
Read [references/02-server-egress-setup.md](references/02-server-egress-setup.md).
- **For Desktop/Mac (`clash-egress` SSH forwarding)**: Guide the user to run the rollback-safe setup script as `root` on their VPS (never ask them to paste root passwords into chat). It creates a `nologin` system user `clash-egress`, locks SSH via `Match User clash-egress ... Match all` (TCP forwarding to `*:80 *:443` only, `MaxSessions 0`), and enforces UID-scoped `nftables` source-IP binding to `<EGRESS_IP>`. Does **not** affect `root`, normal SSH, or RDP.
- **For Mobile (optional, `sing-box` VLESS + Reality)**: Deploy an unprivileged `sing-box` systemd service on TCP `443` (`xtls-rprx-vision`, `inet4_bind_address: <EGRESS_IP>`, IPv4-only, TCP `80/443` only, UDP rejected).
- **Gate**: Verify direct SSH/Reality handshake from the host returns `<EGRESS_IP>` and reaches `api.anthropic.com` / `claude.ai`.

### Phase 3 — Host Isolated Sidecar Proxy (`127.0.0.1:17898`)
Read [references/03-mac-isolated-sidecar.md](references/03-mac-isolated-sidecar.md).
- Deploy a standalone Mihomo binary + minimal config (`~/.config/claude-egress/config.yaml`, `chmod 600`) managed by a user LaunchAgent (`com.claude.egress.plist`), listening **only** on `127.0.0.1:17898` (pure TCP HTTP listener, `ipv6: false`, `disable-udp: true`, `NETWORK,UDP,REJECT`, LAN `DIRECT`, `MATCH` → residential fallback group).
- **TUN-Bypass Binding**: Bind each direct-dialing outbound proxy (`interface-name: <PHYS_IF>`, e.g., `en0`) and direct DNS (`223.5.5.5#<PHYS_IF>`) to the physical NIC so a host TUN proxy (`utun*` / `198.18.0.x` Fake-IP) stalling after Mac wake can never hijack or drag down the `17898` sidecar.
- Optionally benchmark 2–3 verified TCP/WS relays **sequentially** (to avoid hitting `sshd MaxStartups`) as `dialer-proxy` backups behind the direct primary route — all ending at the same `<EGRESS_IP>`.
- **Mandatory 4-Point Gate**:
  1. Live `127.0.0.1:17898` exit IP == `<EGRESS_IP>` and Anthropic endpoints respond.
  2. Ephemeral clone test with primary broken: automatic failover preserves `<EGRESS_IP>`.
  3. Ephemeral clone test with all paths broken: **fail-closed** (`curl` errors, zero IP leak).
  4. Host isolation & TUN-bypass check: `scutil --proxy`, daily proxy client, Codex, and Antigravity untouched; sidecar outbound sockets use the physical LAN IP (not `172.19.x.x` / `198.18.x.x`).

### Phase 4 — Isolated Client Launchers & CLI Hardening
Read [references/04-mac-clients-hardening.md](references/04-mac-clients-hardening.md).
- **Dedicated Web Browser**: Install an independent-Bundle-ID browser (e.g., **Google Chrome Beta**, `com.google.Chrome.beta`, so it never collides with daily Chrome/Edge icons or steals focus). Wrap in a clickable `.app` launcher + CLI script using:
  - Separate `--user-data-dir`
  - `setopt NO_BG_NICE` + `open -na --env TZ=<TARGET_TZ> --env LANG=en_US.UTF-8`
  - App-scoped `defaults write com.google.Chrome.beta AppleLanguages -array "en-US"` and **`WebRtcIPHandling -string "disable_non_proxied_udp"`** (plus JXA-updated `Preferences` — **never `/usr/bin/python3` inside LaunchServices `.app` bundles!**)
  - `--disable-quic --disable-component-update --disable-background-networking`
  - `xattr -cr` before `codesign --force --deep --sign -` and verify with `codesign --verify --deep --strict`.
- **Claude Desktop System-Level Lock (3 Layers)**:
  1. **macOS MDM Configuration Profile (`egressProxyUrl = http://127.0.0.1:17898`)**: Anthropic's native highest-priority lock for `com.anthropic.claudefordesktop` — survives background auto-update relaunches (`[stealth-relaunch]`), accidental clicks on `/Applications/Claude.app`, and Desktop's built-in Code tab. **CRITICAL**: Always inspect `/Library/Managed Preferences/` first for any stale `egressProxyUrl` profile pointing to an old proxy port, because `egressProxyUrl` silently overrides `--proxy-server` and `HTTP_PROXY`!
  2. **Dedicated `.app` Launcher**: Pre-flight MDM hijack check + fail-closed port check + `open -na --env TZ=<TARGET_TZ>` + app-scoped WebRTC/language policies + running-instance guard.
  3. **Optional Kernel Firewall Kill-Switch (e.g., LuLu)**: Block `/Applications/Claude.app/*` to `*:*`, `127.0.0.1:*`, `::1:*`, and allow **only** `127.0.0.1:17898` (if LuLu is already installed, verify no stale rule allows an old port or blocks `17898`!).
- **Claude Code CLI & External Workspaces (Orca / T3 Code / IDE)**:
  - Configure `~/.claude/settings.json` `env` (`HTTP_PROXY`, `HTTPS_PROXY`, `ALL_PROXY` = `http://127.0.0.1:17898`, LAN-inclusive `NO_PROXY`, `DISABLE_TELEMETRY=1`; keep CLI `TZ` at host local time so `git commit` timestamps stay normal).
  - Install fail-closed wrapper `~/.local/bin/claude` (ahead of Homebrew/npm `claude` in `PATH`) that verifies `17898` before `exec` and overrides parent proxy vars.
- **Gate**: Cold-launch `.app` via `open -W`, confirm `nice = 0`, confirm WebRTC A/B test returns `ICE_DONE=[]`, confirm parent-proxy spy test on `claude` gets `0` hits, confirm macOS global timezone/language unchanged.

### Phase 5 — Mobile Setup (iOS Clash Plus / Mihomo, Optional)
Read [references/05-mobile-clash-setup.md](references/05-mobile-clash-setup.md).
- Generate local, AirDrop-ready YAMLs (`chmod 600`, **never use third-party online subconverters**):
  1. **Standalone residential-only YAML** (CN direct, all overseas via `<EGRESS_IP>`, best for login/KYC/always-on text usage).
  2. **Merged daily-airport + Claude-rule YAML** (Claude domains locked to residential node with `disable-udp: true`, fail-closed).
- Enforce iOS-safe DNS & UDP rules: encrypted TCP DoH (strip `#h3=true`), full `nameserver-policy` / `fallback-filter` (avoid mainland DNS poisoning on `GEOIP,CN`), and targeted `AND,((NETWORK,UDP),(DST-PORT,443)),REJECT` (never blanket `NETWORK,UDP,REJECT` on iOS TUN or UDP/53 DNS breaks).
- Note: Do **not** chain VLESS+Reality through airport nodes that sniff TLS SNI (causes `REALITY authentication failed`); connect directly to `<INGRESS_IP>:443`.
- Guide mobile discipline: disable Claude Background App Refresh & iCloud Private Relay, set daily non-Claude node outside restricted regions (avoid HK), swipe-quit Claude before disabling VPN.

### Phase 6 — Pre-Login Trace Cleanup & OAuth Trap Prevention
Read [references/06-audit-and-trace-cleanup.md](references/06-audit-and-trace-cleanup.md).
- **Daily Browser Extension Audit**: Check and remove official Claude extensions (e.g., `fcoeoabgfenejglbffodgkkbkcdhcgfn`) from daily Chrome/Edge so they cannot phone home over airport IPs.
- **OAuth Default-Browser Leak Trap**: Warn the user that Desktop/CLI "Continue with Google" opens the OS default browser; instruct them to **never click through in the default browser** — copy the URL into the dedicated Claude browser instead.
- **Trace Cleanup** (preserve MCP configs like `claude_desktop_config.json` and `settings.json` hooks):
  - Wipe dedicated browser profile if previously touched by a banned account.
  - Clean Desktop `Cookies`, `Local Storage`, `Session Storage`, `IndexedDB`, `ant-did`, `ant-device-registry.json`, and `lastKnownAccountUuid`.
  - Clean `~/.claude.json` old `userID`, `machineID`, `oauthAccount`, and experiment caches.
  - On iOS: delete & reinstall Claude App (not "Offload") and clear Safari site data for `claude` and `anthropic`; never tap "Restore Purchases" if an old banned account used the same Apple ID.

### Phase 7 — Final End-to-End Security Audit & Ongoing Maintenance
Run [scripts/audit_mac_isolation.sh](scripts/audit_mac_isolation.sh) and guide the user to check `https://ip.net.coffee/claude/` inside the dedicated browser:
- Confirm all 3 exit IPs equal `<EGRESS_IP>`, trust score clean (`hosting: false`, `proxy: false`), DNS leak = none, **WebRTC UDP leak = none**.
- Confirm VPS **auto-renewal & balance alerts** + calendar reminder 5 days before expiry so the clean fixed IP is never lost to expiration.

### Phase 8 — Future Server Migration (Zero-Reinstall Cutover)
Read [references/07-server-migration.md](references/07-server-migration.md) whenever the user switches to a new residential/ISP VPS (or considers dropping a paid acceleration IP on a dual-IP VPS):
- 90% of host setup (`17898`, LaunchAgent, signed `.app` bundles, MDM `egressProxyUrl`, LuLu firewall rules, `claude` wrapper, `~/.claude/settings.json`, Orca/T3) needs **zero changes** (only update `TZ` if switching countries).
- Pre-verify the new IP with `verify_ip_purity.py`, deploy the new VPS, dry-run on an ephemeral local port, quit all Claude clients on Mac + mobile, swap `~/.config/claude-egress/config.yaml` + mobile YAMLs simultaneously, wait 6–12 h if changing countries, and run `audit_mac_isolation.sh` to sign off.

---

## Real-World Pitfalls Quick Reference

| Pitfall | Root Cause | Built-In Prevention |
|---|---|---|
| Host AI tools (Codex/AGY) disconnect | Editing main Clash Verge mode or blocking global UDP | Standalone `17898` sidecar; zero edits to main proxy |
| Dedicated browser feels slow & network lags | `zsh` `BG_NICE` (`nice +5`) + 170 MB Chrome component downloads over 5 Mbps VPS | `setopt NO_BG_NICE` + `open -na` + `--disable-component-update --disable-background-networking` |
| Clicking normal Chrome focuses Claude browser | Same `CFBundleIdentifier` (`com.google.Chrome`) | Use Google Chrome Beta (`com.google.Chrome.beta`) |
| `.app` silently fails on cold double-click | (1) `FinderInfo` xattr broke `codesign`; (2) `/usr/bin/python3` CLT shim fails `posix_spawn` under LaunchServices | `xattr -cr` before `codesign --verify --deep --strict`; use native JXA (`osascript -l JavaScript`), never `/usr/bin/python3` |
| WebRTC leaks daily proxy IP in Chrome | Modern Chrome ignores CLI `--force-webrtc-ip-handling-policy` | App-scoped `defaults write ... WebRtcIPHandling -string "disable_non_proxied_udp"` + `Preferences.webrtc` |
| iOS standalone YAML cannot open overseas sites | Mainland UDP DNS poisoned on `GEOIP,CN` + blanket `NETWORK,UDP,REJECT` killed UDP/53 | Full TCP DoH `dns` + targeted `AND,((NETWORK,UDP),(DST-PORT,443)),REJECT` |
| VLESS+Reality fails via airport relay | Airport server sniffs TLS SNI (`www.apple.com`) and hijacks destination | Connect directly to VPS `<INGRESS_IP>:443` |
| Desktop/CLI OAuth exposes daily airport IP | Electron/CLI opens OS default browser for Google callback | Copy OAuth URL and paste into dedicated Claude browser |
| Claude Desktop ignores `--proxy-server=17898` & leaks to old port/airport | Stale macOS MDM profile (`/Library/Managed Preferences/*/com.anthropic.claudefordesktop.plist`) sets `egressProxyUrl` to an old port, which overrides CLI flags and `HTTP_PROXY` | Audit `/Library/Managed Preferences/` & `main.log` `[egress-proxy]`; replace with a clean `egressProxyUrl = http://127.0.0.1:17898` `.mobileconfig` and add MDM pre-flight guard to `claude-desktop` |
| Claude Desktop loses proxy after auto-update or hits `ERR_PROXY_CONNECTION_FAILED` | (1) Auto-update `[stealth-relaunch]` drops CLI flags; (2) host firewall (e.g., LuLu) still allows only an old port and blocks `17898` | Pin `egressProxyUrl = http://127.0.0.1:17898` via `.mobileconfig` (survives auto-updates) AND update LuLu `/Applications/Claude.app/*` rule to allow `127.0.0.1:17898` only; verify live `lsof` sockets |
| `17898` sidecar stalls (`ERR_CONNECTION_CLOSED`) after Mac sleep/wake | Host daily proxy TUN (`utun*`) captures sidecar's SSH/relay sockets & hijacks DNS into `198.18.0.x` Fake-IPs | Bind direct-dialing sidecar proxies (`interface-name: en0`) and direct DNS (`223.5.5.5#en0`) to the physical NIC so `17898` completely bypasses host TUN |
| Dropping paid acceleration IP breaks SSH & Mac/mobile Claude | On dual-IP VPSes, SSH port 22 is often closed on the native residential IP while 443 has high latency/loss | Always live-test `nc -b en0 <EGRESS_IP> 22/443` and finish full ephemeral migration BEFORE dropping any ingress IP |

---

## Cross-Platform Adaptation Notes (Windows / Android)

The core architecture transfers directly to Windows and Android:
- **Windows**: Run standalone `mihomo.exe` on `127.0.0.1:17898` via Task Scheduler / NSSM; use Chrome Beta or Edge Beta shortcut with `--user-data-dir`, `--proxy-server=http://127.0.0.1:17898`, `--disable-quic`, `--disable-component-update`, and registry policy `HKCU\Software\Policies\Google\Chrome\WebRtcIPHandling = "disable_non_proxied_udp"`; configure `%USERPROFILE%\.claude\settings.json` `env` identically.
- **Android**: Use **FlClash** or **Clash Meta for Android** (`mihomo` core) with the exact same `claude-mobile-only-residential.yaml` or merged YAML from Phase 5 (transfer via local file, not online subconverters); disable battery/background data unrestricted access or keep VPN always-on with "Block connections without VPN" when using standalone mode.
