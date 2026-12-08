# Phase 1 Reference — Residential/ISP Server, IP Verification & Account Hygiene

Use this guide when onboarding a user who needs to choose, verify, or evaluate their fixed egress IP and account/subscription approach before deploying anything.

---

## 1. Static Residential Proxy vs. Dedicated Residential/ISP VPS

Help the user understand the two main ways to obtain a fixed non-datacenter egress IP:

| Dimension | Dedicated Residential/ISP VPS (Recommended when available) | Commercial Static Residential Proxy (e.g., proxy resellers) |
|---|---|---|
| **Control & Exclusivity** | Full root server; dedicated IP not shared with random buyers | Often shared subnets or recycled IPs with unknown abuse history |
| **Security & Hardening** | Can run SSH `nftables` source-IP lock + VLESS-Reality for mobile | Limited to vendor's HTTP/SOCKS5 endpoint; credentials exposed to vendor |
| **Resource Requirements** | Minimal! Proxy forwarding uses ~20–30 MB RAM & <2% CPU (1 vCPU / 1 GB RAM is plenty) | N/A |
| **Bandwidth vs. Traffic** | Unlimited traffic at 5 Mbps (~600 KB/s) is ample for Claude text/code; avoid wasting money upgrading CPU/RAM | Frequently metered per GB or high recurring IP fees |

**When to avoid buying another residential proxy**: If the user's existing VPS egress IP already passes ASN/ISP purity checks (`hosting: false`, `proxy: false`, clean trust score, Anthropic-supported region), advise them **not** to waste money buying a separate static residential proxy or switching countries after account setup.

---

## 2. Provisioning Guidance (What to Tell the User to Buy/Confirm)

If the user has not provisioned a server yet, guide them to check these five items with their VPS provider before purchasing:
1. **Supported Region**: Must be an Anthropic-supported country/region (e.g., South Korea, Japan, Singapore, US, UK, Germany — **never** mainland China, Hong Kong, Macau, or restricted territories).
2. **ISP / Residential IP Type**: Confirm the outbound IP is registered under a local telecom/ISP ASN (not AWS/GCP/DigitalOcean/Vultr datacenter ranges).
3. **Dual-IP Architecture (Common on Asia Optimized VPSes)**:
   - `<INGRESS_IP>`: China-optimized or low-latency IP used for SSH / client entry.
   - `<EGRESS_IP>`: Residential/ISP IP used as the server's outbound source address.
   - Verify **from inside the server** which IP external sites actually see (`curl -4s https://www.cloudflare.com/cdn-cgi/trace | grep ^ip=`).
4. **OS & Specs**: Ubuntu 24.04 LTS (or Debian 12); `1–2 vCPU`, `1–2 GB RAM`, `5+ Mbps` bandwidth, preferably **unlimited traffic** so usage never hits a surprise cap.
5. **Port Reachability**: Confirm `<INGRESS_IP>` allows inbound TCP `22` (for Mac SSH egress) and TCP `443` (if mobile VLESS+Reality is desired).

---

## 3. Verifying IP Purity (Mandatory Before Account Login)

Run the bundled read-only script from the user's machine:

```bash
python3 scripts/verify_ip_purity.py <EGRESS_IP>
```

Check all five criteria:
- **Country**: Officially supported by Anthropic.
- **RDAP / ASN**: Belongs to a legitimate regional ISP / telecom network.
- **Flags (`ip-api`)**: `hosting: false`, `proxy: false`.
- **Anthropic Reachability**: Once server forwarding is live, confirm `https://api.anthropic.com/` and `https://claude.ai/login` respond cleanly over `<EGRESS_IP>`.
- **Browser Purity Check (Phase 7)**: Have the user open `https://ip.net.coffee/claude/` and `https://scamalytics.com/ip/<EGRESS_IP>` inside the dedicated browser to verify trust score, ISP classification, DNS, and WebRTC status.

---

## 4. Account Hygiene & Compliant Subscription Guidance

Communicate these principles clearly and neutrally — **never fabricate billing addresses, never recommend gray-market account sellers, and never instruct the user to bypass payment/KYC checks**:

1. **One Fixed IP = One Main Account**:
   - Once the user settles on `<EGRESS_IP>`, use it exclusively for **one** main Claude account across Mac Web, Desktop, CLI, and Mobile.
   - Do **not** test-register extra throwaway accounts or log into previously banned accounts from this IP — combining an existing account or banned-account touch with a fresh signup frequently triggers Persona KYC or account suspension.
2. **Self-Registered Account & Official Subscription Channels**:
   - Guide the user to register with their own clean email and **independently research and use official, compliant subscription channels** (such as direct official billing with a valid personal payment method, or official Apple App Store / Google Play in-app subscriptions under their own legitimate regional store account).
   - Remind them to keep order receipts/records in case support or refund assistance is ever needed.
   - If using mobile in-app billing, note that **sales tax** in certain regions may add 6%–10% on top of the base subscription price, and warn against clicking "Restore Purchases" if an earlier banned account was subscribed under the same store account.
3. **Renewal & IP Preservation**:
   - Losing a clean residential IP to an accidental VPS expiration forces an IP change later. Immediately advise the user to enable **auto-renewal + low-balance notifications** in their VPS console and set a calendar reminder **5 days before expiry**.
