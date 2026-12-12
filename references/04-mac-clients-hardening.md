# Phase 4 Reference — Mac Client Isolation, Launchers & CLI Hardening

Wire **Web (`claude.ai`)**, **Claude Desktop**, and **Claude Code CLI** (including external workspaces like Orca, T3 Code, Cursor, VS Code) to `127.0.0.1:17898` with strict process-level scoping (zero global macOS changes).

---

## Critical macOS Pitfalls Avoided by Design

1. **Separate Browser Bundle ID (`Google Chrome Beta`)**:
   - Launching a second `--user-data-dir` with normal `/Applications/Google Chrome.app` causes macOS LaunchServices to steal focus whenever the user clicks normal Chrome's Dock icon while the Claude window is open.
   - Installing official **Google Chrome Beta** (`com.google.Chrome.beta`, Google TeamIdentifier `EQHXZ8M8AV`, verified via `spctl --assess --type execute`) gives a completely independent Bundle ID, independent Dock icon, and full Cloudflare Turnstile compatibility.
   - Note on verification: Google's DMG carries HFS+ FinderInfo detritus on subcomponents that triggers `codesign --verify --strict` on the mounted DMG; verify `TeamIdentifier=EQHXZ8M8AV` + `spctl --assess --type execute` before copying with `ditto`.
2. **Prevent `nice +5` Sluggishness (`zsh BG_NICE`)**:
   - Always include `setopt NO_BG_NICE` and launch via `/usr/bin/open -na ...` so GUI apps run at foreground priority (`nice = 0`).
3. **Prevent 170 MB Component Downloads Saturating a 5 Mbps VPS**:
   - Pass `--disable-component-update --disable-background-networking --no-first-run --no-default-browser-check` so a fresh Chrome profile does not saturate the VPS downloading `optimization_guide_model_store`, `WasmTtsEngine`, and `component_crx_cache`.
4. **Block WebRTC UDP Leaks Properly**:
   - Modern Chrome ignores CLI `--force-webrtc-ip-handling-policy`. Without proper policy, WebRTC STUN UDP escapes the HTTP proxy `17898` and leaks the host's daily TUN/VPN IP.
   - Set **both** app-scoped macOS defaults (`defaults write <BUNDLE_ID> WebRtcIPHandling -string "disable_non_proxied_udp"`) **and** profile `Preferences.webrtc`.
   - Always verify via an A/B headless STUN `RTCPeerConnection` test (`with_policy=True` must produce `ICE_DONE=[]`).
5. **NEVER Call `/usr/bin/python3` Inside LaunchServices `.app` Bundles**:
   - Apple's Xcode CLT `/usr/bin/python3` shim fails with `posix_spawn: Undefined error: 0` when executed inside a double-clicked `.app` bundle, silently aborting cold launches!
   - Use macOS native **JXA** (`/usr/bin/osascript -l JavaScript`) + `defaults` + `cat` instead.
6. **Strip `xattr` Before Ad-Hoc `codesign`**:
   - Copying `.icns` from Chrome/Claude copies `com.apple.FinderInfo`, causing `codesign` to fail and leaving a broken signature that macOS silently kills on double-click.
   - Always run `xattr -cr "$APP"` → `codesign --force --deep --sign - "$APP"` → `codesign --verify --deep --strict "$APP"`.
7. **Keep Host macOS Timezone & Language 100% Untouched**:
   - Scope `TZ=<TARGET_TZ>` (matching the VPS country, e.g., `Asia/Seoul`, `Asia/Tokyo`, `America/Los_Angeles`) and `LANG=en_US.UTF-8` strictly via `open -na --env`.
   - Scope `AppleLanguages -array "en-US"` strictly to `com.google.Chrome.beta` and `com.anthropic.claudefordesktop` (never `NSGlobalDomain`).
   - **Do NOT override `TZ` for Claude Code CLI**: CLI requests do not use browser `Intl` fingerprinting, and overriding `TZ` shifts `git commit` and local script timestamps in the user's workspace.

---

## Step 4.1 — Dedicated Browser Script (`~/.local/bin/claude-browser`)

Substitute `<TARGET_TZ>` (e.g., `Asia/Seoul`):

```zsh
#!/bin/zsh
set -euo pipefail
setopt NO_BG_NICE

PROXY_HOST="127.0.0.1"
PROXY_PORT="17898"
PROXY_URL="http://${PROXY_HOST}:${PROXY_PORT}"
TARGET_TZ="<TARGET_TZ>"
PROFILE_DIR="$HOME/Library/Application Support/ClaudeBrowserProfile"
CHROME_APP="/Applications/Google Chrome Beta.app"
CHROME_BIN="${CHROME_APP}/Contents/MacOS/Google Chrome Beta"

ensure_proxy() {
  if /usr/bin/nc -z -G 1 "$PROXY_HOST" "$PROXY_PORT" </dev/null >/dev/null 2>&1; then
    return 0
  fi
  /bin/launchctl kickstart -k "gui/$(/usr/bin/id -u)/com.claude.egress" >/dev/null 2>&1 || true
  for _ in 1 2 3 4 5; do
    if /usr/bin/nc -z -G 1 "$PROXY_HOST" "$PROXY_PORT" </dev/null >/dev/null 2>&1; then
      return 0
    fi
    /bin/sleep 0.4
  done
  /usr/bin/osascript -e 'display alert "Claude Residential Proxy Offline" message "127.0.0.1:17898 is not running. Launch blocked to prevent IP leak." as critical' >/dev/null 2>&1 || true
  return 1
}

ensure_browser_prefs() {
  local pref_dir="${PROFILE_DIR}/Default"
  local pref_file="${pref_dir}/Preferences"
  /bin/mkdir -p "$pref_dir"
  /usr/bin/defaults write com.google.Chrome.beta AppleLanguages -array "en-US" >/dev/null 2>&1 || true
  /usr/bin/defaults write com.google.Chrome.beta WebRtcIPHandling -string "disable_non_proxied_udp" >/dev/null 2>&1 || true
  if [[ ! -f "$pref_file" ]]; then
    cat > "$pref_file" <<'JSON'
{"intl":{"accept_languages":"en-US,en","selected_languages":"en-US,en"},"webrtc":{"ip_handling_policy":"disable_non_proxied_udp","multiple_routes_enabled":false,"nonproxied_udp_enabled":false}}
JSON
    return 0
  fi
  /usr/bin/osascript -l JavaScript - "$pref_file" <<'JXA' >/dev/null 2>&1 || true
ObjC.import('Foundation');
function run(argv) {
  var path = argv[0];
  var ns = $.NSString.stringWithContentsOfFileEncodingError(path, $.NSUTF8StringEncoding, null);
  var data = {};
  if (ns && !ns.isNil()) {
    try { data = JSON.parse(ObjC.unwrap(ns)); } catch (e) { data = {}; }
  }
  if (!data.intl || typeof data.intl !== 'object') data.intl = {};
  data.intl.accept_languages = 'en-US,en';
  data.intl.selected_languages = 'en-US,en';
  if (!data.webrtc || typeof data.webrtc !== 'object') data.webrtc = {};
  data.webrtc.ip_handling_policy = 'disable_non_proxied_udp';
  data.webrtc.multiple_routes_enabled = false;
  data.webrtc.nonproxied_udp_enabled = false;
  $.NSString.stringWithString(JSON.stringify(data))
    .writeToFileAtomicallyEncodingError(path, true, $.NSUTF8StringEncoding, null);
}
JXA
}

ensure_proxy
/bin/mkdir -p "$PROFILE_DIR"
TARGET_URL="${1:-https://claude.ai}"

MAIN_PIDS=$(/usr/bin/pgrep -f "^${CHROME_BIN}" 2>/dev/null || true)
if [[ -n "$MAIN_PIDS" ]]; then
  FIRST_CMD=$(/bin/ps -p "$(echo "$MAIN_PIDS" | /usr/bin/head -n1)" -o command= 2>/dev/null || true)
  if echo "$FIRST_CMD" | /usr/bin/grep -q -- "--proxy-server=${PROXY_URL}"; then
    if [[ $# -gt 0 ]]; then
      /usr/bin/nohup "$CHROME_BIN" --user-data-dir="$PROFILE_DIR" "$TARGET_URL" >/dev/null 2>&1 &
      disown 2>/dev/null || true
    else
      /usr/bin/open -a "$CHROME_APP"
    fi
    exit 0
  fi
  CHOICE=$(/usr/bin/osascript -e 'button returned of (display dialog "An unproxied Google Chrome Beta instance is running.\nQuit and relaunch with fixed residential proxy (17898)?" buttons {"Cancel", "Relaunch"} default button "Relaunch" with title "Claude Dedicated Browser")' 2>/dev/null || echo "Cancel")
  [[ "$CHOICE" == "Relaunch" ]] || exit 0
  /usr/bin/osascript -e 'tell application "Google Chrome Beta" to quit' >/dev/null 2>&1 || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    /usr/bin/pgrep -f "^${CHROME_BIN}" >/dev/null 2>&1 || break
    /bin/sleep 0.5
  done
fi

ensure_browser_prefs || true

/usr/bin/open -na "$CHROME_APP" \
  --env "TZ=${TARGET_TZ}" \
  --env "LANG=en_US.UTF-8" \
  --env "LC_ALL=en_US.UTF-8" \
  --args \
  --user-data-dir="$PROFILE_DIR" \
  --proxy-server="$PROXY_URL" \
  --proxy-bypass-list="localhost;127.0.0.1;::1" \
  --lang=en-US \
  --disable-quic \
  --disable-component-update \
  --disable-background-networking \
  --no-first-run \
  --no-default-browser-check \
  "$TARGET_URL"
```

---

## Step 4.2 — Claude Desktop Launcher & System-Level Lock (`egressProxyUrl` + Firewall)

Claude Desktop (`com.anthropic.claudefordesktop`) has two unique macOS behaviors that CLI `--proxy-server` alone cannot solve:
1. **MDM `egressProxyUrl` Precedence Trap**: If the user previously installed a macOS Configuration Profile setting `egressProxyUrl` in `/Library/Managed Preferences/<user>/com.anthropic.claudefordesktop.plist` (or `/Library/Managed Preferences/com.anthropic.claudefordesktop.plist`), Claude Desktop **silently ignores `--proxy-server` and `HTTP_PROXY`** and forces all traffic (including its built-in Code tab) to the old profile's port!
2. **Auto-Update `[stealth-relaunch]` Drops CLI Flags**: When Claude Desktop auto-updates and relaunches itself, CLI `--proxy-server` flags from the wrapper are dropped, whereas an `egressProxyUrl` macOS Configuration Profile **survives auto-updates and accidental direct launches of `/Applications/Claude.app`**.

### A. Install/Update macOS Configuration Profile (`egressProxyUrl = http://127.0.0.1:17898`)

1. Check for existing profiles first:
   ```bash
   profiles list -verbose | grep -i -C 5 claude || true
   plutil -p "/Library/Managed Preferences/${USER}/com.anthropic.claudefordesktop.plist" 2>/dev/null || true
   ```
   If an old profile points to another port, instruct the user to remove it in **System Settings → General → Device Management (系统设置 → 通用 → 设备管理)**.
2. Generate `~/.config/claude-egress/Claude-Pinned-Proxy-17898.mobileconfig` (generate fresh UUIDs with `uuidgen`, validate with `plutil -lint`):
   ```xml
   <?xml version="1.0" encoding="UTF-8"?>
   <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
   <plist version="1.0">
   <dict>
     <key>PayloadContent</key>
     <array>
       <dict>
         <key>PayloadType</key>
         <string>com.anthropic.claudefordesktop</string>
         <key>PayloadVersion</key>
         <integer>1</integer>
         <key>PayloadIdentifier</key>
         <string>local.claude-safe-env.pinned-proxy-17898.desktop</string>
         <key>PayloadUUID</key>
         <string><UUID_INNER></string>
         <key>PayloadDisplayName</key>
         <string>Claude Residential Proxy (17898)</string>
         <key>egressProxyUrl</key>
         <string>http://127.0.0.1:17898</string>
       </dict>
     </array>
     <key>PayloadDescription</key>
     <string>Pins Claude Desktop (including auto-update relaunches and built-in Code tab) to local residential sidecar 127.0.0.1:17898.</string>
     <key>PayloadDisplayName</key>
     <string>Claude Residential Proxy (17898)</string>
     <key>PayloadIdentifier</key>
     <string>local.claude-safe-env.pinned-proxy-17898</string>
     <key>PayloadOrganization</key>
     <string>Local Setup</string>
     <key>PayloadRemovalDisallowed</key>
     <false/>
     <key>PayloadScope</key>
     <string>User</string>
     <key>PayloadType</key>
     <string>Configuration</string>
     <key>PayloadUUID</key>
     <string><UUID_OUTER></string>
     <key>PayloadVersion</key>
     <integer>1</integer>
   </dict>
   </plist>
   ```
3. Instruct the user to double-click the `.mobileconfig` and install it via **System Settings → General → Device Management**.
4. Verify in `~/Library/Logs/Claude/main.log` after launch:
   `[egress-proxy] pinned to fixed proxy at 127.0.0.1:17898; OS proxy settings ignored`.

### B. Optional Kernel-Level Firewall Kill-Switch (LuLu)

If the user runs **LuLu** (or wants a kernel-level kill-switch so `/Applications/Claude.app/*` physically cannot reach any IP/port other than `127.0.0.1:17898`):
- Configure 4 rules for `/Applications/Claude.app/*`:
  1. `BLOCK` `*:*`
  2. `BLOCK` `127.0.0.1:*`
  3. `BLOCK` `::1:*`
  4. `ALLOW` `127.0.0.1:17898`
- **Pitfall**: If LuLu already had rules from an older setup pointing to another port, `17898` will immediately fail with `net::ERR_PROXY_CONNECTION_FAILED` (zero packets reaching Mihomo) until the `ALLOW` rule is updated to `127.0.0.1:17898`.

### C. Claude Desktop Launcher (`~/.local/bin/claude-desktop`)

Uses the exact same pattern targeting `/Applications/Claude.app` (`com.anthropic.claudefordesktop`), passing:
- **MDM pre-flight guard (`ensure_no_mdm_hijack`)**: reads `/Library/Managed Preferences/${USER}/com.anthropic.claudefordesktop.plist` and `/Library/Managed Preferences/com.anthropic.claudefordesktop.plist` with `PlistBuddy`; if `egressProxyUrl` is set to anything other than `http://127.0.0.1:17898`, displays a critical alert and **aborts launch** (`return 1`).
- `open -na /Applications/Claude.app --env HTTP_PROXY=... --env HTTPS_PROXY=... --env ALL_PROXY=... --env NO_PROXY=... --env TZ=<TARGET_TZ> --env LANG=en_US.UTF-8 --env LC_ALL=en_US.UTF-8`
- `--args --proxy-server=http://127.0.0.1:17898 --proxy-bypass-list="localhost;127.0.0.1;::1;192.168.0.0/16;10.0.0.0/8;172.16.0.0/12" --lang=en-US --disable-quic`
- App-scoped `defaults write com.anthropic.claudefordesktop AppleLanguages -array "en-US"` and `WebRtcIPHandling -string "disable_non_proxied_udp"` + JXA update of `~/Library/Application Support/Claude/Preferences`.
- Running-instance check: if an unproxied `Claude.app` is already open, prompt to quit and relaunch with `17898`.

---

## Step 4.3 — Wrap Both Scripts into Signed Clickable `.app` Bundles

Create bundles in `~/Applications/` (Spotlight-searchable, Dock-pinnable):
- Filter out macOS LaunchServices `-psn_*` args in `Contents/MacOS/launcher`.
- Set `<key>LSUIElement</key><true/>` in `Info.plist` so the thin launcher exits cleanly without a stuck Dock icon.
- Copy `.icns`, strip extended attributes (`xattr -cr "$APP"`), sign (`codesign --force --deep --sign - "$APP"`), and **assert** `codesign --verify --deep --strict "$APP"`.
- **Mandatory cold test**: Quit Chrome Beta completely, run `open -W "$HOME/Applications/Claude 专用浏览器.app"`, and verify Chrome Beta spawns at `nice = 0` with `--proxy-server=http://127.0.0.1:17898`.

---

## Step 4.4 — Claude Code CLI & External Agent Workspaces (Orca / T3 Code / IDE)

1. Update `~/.claude/settings.json` `"env"` (preserve all user hooks/models/statusLine):
   ```json
   "env": {
     "HTTP_PROXY": "http://127.0.0.1:17898",
     "HTTPS_PROXY": "http://127.0.0.1:17898",
     "ALL_PROXY": "http://127.0.0.1:17898",
     "http_proxy": "http://127.0.0.1:17898",
     "https_proxy": "http://127.0.0.1:17898",
     "all_proxy": "http://127.0.0.1:17898",
     "NO_PROXY": "localhost,127.0.0.1,::1,.local,192.168.0.0/16,10.0.0.0/8,172.16.0.0/12",
     "no_proxy": "localhost,127.0.0.1,::1,.local,192.168.0.0/16,10.0.0.0/8,172.16.0.0/12",
     "DISABLE_TELEMETRY": "1"
   }
   ```
   - `NO_PROXY` ensures local MCP servers, Orca hooks (`ORCA_AGENT_HOOK_PORT`), and local dev servers bypass the proxy cleanly.
   - `DISABLE_TELEMETRY=1` is an officially supported privacy opt-out (`claude auth status` confirms `"analyticsDisabled": true`).
2. Install fail-closed wrapper `~/.local/bin/claude` (ensure `~/.local/bin` precedes `/opt/homebrew/bin` in `PATH`):
   - Verifies `127.0.0.1:17898` is listening (kickstarts once if needed; **exits 1** if still down so `claude` never leaks even if a caller swaps `CLAUDE_CONFIG_DIR`).
   - Exports all proxy variables + `DISABLE_TELEMETRY=1` and `exec`s the real binary (`/opt/homebrew/bin/claude`).
3. **Adversarial Verification**:
   - Run `claude -p hi --max-turns 1 --no-session-persistence` with dummy `ANTHROPIC_BASE_URL=https://proxy-precedence-check.invalid`, dummy `ANTHROPIC_API_KEY`, and parent `HTTPS_PROXY` pointing to a local spy TCP socket.
   - Assert spy socket receives **0 hits** and `127.0.0.1:17898` receives the `proxy-precedence-check.invalid:443` dial attempt.
4. **Note on External Workspaces (Orca / T3 Code / IDEs)**:
   - **Orca**: Orca's background Claude usage fetcher (`api.anthropic.com/api/oauth/usage`) reads `~/.claude/settings.json`'s `HTTP_PROXY`/`HTTPS_PROXY` and routes strictly via `fetchThroughProxy` (fail-closed if it cannot enforce the configured proxy). Its Claude Code sessions also pick up `~/.local/bin/claude` when `~/.local/bin` precedes `/opt/homebrew/bin` in `~/.zshenv` / `~/.zprofile` / `~/.zshrc`. **Caution**: Do NOT add a separate Orca-managed Claude profile with a blank `CLAUDE_CONFIG_DIR` unless its `settings.json` also sets `17898`.
   - **T3 Code**: T3's `claudeAgent` driver defaults to `binaryPath: "claude"` (resolving `~/.local/bin/claude` via `PATH`) and loads `settingSources: ["user", "project", "local"]` (reading `~/.claude/settings.json`) **only when custom `CLAUDE_CONFIG_DIR` (`homePath`) is left empty**. Keep `homePath` empty (or explicitly set `binaryPath` to `~/.local/bin/claude`), and copy any OAuth login link into the dedicated Claude browser.
   - Standalone tools with separate config directories (e.g., `~/.claude-science/`) do **not** read `~/.claude/settings.json` and must be bound separately or left unused.
   - Warn the user that large downloads run inside Claude Code's Bash tool (`pip`/`npm`/`git clone`) inherit the VPS proxy; download multi-hundred-MB artifacts or run heavy web scraping in a normal terminal instead so the residential IP stays clean and uncongested.
