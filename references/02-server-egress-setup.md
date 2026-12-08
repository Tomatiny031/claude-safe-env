# Phase 2 Reference — Server-Side Hard-Locked Egress Deployment

Deploy server-side forwarding so that:
1. Traffic is **cryptographically pinned** (SSH host key for Mac; VLESS + Reality public key + UUID for Mobile).
2. Outbound source IP is **hard-locked to `<EGRESS_IP>`** on TCP ports `80` and `443` only, with **UDP rejected**.
3. The server's `root` user, normal SSH, RDP, and existing workloads are **100% untouched**.
4. Every script includes an **atomic rollback trap** on failure.

> **Security Rule**: Never ask the user to paste their VPS `root` password into chat. Have the user log in via their own Terminal (`ssh root@<INGRESS_IP>`) or VPS web console, paste the generated script, and return only the non-secret summary output.

---

## Step 2.1 — Confirm Server Egress Routing (Run on VPS as `root`)

Before deploying, have the user run this read-only check on the VPS to verify `<EGRESS_IP>` is bound on the host interface and works as the outbound source:

```bash
ip -4 route show default
ip -4 addr show | grep -E 'inet '
curl -4fsS --noproxy '*' --max-time 6 https://www.cloudflare.com/cdn-cgi/trace | grep -E '^(ip|loc)='
curl -4fsS --noproxy '*' --interface "<EGRESS_IP>" --max-time 6 https://www.cloudflare.com/cdn-cgi/trace | grep -E '^(ip|loc)='
ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
cat /etc/ssh/ssh_host_ed25519_key.pub
```

Record:
- `<INGRESS_IP>`: The IP reachable on port `22` from the user's computer.
- `<EGRESS_IP>`: The confirmed residential/ISP IP returned by Cloudflare trace.
- `<SERVER_HOST_PUBKEY>`: The `ssh-ed25519 AAAA...` line (excluding comment).

---

## Step 2.2 — Generate Dedicated Local SSH Keypair (Run on User's Mac)

Create an isolated keypair strictly inside `~/.config/claude-egress/` (keeping the key inside Mihomo's `-d` directory satisfies Mihomo's `SAFE_PATHS` security check without touching `~/.ssh/config`):

```bash
umask 077
mkdir -p "$HOME/.config/claude-egress"
chmod 700 "$HOME/.config/claude-egress"
ssh-keygen -q -t ed25519 -N "" -C "claude-egress" \
  -f "$HOME/.config/claude-egress/vps_egress_ed25519"
cat "$HOME/.config/claude-egress/vps_egress_ed25519.pub"
```

Capture the printed public key as `<CLIENT_SSH_PUBKEY>`.

---

## Step 2.3 — Deploy `clash-egress` SSH + `nftables` Hard Lock (Run on VPS as `root`)

Substitute `<EGRESS_IP>`, `<INGRESS_IP>`, and `<CLIENT_SSH_PUBKEY>` before giving this script to the user.

Key properties:
- `Match User clash-egress ... Match all` isolates all SSH restrictions strictly to `clash-egress` (`root` and other users are unaffected).
- `nftables` table `inet clash_egress` matches only `meta skuid $egress_uid`: allows local DNS (`127.0.0.53/54:53`), blocks private/loopback/server IPs (SSRF protection), allows ONLY `ip saddr <EGRESS_IP> tcp dport { 80, 443 }`, and rejects everything else (including UDP, IPv6, and any fallback source IP).
- `AuthorizedKeysCommand` refuses SSH login if the `nftables` guard chains are missing (fail-closed!).

```bash
bash -s <<'CLASH_EGRESS_SETUP'
set -Eeuo pipefail

EGRESS_IP="<EGRESS_IP>"
INGRESS_IP="<INGRESS_IP>"
CLIENT_PUBKEY="<CLIENT_SSH_PUBKEY>"

account="clash-egress"
nft_conf="/etc/clash-egress.nft"
unit="/etc/systemd/system/clash-egress-guard.service"
ssh_conf="/etc/ssh/sshd_config.d/70-clash-egress.conf"
key_file="/etc/ssh/clash-egress.pub"
key_helper="/usr/local/libexec/clash-egress-key"

for path in "$nft_conf" "$unit" "$ssh_conf" "$key_file" "$key_helper"; do
  if [[ -e "$path" || -L "$path" ]]; then
    echo "Stopped: path already exists: $path"; exit 1
  fi
done
if id "$account" >/dev/null 2>&1 || nft list table inet clash_egress >/dev/null 2>&1; then
  echo "Stopped: account or nftables table already exists"; exit 1
fi
/usr/sbin/sshd -t

rollback() {
  code=$?
  if (( code )); then
    rm -f "$ssh_conf" "$key_file" "$key_helper"
    systemctl reload ssh >/dev/null 2>&1 || true
    systemctl disable --now clash-egress-guard.service >/dev/null 2>&1 || true
    nft delete table inet clash_egress >/dev/null 2>&1 || true
    rm -f "$nft_conf" "$unit"
    systemctl daemon-reload || true
    userdel "$account" >/dev/null 2>&1 || true
    echo "Rolled back after error $code"
  fi
}
trap rollback EXIT

useradd --system --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin "$account"
egress_uid=$(id -u "$account")

cat >"$nft_conf" <<EOF
add table inet clash_egress
flush table inet clash_egress
table inet clash_egress {
  chain output {
    type filter hook output priority -5; policy accept;
    meta skuid $egress_uid jump restricted
  }
  chain restricted {
    ip daddr { 127.0.0.53, 127.0.0.54 } udp dport 53 accept
    ip daddr { 127.0.0.53, 127.0.0.54 } tcp dport 53 accept
    ip daddr { 0.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 127.0.0.0/8, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16, 224.0.0.0/4, 240.0.0.0/4, ${EGRESS_IP}, ${INGRESS_IP} } counter reject
    ip saddr ${EGRESS_IP} tcp dport { 80, 443 } counter accept
    counter reject
  }
}
EOF
nft -c -f "$nft_conf"

cat >"$unit" <<'EOF'
[Unit]
Description=Fixed IPv4 egress guard for Clash SSH forwarding account
After=nftables.service
Before=ssh.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/sbin/nft -f /etc/clash-egress.nft

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now clash-egress-guard.service

install -d -m 0755 /usr/local/libexec
printf 'restrict,port-forwarding %s\n' "$CLIENT_PUBKEY" >"$key_file"

cat >"$key_helper" <<'EOF'
#!/bin/sh
set -eu
/usr/sbin/nft list chain inet clash_egress output >/dev/null 2>&1
/usr/sbin/nft list chain inet clash_egress restricted >/dev/null 2>&1
exec /usr/bin/cat /etc/ssh/clash-egress.pub
EOF
chmod 0755 "$key_helper"
chmod 0644 "$nft_conf" "$unit" "$key_file"

cat >"$ssh_conf" <<'EOF'
Match User clash-egress
    AuthenticationMethods publickey
    PubkeyAuthentication yes
    PasswordAuthentication no
    KbdInteractiveAuthentication no
    AuthorizedKeysFile none
    AuthorizedKeysCommand /usr/local/libexec/clash-egress-key
    AuthorizedKeysCommandUser root
    AllowTcpForwarding local
    AllowStreamLocalForwarding no
    PermitOpen *:80 *:443
    PermitTTY no
    PermitTunnel no
    MaxSessions 0
    X11Forwarding no
    AllowAgentForwarding no
Match all
EOF
chmod 0644 "$ssh_conf"
/usr/sbin/sshd -t
systemctl reload ssh

# Self-verify egress IP and source-IP enforcement
actual=$(runuser -u "$account" -- curl -4fsS --noproxy '*' --max-time 8 https://www.cloudflare.com/cdn-cgi/trace | sed -n 's/^ip=//p')
[[ "$actual" == "$EGRESS_IP" ]]
if [[ "$INGRESS_IP" != "$EGRESS_IP" ]]; then
  if runuser -u "$account" -- curl -4fsS --noproxy '*' --interface "$INGRESS_IP" --max-time 3 https://www.cloudflare.com/cdn-cgi/trace >/dev/null 2>&1; then
    echo "ERROR: Wrong source IP passed!"; exit 1
  fi
fi
printf 'CLASH_EGRESS_READY source=%s uid=%s\n' "$actual" "$egress_uid"
CLASH_EGRESS_SETUP
```

---

## Step 2.4 — Optional: Deploy Mobile `sing-box` VLESS + Reality (Run on VPS as `root`)

Mobile Clash/Mihomo clients (iOS Clash Plus, Stash, Shadowrocket, Android FlClash) rarely support SSH-key outbounds cleanly. Deploy an isolated, unprivileged `sing-box` service on TCP `443` alongside `clash-egress`.

First probe TCP `443` from the user's host to confirm the VPS cloud firewall allows `443` (`ConnectionRefusedError` = port passes firewall and is free to bind; `Timeout` = open `443` in cloud security group first).

Substitute `<INGRESS_IP>`, `<EGRESS_IP>`, and the latest stable `sing-box` `v1.12+` release tag (verify via GitHub releases API before generating; `sing-box` `v1.12–1.14+` uses `dns.servers[].type: "local"`, `domain_resolver`, and `route.rules[].action: "reject"` — **never** use deprecated `domain_strategy` or empty-matcher rules!).

```bash
bash -s <<'MOBILE_EGRESS_SETUP'
set -Eeuo pipefail

VER="<SING_BOX_VER>"       # e.g., 1.14.8 (check latest stable release)
INGRESS_IP="<INGRESS_IP>"
EGRESS_IP="<EGRESS_IP>"
USER_NAME="singbox-mobile"
BIN="/usr/local/bin/sing-box"
CONF_DIR="/etc/sing-box"
CONF="$CONF_DIR/config.json"
UNIT="/etc/systemd/system/sing-box-mobile.service"
SNI="www.apple.com"
PORT=443

if ss -Hlt | awk '{print $4}' | grep -Eq "(^|:)${PORT}$"; then
  echo "Stopped: port ${PORT} already in use"; exit 1
fi
if systemctl is-active --quiet sing-box-mobile 2>/dev/null || [[ -e "$CONF" ]]; then
  echo "Stopped: sing-box-mobile or $CONF already exists"; exit 1
fi

TMPDIR=$(mktemp -d)
rollback() {
  code=$?
  rm -rf "$TMPDIR"
  if (( code )); then
    systemctl disable --now sing-box-mobile >/dev/null 2>&1 || true
    rm -f "$UNIT" "$CONF" "$BIN"
    rmdir "$CONF_DIR" >/dev/null 2>&1 || true
    systemctl daemon-reload >/dev/null 2>&1 || true
    userdel "$USER_NAME" >/dev/null 2>&1 || true
    echo "Failed (exit=$code); rolled back cleanly."
  fi
}
trap rollback EXIT

ARCH=$(dpkg --print-architecture)
case "$ARCH" in
  amd64|arm64) ;;
  *) echo "Unsupported arch: $ARCH"; exit 1 ;;
esac

curl -fL --retry 3 --connect-timeout 15 \
  "https://github.com/SagerNet/sing-box/releases/download/v${VER}/sing-box-${VER}-linux-${ARCH}.tar.gz" \
  -o "$TMPDIR/sb.tar.gz"
tar -xzf "$TMPDIR/sb.tar.gz" -C "$TMPDIR"
install -m 0755 "$TMPDIR/sing-box-${VER}-linux-${ARCH}/sing-box" "$BIN"

id "$USER_NAME" >/dev/null 2>&1 || useradd --system --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin "$USER_NAME"
UUID=$("$BIN" generate uuid)
KEYPAIR=$("$BIN" generate reality-keypair)
PRIV_KEY=$(printf '%s\n' "$KEYPAIR" | awk '/PrivateKey:/{print $2}')
PUB_KEY=$(printf '%s\n' "$KEYPAIR" | awk '/PublicKey:/{print $2}')
SHORT_ID=$("$BIN" generate rand --hex 8)

install -d -m 0750 -o root -g "$USER_NAME" "$CONF_DIR"
cat >"$CONF" <<EOF
{
  "log": { "level": "warn", "timestamp": true },
  "dns": {
    "strategy": "ipv4_only",
    "servers": [{ "tag": "local-dns", "type": "local" }]
  },
  "inbounds": [
    {
      "type": "vless",
      "tag": "vless-reality-in",
      "listen": "0.0.0.0",
      "listen_port": ${PORT},
      "users": [{ "uuid": "${UUID}", "flow": "xtls-rprx-vision" }],
      "tls": {
        "enabled": true,
        "server_name": "${SNI}",
        "reality": {
          "enabled": true,
          "handshake": { "server": "${SNI}", "server_port": 443 },
          "private_key": "${PRIV_KEY}",
          "short_id": ["${SHORT_ID}"]
        }
      }
    }
  ],
  "outbounds": [
    {
      "type": "direct",
      "tag": "direct-egress",
      "inet4_bind_address": "${EGRESS_IP}",
      "domain_resolver": { "server": "local-dns", "strategy": "ipv4_only" }
    }
  ],
  "route": {
    "auto_detect_interface": false,
    "default_domain_resolver": { "server": "local-dns", "strategy": "ipv4_only" },
    "rules": [
      { "network": "udp", "action": "reject" },
      { "ip_is_private": true, "action": "reject" },
      { "ip_version": 6, "action": "reject" },
      { "port": [80, 443], "invert": true, "action": "reject" }
    ],
    "final": "direct-egress"
  }
}
EOF
chown root:"$USER_NAME" "$CONF"
chmod 0640 "$CONF"
"$BIN" check -c "$CONF"

cat >"$UNIT" <<'EOF'
[Unit]
Description=sing-box VLESS-Reality mobile egress
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=singbox-mobile
Group=singbox-mobile
ExecStart=/usr/local/bin/sing-box run -c /etc/sing-box/config.json
Restart=on-failure
RestartSec=3s
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=true

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now sing-box-mobile
sleep 1
systemctl is-active --quiet sing-box-mobile

# Print ONLY client parameters (never print PRIV_KEY)
printf '\n=== DEPLOY_OK ===\n'
printf 'SERVER=%s\nPORT=%s\nUUID=%s\nPUBLIC_KEY=%s\nSHORT_ID=%s\nSNI=%s\n' \
  "$INGRESS_IP" "$PORT" "$UUID" "$PUB_KEY" "$SHORT_ID" "$SNI"
MOBILE_EGRESS_SETUP
```
