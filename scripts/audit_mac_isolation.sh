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

echo "=== 7. Host System State (Should Remain Untouched) ==="
echo "  System time: $(date)"
echo "  System proxy: $(/usr/sbin/scutil --proxy | /usr/bin/awk '/HTTP(Enable|Proxy|Port)/{printf "%s=%s ", $1, $3}')"
echo ""
echo "Summary: FAILS=${FAILS}, WARNS=${WARNS}"
(( FAILS == 0 ))
