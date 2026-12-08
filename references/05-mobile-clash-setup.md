# Phase 5 Reference — Mobile Setup (iOS Clash Plus / Mihomo & Android)

Provide a clean, zero-third-party mobile setup sharing the exact same `<EGRESS_IP>` as the host Mac.

---

## Key Mobile Constraints & Lessons Learned

1. **Never Use Online Subconverters**: Generate all mobile YAML files locally on the user's computer (`chmod 600`) and transfer via **AirDrop** or local file transfer. Pasting private VLESS+Reality credentials into public subscription converters leaks the dedicated residential IP.
2. **Do NOT Chain VLESS+Reality Through Airport Relays**: Many commercial airport servers sniff TLS SNI (`www.apple.com`) and hijack the destination IP, causing `REALITY authentication failed`. Connect mobile clients **directly** to `<INGRESS_IP>:443` (which is already low-latency and encrypted with Reality).
3. **Avoid iOS DNS Poisoning & UDP/53 Lockout (Critical!)**:
   - **Never** ship a standalone mobile YAML with only mainland plaintext DNS (`223.5.5.5`) + `GEOIP,CN,DIRECT` — mainland DNS returns GFW-poisoned IPs for overseas domains and breaks all overseas sites on iPhone.
   - **Never** put a blanket `NETWORK,UDP,REJECT` at rule #1 on an iOS TUN profile — it can block local UDP port `53` DNS queries!
   - **Always** use encrypted TCP DoH (`https://1.1.1.1/dns-query`, `https://8.8.8.8/dns-query`, domestic `https://223.5.5.5/dns-query` — **strip `#h3=true`** so DoH stays pure TCP), `respect-rules: true`, `sniffer: enable: true`, explicit Claude/Google/Cloudflare rules **before** `GEOIP,CN,DIRECT`, and targeted `AND,((NETWORK,UDP),(DST-PORT,443)),REJECT` (blocks QUIC without killing UDP/53 DNS!).
   - Use plain ASCII/Chinese node names without `\U` escape sequences for maximum iOS YAML parser compatibility.

---

## Step 5.1 — Generate Two Local YAML Profiles (`~/.config/claude-egress/mobile/`)

### Profile A: Standalone Residential-Only YAML (`claude-mobile-only-residential.yaml`)
Best for:
- Sensitive actions (initial mobile login, re-authentication, Cloudflare challenges, subscription checkout).
- Users who mainly use mobile VPN for Claude + search/email and want **zero IP mismatch** (domestic CN apps stay `DIRECT`; all overseas traffic uses `<EGRESS_IP>`).

```yaml
mixed-port: 7890
allow-lan: false
mode: rule
log-level: warning
ipv6: false
unified-delay: true
tcp-concurrent: true
dns:
  enable: true
  ipv6: false
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
  fake-ip-filter:
    - "+.lan"
    - "+.local"
    - "time.*.com"
    - "ntp.*.com"
  use-hosts: true
  respect-rules: true
  nameserver-policy:
    "geosite:cn,private":
      - https://223.5.5.5/dns-query
      - https://120.53.53.53/dns-query
    "geosite:!cn,!private":
      - https://1.1.1.1/dns-query
      - https://8.8.8.8/dns-query
  proxy-server-nameserver:
    - https://223.5.5.5/dns-query
    - https://120.53.53.53/dns-query
  default-nameserver:
    - https://120.53.53.53/dns-query
    - https://223.5.5.5/dns-query
  nameserver:
    - https://8.8.4.4/dns-query
    - https://8.8.8.8/dns-query
  fallback:
    - https://1.1.1.1/dns-query
    - https://8.8.8.8/dns-query
  fallback-filter:
    geoip: true
    geoip-code: CN
    ipcidr:
      - 240.0.0.0/4
      - 127.0.0.0/8
    domain:
      - "+.google.com"
      - "+.youtube.com"
      - "+.claude.ai"
      - "+.anthropic.com"
sniffer:
  enable: true
  parse-pure-ip: true
  override-destination: true
  sniff:
    TLS:
      ports: [443, 8443]
    HTTP:
      ports: [80, 8080-8880]
      override-destination: true
    QUIC:
      ports: [443]
  skip-domain:
    - "+.apple.com"
    - "+.wechat.com"
proxies:
  - name: "Residential-Claude"
    type: vless
    server: "<INGRESS_IP>"
    port: 443
    uuid: "<UUID>"
    network: tcp
    tls: true
    udp: false
    flow: xtls-rprx-vision
    servername: "www.apple.com"
    client-fingerprint: safari
    reality-opts:
      public-key: "<PUBLIC_KEY>"
      short-id: "<SHORT_ID>"
proxy-groups:
  - name: "Claude Fixed Residential"
    type: select
    disable-udp: true
    proxies:
      - "Residential-Claude"
rules:
  - "AND,((NETWORK,UDP),(DST-PORT,443)),REJECT"
  - "DOMAIN-SUFFIX,local,DIRECT"
  - "DOMAIN-SUFFIX,lan,DIRECT"
  - "DOMAIN-SUFFIX,localhost,DIRECT"
  - "IP-CIDR,127.0.0.0/8,DIRECT,no-resolve"
  - "IP-CIDR,10.0.0.0/8,DIRECT,no-resolve"
  - "IP-CIDR,172.16.0.0/12,DIRECT,no-resolve"
  - "IP-CIDR,192.168.0.0/16,DIRECT,no-resolve"
  - "DOMAIN-SUFFIX,anthropic.com,Claude Fixed Residential"
  - "DOMAIN-SUFFIX,claude.ai,Claude Fixed Residential"
  - "DOMAIN-SUFFIX,claude.com,Claude Fixed Residential"
  - "DOMAIN-SUFFIX,claude.app,Claude Fixed Residential"
  - "DOMAIN-SUFFIX,claudeusercontent.com,Claude Fixed Residential"
  - "DOMAIN-SUFFIX,claudemcpcontent.com,Claude Fixed Residential"
  - "DOMAIN-SUFFIX,google.com,Claude Fixed Residential"
  - "DOMAIN-SUFFIX,googleapis.com,Claude Fixed Residential"
  - "DOMAIN-SUFFIX,gstatic.com,Claude Fixed Residential"
  - "DOMAIN-SUFFIX,googleusercontent.com,Claude Fixed Residential"
  - "DOMAIN-SUFFIX,cloudflare.com,Claude Fixed Residential"
  - "GEOIP,CN,DIRECT"
  - "MATCH,Claude Fixed Residential"
```

### Profile B: Merged Daily-Airport + Claude-Split YAML (Optional)
If the user also streams heavy overseas video (YouTube 4K, etc.) on mobile and has a local Mihomo/Clash subscription YAML:
- Prepend the single `Residential-Claude` proxy and `Claude Fixed Residential` (`type: select`, `disable-udp: true`, containing **ONLY** `Residential-Claude` — fail-closed!).
- Prepend these rules at the very top of `rules:` (before airport rules):
  ```yaml
  - AND,((NETWORK,UDP),(DOMAIN-SUFFIX,anthropic.com)),REJECT
  - DOMAIN-SUFFIX,anthropic.com,Claude Fixed Residential
  - AND,((NETWORK,UDP),(DOMAIN-SUFFIX,claude.ai)),REJECT
  - DOMAIN-SUFFIX,claude.ai,Claude Fixed Residential
  - AND,((NETWORK,UDP),(DOMAIN-SUFFIX,claude.com)),REJECT
  - DOMAIN-SUFFIX,claude.com,Claude Fixed Residential
  - AND,((NETWORK,UDP),(DOMAIN-SUFFIX,claude.app)),REJECT
  - DOMAIN-SUFFIX,claude.app,Claude Fixed Residential
  - AND,((NETWORK,UDP),(DOMAIN-SUFFIX,claudeusercontent.com)),REJECT
  - DOMAIN-SUFFIX,claudeusercontent.com,Claude Fixed Residential
  - AND,((NETWORK,UDP),(DOMAIN-SUFFIX,claudemcpcontent.com)),REJECT
  - DOMAIN-SUFFIX,claudemcpcontent.com,Claude Fixed Residential
  ```
- Force `mode: rule`. Strip `#h3=true` from DoH entries if present.
- Remind the user to set their daily default airport group to a **non-restricted region (Japan / Singapore / US — NEVER Hong Kong!)** and verify their domestic direct group is set to `DIRECT`.

---

## Step 5.2 — Local Validation Before AirDrop

Always validate **every generated mobile YAML** on the Mac using an isolated temporary Mihomo instance before sending to the phone:
1. `mihomo -t` exits `0`.
2. Live `curl` via the temporary Mihomo confirms: `ipinfo.io` == `<EGRESS_IP>`, `google.com` == `204`, `accounts.google.com` == `302`, `claude.ai/login` responds cleanly, and a domestic site (`baidu.com`) goes `DIRECT` (`200`).

---

## Step 5.3 — Daily iPhone / Android Usage Discipline

Share this concise checklist with the user:
1. **Always use Rule Mode (`Rule`)**, never Global Mode (`Global`).
2. **Disable Background App Refresh for Claude**: iPhone Settings → Apps → Claude → Background App Refresh = **OFF**.
3. **Disable iCloud Private Relay** (if subscribed to iCloud+): prevents Safari from bypassing Clash Plus.
4. **Strict Toggle Order**:
   - Before disabling/switching VPN: **swipe-quit Claude App from app switcher first**, then turn off VPN.
   - Before opening Claude App: **enable Clash Plus and confirm the `VPN` badge appears**, then open Claude.
5. **Prefer Native Claude App** over mobile web browsers (avoids browser WebRTC leaks).
6. **Never switch to a shared airport node if the VPS temporarily goes offline** — fail-closed is protecting the account.
