#!/bin/zsh
# Read-only security and host-isolation audit for a macOS Claude isolated environment.
# Usage: audit_mac_isolation.sh [EXPECTED_EGRESS_IP] [PROXY_PORT]
set -uo pipefail

EXPECTED_IP="${1:-}"
PROXY_PORT="${2:-17898}"
PROXY_URL="http://127.0.0.1:${PROXY_PORT}"
FAILS=0
WARNS=0

pass() { printf '[PASS] %s\n' "$1"; }
warn() { printf '[WARN] %s\n' "$1"; WARNS=$((WARNS + 1)); }
fail() { printf '[FAIL] %s\n' "$1"; FAILS=$((FAILS + 1)); }

echo "=== 1. Isolated Sidecar Proxy (127.0.0.1:${PROXY_PORT}) ==="
if /usr/bin/nc -z -G 1 127.0.0.1 "$PROXY_PORT" </dev/null >/dev/null 2>&1; then
  pass "Port 127.0.0.1:${PROXY_PORT} is listening"
  TRACE=$(/usr/bin/curl -4sS -x "$PROXY_URL" --max-time 10 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null || true)
  ACTUAL_IP=$(printf '%s\n' "$TRACE" | /usr/bin/awk -F= '$1=="ip"{print $2}')
  ACTUAL_LOC=$(printf '%s\n' "$TRACE" | /usr/bin/awk -F= '$1=="loc"{print $2}')
  if [[ -n "$ACTUAL_IP" ]]; then
    if [[ -n "$EXPECTED_IP" && "$ACTUAL_IP" != "$EXPECTED_IP" ]]; then
      fail "Egress IP mismatch: got ${ACTUAL_IP}, expected ${EXPECTED_IP}"
    else
      pass "Live egress IP: ${ACTUAL_IP} (loc=${ACTUAL_LOC:-?})"
    fi
  else
    fail "Could not fetch Cloudflare trace through ${PROXY_URL}"
  fi
  ANTH_CODE=$(/usr/bin/curl -4sS -x "$PROXY_URL" --max-time 10 -o /dev/null -w "%{http_code}" https://api.anthropic.com/ 2>/dev/null || echo "000")
  if [[ "$ANTH_CODE" != "000" ]]; then
    pass "api.anthropic.com reachable via ${PROXY_URL} (HTTP ${ANTH_CODE})"
  else
    fail "api.anthropic.com unreachable via ${PROXY_URL}"
  fi
  SIDECAR_PID=$(/usr/bin/pgrep -f "$HOME/.config/claude-egress/config.yaml" 2>/dev/null | /usr/bin/head -n 1 || true)
  if [[ -n "$SIDECAR_PID" ]]; then
    TUN_HIJACK=$(/usr/sbin/lsof -nP -a -p "$SIDECAR_PID" -i 2>/dev/null | /usr/bin/grep -E '198\.18\.|172\.(18|19)\.0\.1:' || true)
    if [[ -n "$TUN_HIJACK" ]]; then
      warn "Sidecar PID ${SIDECAR_PID} outbound traffic is captured by host TUN/Fake-IP (add interface-name: en0 and #en0 DNS in config.yaml)"
    else
      pass "Sidecar PID ${SIDECAR_PID} outbound sockets bypass host TUN/Fake-IP cleanly"
    fi
  fi
else
  fail "Isolated sidecar proxy 127.0.0.1:${PROXY_PORT} is NOT listening"
fi

echo "=== 2. Config Directory & Key Permissions ==="
EGRESS_DIR="$HOME/.config/claude-egress"
if [[ -d "$EGRESS_DIR" ]]; then
  DIR_PERM=$(stat -f '%Lp' "$EGRESS_DIR")
  [[ "$DIR_PERM" == "700" ]] && pass "$EGRESS_DIR permissions are 700" || warn "$EGRESS_DIR permissions are $DIR_PERM (recommend 700)"
  if [[ -f "$EGRESS_DIR/config.yaml" ]]; then
    CFG_PERM=$(stat -f '%Lp' "$EGRESS_DIR/config.yaml")
    [[ "$CFG_PERM" == "600" ]] && pass "config.yaml permissions are 600" || warn "config.yaml permissions are $CFG_PERM (recommend 600)"
  fi
else
  warn "$EGRESS_DIR does not exist"
fi

echo "=== 3. Claude Code CLI & Settings Hardening ==="
CLAUDE_PATH=$(command -v claude 2>/dev/null || true)
if [[ "$CLAUDE_PATH" == "$HOME/.local/bin/claude" ]]; then
  pass "claude resolves to fail-closed wrapper: $CLAUDE_PATH"
else
  warn "claude resolves to '${CLAUDE_PATH:-missing}' (wrapper $HOME/.local/bin/claude not first in PATH)"
fi

if [[ -f "$HOME/.claude/settings.json" ]]; then
  SETTINGS_CHECK=$(/usr/bin/python3 - "$HOME/.claude/settings.json" "$PROXY_URL" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
env = d.get("env") or {}
expected = sys.argv[2]
missing = [k for k in ("HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY") if env.get(k) != expected]
has_noproxy = "127.0.0.1" in str(env.get("NO_PROXY", ""))
has_notel = bool(env.get("DISABLE_TELEMETRY"))
print(f"missing={','.join(missing)}|noproxy={has_noproxy}|notel={has_notel}")
PY
)
  if [[ "$SETTINGS_CHECK" == "missing=|noproxy=True|notel=True" ]]; then
    pass "~/.claude/settings.json proxy, NO_PROXY, and DISABLE_TELEMETRY configured"
  else
    warn "~/.claude/settings.json incomplete: $SETTINGS_CHECK"
  fi
else
  warn "~/.claude/settings.json not found"
fi

echo "=== 4. App-Scoped WebRTC & Locale Isolation ==="
for bundle in com.google.Chrome.beta com.anthropic.claudefordesktop; do
  WRTC=$(/usr/bin/defaults read "$bundle" WebRtcIPHandling 2>/dev/null || echo "UNSET")
  if [[ "$WRTC" == "disable_non_proxied_udp" ]]; then
    pass "${bundle}: WebRtcIPHandling = disable_non_proxied_udp"
  else
    warn "${bundle}: WebRtcIPHandling is '${WRTC}' (expected disable_non_proxied_udp)"
  fi
done

for daily in com.google.Chrome com.microsoft.edgemac; do
  if /usr/bin/defaults read "$daily" AppleLanguages >/dev/null 2>&1; then
    warn "Daily browser ${daily} has custom AppleLanguages override"
  else
    pass "Daily browser ${daily} locale untouched"
  fi
done

echo "=== 5. Daily Browser Claude Extension Leak Check ==="
FOUND_EXT=0
for ext_path in \
  "$HOME/Library/Application Support/Google/Chrome/Default/Extensions/fcoeoabgfenejglbffodgkkbkcdhcgfn" \
  "$HOME/Library/Application Support/Microsoft Edge/Default/Extensions/fcoeoabgfenejglbffodgkkbkcdhcgfn"; do
  if [[ -d "$ext_path" ]]; then
    fail "Official Claude extension still installed in daily browser: $ext_path"
    FOUND_EXT=1
  fi
done
(( FOUND_EXT == 0 )) && pass "No official Claude extension found in daily Chrome/Edge"

echo "=== 6. Launcher App Signatures ==="
for app_path in "$HOME/Applications/"*Claude*.app; do
  [[ -d "$app_path" ]] || continue
  [[ "$(basename "$app_path")" == "Claude Code URL Handler.app" ]] && continue
  if /usr/bin/codesign --verify --deep --strict "$app_path" >/dev/null 2>&1; then
    pass "Valid signature: $(basename "$app_path")"
  else
    fail "Broken signature (run xattr -cr && codesign): $app_path"
  fi
done

echo "=== 7. Claude Desktop MDM Profile (egressProxyUrl) & Log Audit ==="
CUR_USER="${USER:-$(/usr/bin/id -un)}"
MDM_FOUND=0
for mdm_plist in \
  "/Library/Managed Preferences/${CUR_USER}/com.anthropic.claudefordesktop.plist" \
  "/Library/Managed Preferences/com.anthropic.claudefordesktop.plist"; do
  if [[ -r "$mdm_plist" ]]; then
    MDM_URL=$(/usr/libexec/PlistBuddy -c 'Print :egressProxyUrl' "$mdm_plist" 2>/dev/null || true)
    if [[ -n "$MDM_URL" ]]; then
      MDM_FOUND=1
      if [[ "$MDM_URL" == "$PROXY_URL" ]]; then
        pass "MDM profile pins Claude Desktop egressProxyUrl = ${MDM_URL} (${mdm_plist})"
      else
        fail "MDM profile hijacks Claude Desktop egressProxyUrl = ${MDM_URL} (overrides --proxy-server! Expected ${PROXY_URL})"
      fi
    fi
  fi
done
if (( MDM_FOUND == 0 )); then
  warn "No macOS MDM egressProxyUrl profile found for Claude Desktop (recommend installing one so auto-update relaunches stay locked to ${PROXY_URL})"
fi

CLAUDE_MAIN_LOG="$HOME/Library/Logs/Claude/main.log"
if [[ -r "$CLAUDE_MAIN_LOG" ]]; then
  LAST_PIN=$(/usr/bin/grep -E '\[egress-proxy\] pinned to' "$CLAUDE_MAIN_LOG" 2>/dev/null | /usr/bin/tail -n 1 || true)
  if [[ -n "$LAST_PIN" ]]; then
    if printf '%s\n' "$LAST_PIN" | /usr/bin/grep -q "127.0.0.1:${PROXY_PORT}"; then
      pass "Claude Desktop main.log latest [egress-proxy] pin matches 127.0.0.1:${PROXY_PORT}"
    else
      fail "Claude Desktop main.log latest [egress-proxy] pin mismatch: ${LAST_PIN}"
    fi
  fi
fi

echo "=== 8. Firewall (LuLu) & Live Socket Leak Audit ==="
LULU_RULES="/Library/Objective-See/LuLu/rules.plist"
if [[ -r "$LULU_RULES" ]]; then
  LULU_STATUS=$(/usr/bin/python3 - "$LULU_RULES" "$PROXY_PORT" <<'PY'
import plistlib, sys
rules_path, proxy_port = sys.argv[1], str(sys.argv[2])
try:
    with open(rules_path, "rb") as f:
        d = plistlib.load(f)
except Exception as e:
    print(f"WARN|Could not parse LuLu rules.plist: {e}")
    sys.exit(0)
objs = d.get("$objects", [])
def resolve(x, depth=0):
    if depth > 4: return repr(x)
    if isinstance(x, plistlib.UID): return resolve(objs[x.data], depth + 1)
    if isinstance(x, dict):
        if "NS.objects" in x: return [resolve(i, depth + 1) for i in x["NS.objects"]]
        if "NS.keys" in x: return {resolve(k, depth + 1): resolve(v, depth + 1) for k, v in zip(x["NS.keys"], x["NS.objects"])}
        return {k: resolve(v, depth + 1) for k, v in x.items() if k != "$class"}
    return x

allows, blocks = [], []
for o in objs:
    if isinstance(o, dict) and "path" in o:
        p = str(resolve(o["path"]))
        if "/Applications/Claude.app" in p:
            r = resolve(o)
            entry = (str(r.get("endpointAddr", "")), str(r.get("endpointPort", "")))
            if r.get("action") == 1:
                allows.append(entry)
            else:
                blocks.append(entry)

if not allows and not blocks:
    print("INFO|No LuLu rules specifically scoped to /Applications/Claude.app")
else:
    bad_allows = [f"{a}:{p}" for a, p in allows if not (a == "127.0.0.1" and p == proxy_port)]
    has_good_allow = ("127.0.0.1", proxy_port) in allows
    has_block_all = ("*", "*") in blocks
    has_block_loop = ("127.0.0.1", "*") in blocks
    if bad_allows:
        print(f"FAIL|LuLu allows Claude.app to non-sidecar endpoint(s): {', '.join(bad_allows)}")
    elif has_block_loop and not has_good_allow:
        print(f"FAIL|LuLu blocks 127.0.0.1:* for Claude.app without allowing 127.0.0.1:{proxy_port}")
    elif has_good_allow and has_block_all:
        print(f"PASS|LuLu firewall locks /Applications/Claude.app/* strictly to 127.0.0.1:{proxy_port}")
    elif has_good_allow:
        print(f"PASS|LuLu allows /Applications/Claude.app/* -> 127.0.0.1:{proxy_port}")
    else:
        print(f"WARN|LuLu rules for Claude.app present but incomplete: allows={allows} blocks={blocks}")
PY
)
  LULU_LEVEL="${LULU_STATUS%%|*}"
  LULU_MSG="${LULU_STATUS#*|}"
  case "$LULU_LEVEL" in
    PASS) pass "$LULU_MSG" ;;
    WARN) warn "$LULU_MSG" ;;
    FAIL) fail "$LULU_MSG" ;;
    *) echo "  [INFO] $LULU_MSG" ;;
  esac
fi

LIVE_PINNED=0
LIVE_BAD_WAN=0
LIVE_OTHER_LOOP=0
for pid in $(/usr/bin/pgrep -f '/Applications/Claude.app|ClaudeBrowserProfile|/opt/homebrew/bin/claude' 2>/dev/null || true); do
  PROC_NAME=$(/bin/ps -p "$pid" -o comm= 2>/dev/null | /usr/bin/awk -F/ '{print $NF}')
  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    [[ "$line" == *"(LISTEN)"* ]] && continue
    if [[ "$line" == *"UDP "* ]]; then
      fail "Live UDP socket on Claude process ${PROC_NAME} (PID ${pid}): ${line}"
      LIVE_BAD_WAN=$((LIVE_BAD_WAN + 1))
      continue
    fi
    REMOTE=$(printf '%s\n' "$line" | /usr/bin/awk '{for(i=1;i<=NF;i++) if($i ~ /->/) {split($i,a,"->"); print a[2]; exit}}')
    [[ -z "$REMOTE" ]] && continue
    if [[ "$REMOTE" == "127.0.0.1:${PROXY_PORT}" ]]; then
      LIVE_PINNED=$((LIVE_PINNED + 1))
    elif [[ "$REMOTE" == 127.0.0.1:* || "$REMOTE" == "[::1]:"* ]]; then
      warn "Live Claude process ${PROC_NAME} (PID ${pid}) connected to non-sidecar loopback ${REMOTE}"
      LIVE_OTHER_LOOP=$((LIVE_OTHER_LOOP + 1))
    else
      fail "Live Claude process ${PROC_NAME} (PID ${pid}) connected directly outside sidecar: ${REMOTE}"
      LIVE_BAD_WAN=$((LIVE_BAD_WAN + 1))
    fi
  done < <(/usr/sbin/lsof -nP -a -p "$pid" -i 2>/dev/null | /usr/bin/tail -n +2 || true)
done
if (( LIVE_BAD_WAN == 0 )); then
  if (( LIVE_PINNED > 0 )); then
    pass "Live Claude sockets verified: ${LIVE_PINNED} active connection(s) pinned to 127.0.0.1:${PROXY_PORT} (0 direct WAN/UDP leaks)"
  else
    echo "  [INFO] No active Claude Desktop / Dedicated Browser / CLI network sockets currently open"
  fi
fi

echo "=== 9. Host System State (Should Remain Untouched) ==="
echo "  System time: $(date)"
echo "  System proxy: $(/usr/sbin/scutil --proxy | /usr/bin/awk '/HTTP(Enable|Proxy|Port)/{printf "%s=%s ", $1, $3}')"
echo ""
echo "Summary: FAILS=${FAILS}, WARNS=${WARNS}"
(( FAILS == 0 ))
