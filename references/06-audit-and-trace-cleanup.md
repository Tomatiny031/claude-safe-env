# Phase 6 & 7 Reference — Trace Cleanup, OAuth Trap Prevention & Security Audit

Complete this phase **before** the user logs into their main Claude account on any newly configured client, and re-run the audit whenever modifying proxy or client configs.

---

## 1. Daily Browser Extension Audit (Frequently Missed Leak!)

Check whether the user has an official Claude browser extension installed in their **daily** Chrome or Edge (which routes through their daily airport proxy, NOT `17898`!):

```bash
ls -ld \
  "$HOME/Library/Application Support/Google/Chrome/Default/Extensions/fcoeoabgfenejglbffodgkkbkcdhcgfn" \
  "$HOME/Library/Application Support/Microsoft Edge/Default/Extensions/fcoeoabgfenejglbffodgkkbkcdhcgfn" 2>/dev/null || true
```

If present, instruct the user to open `chrome://extensions` (or `edge://extensions`) in their daily browser and **remove or disable** the Claude extension immediately.

---

## 2. The OAuth Default-Browser Leak Trap (CRITICAL!)

When logging into **Claude Desktop** or **Claude Code CLI** via **"Continue with Google"** (or clicking an email magic link):
- macOS automatically opens the OAuth URL in the **system default browser** (daily Chrome / Edge / Safari — using the daily airport IP!).
- Google redirects that browser to `https://claude.ai/api/auth/...`, exposing the daily airport IP and daily browser fingerprint directly to Anthropic before handing back to the Desktop app!

**Safe Login Procedure (Zero Exposure)**:
1. When the default browser pops open to `accounts.google.com/...` or `claude.ai/oauth/...`, **do NOT click any account or continue**.
2. Copy the **entire URL** from the default browser's address bar and close that tab immediately.
3. Paste the URL into the **Dedicated Claude Browser (`Chrome Beta`, bound to `17898`)** and complete sign-in there.
4. Approve the prompt "Open Claude.app?" — authentication completes end-to-end strictly over `<EGRESS_IP>`.
5. Alternative: If signing in via email 6-digit verification code directly inside Claude Desktop, no browser jump occurs at all.

**Clarification on macOS Apple Passwords / Passkey Dropdown**:
- If the dedicated Chrome Beta shows a dropdown listing local emails labeled **`Passkey · Apple Passwords`**, reassure the user: this is a local macOS Keychain WebAuthn UI overlay, **not** browser cookies. Websites cannot read this list unless the user clicks an entry and authenticates with Touch ID. Simply type the intended email manually and ignore the dropdown.

---

## 3. Clean Old / Banned Account Traces (Preserve User MCP & Hooks!)

Only run cleanup on clients that **have not yet signed into the clean main account** (always confirm with the user first!).

### A. Dedicated Browser Profile
Quit `Google Chrome Beta` cleanly, then wipe and recreate `$HOME/Library/Application Support/ClaudeBrowserProfile`. (Zero effect on daily Chrome/Edge.)

### B. Claude Desktop (Preserves `claude_desktop_config.json` MCP Servers!)
Confirm `/Applications/Claude.app/Contents/MacOS/Claude` is not running, then delete ONLY session/identity traces inside `~/Library/Application Support/Claude/`:
- Remove: `Cookies`, `Cookies-journal`, `DIPS`, `Local Storage`, `Session Storage`, `IndexedDB`, `WebStorage`, `Network Persistent State`, `TransportSecurity`, `Trust Tokens`, `Trust Tokens-journal`, `Shared Dictionary`, `File System`, `blob_storage`, `Cache`, `Code Cache`, `fcache`, `last-good-load.json`, `plan-usage-history.json`, `ant-device-registry.json`, `ant-did`, `buddy-tokens.json`, `ccd-ids.json`, `sentry`, `Extension State`, `config.json.journal`.
- Remove: `~/Library/Caches/com.anthropic.claudefordesktop` and `~/Library/HTTPStorages/com.anthropic.claudefordesktop`.
- In `~/Library/Application Support/Claude/config.json`: remove `lastKnownAccountUuid` and old `dxt:*` org entries; set `"locale": "en-US"` and `"windowSizeWasSignedIn": false`.
- **Keep untouched**: `claude_desktop_config.json`, `mcp-user-tool-toggles.json`, `ccd-session-presets.json`.

### C. Claude Code CLI (`~/.claude.json`)
Remove old identity/experiment keys from `~/.claude.json` while **preserving** `mcpServers`, `projects`, `installMethod`, and `~/.claude/settings.json`:
- Remove keys: `userID`, `machineID`, `oauthAccount`, `firstStartTime`, `cachedGrowthBookFeatures`, `cachedExtraUsageDisabledReason`, `cachedExperimentFeatures`, `cachedExperimentData`, `clientDataCacheSlots`, `passesEligibilityCache`, `groveConfigCache`.
- Verify `claude auth status` outputs `"loggedIn": false` and `"analyticsDisabled": true`.

### D. iOS Claude App
1. Long-press Claude App → Remove App → **Delete App** (NOT "Remove from Home Screen" and NOT "Offload App"). Reinstall from App Store.
2. iPhone Settings → Apps → Safari → Advanced → Website Data → search `claude` and `anthropic` → swipe-delete all matches.
3. Do **not** tap "Restore Purchases" if an earlier banned account subscribed through the same Apple ID.

---

## 4. Final Phase 7 Audit Checklist

Run `bash scripts/audit_mac_isolation.sh <EGRESS_IP>` and verify every item:

- [ ] `127.0.0.1:17898` active, exit IP strictly `<EGRESS_IP>`, Anthropic reachable.
- [ ] Primary-down failover keeps `<EGRESS_IP>`; all-down fail-closed returns error with zero leak.
- [ ] `Claude 专用浏览器.app` and `Claude 桌面端（家宽）.app` pass `codesign --verify --deep --strict` and cold-launch cleanly at `nice = 0`.
- [ ] **Claude Desktop MDM & Firewall Check**: `/Library/Managed Preferences/*/com.anthropic.claudefordesktop.plist` has NO stale `egressProxyUrl` pointing to another port (ideally pinned to `http://127.0.0.1:17898`), `~/Library/Logs/Claude/main.log` shows `[egress-proxy] pinned to fixed proxy at 127.0.0.1:17898`, and if LuLu firewall is installed, `/Applications/Claude.app/*` allows **only** `127.0.0.1:17898` and blocks `*:*`, `127.0.0.1:*`, `::1:*`.
- [ ] **Live Socket Audit (`lsof`)**: While Claude Desktop / Dedicated Browser / Claude Code are open and active, all established TCP sockets go strictly to `127.0.0.1:17898` (0 direct WAN connections, 0 UDP sockets, 0 connections to other local proxy ports), and the sidecar `/connections` endpoint confirms traffic exits through the residential proxy group.
  - *Note on `Where you're logged in`*: Anthropic freezes each session row's `Location` to the IP recorded at `Signed in` time. Fixing a misrouted proxy immediately secures all live requests, even though the old row's static label won't change unless that single session is logged out (never click `Log out of all devices` unnecessarily) and signed back in over `17898`.
- [ ] Inside dedicated Chrome Beta, `https://ip.net.coffee/claude/` shows:
  - All exit IPs == `<EGRESS_IP>` (ISP / residential, clean trust score, VPN/Proxy/Tor/Abuse all green)
  - DNS leak = none
  - **WebRTC UDP leak = none**
  - Browser timezone == `<TARGET_TZ>` and language == `en-US`
- [ ] `which claude` resolves to `~/.local/bin/claude`, `claude auth status` confirms `"analyticsDisabled": true`, and adversarial parent-proxy test yields 0 spy hits.
- [ ] Daily Chrome/Edge have no lingering Claude extension.
- [ ] macOS global `date` timezone, `NSGlobalDomain AppleLanguages`, `scutil --proxy`, daily Chrome/Edge, daily proxy client (Clash Verge / Surge / etc.), Codex, and Antigravity are **100% untouched**.
- [ ] VPS auto-renewal, account balance alerts, and a calendar reminder 5 days before expiry are configured.
