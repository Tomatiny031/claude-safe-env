#!/usr/bin/env python3
"""Verify IP residential/ISP purity (RDAP, ip-api, ipinfo) and optional proxy egress match.

Zero external dependencies (Python 3 standard library only).
"""

import argparse
import ipaddress
import json
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path


def fetch_json(url: str, timeout: float = 10.0) -> dict:
    req = urllib.request.Request(
        url,
        headers={"User-Agent": "claude-safe-env-check/1.0", "Accept": "application/json"},
    )
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read().decode("utf-8", "replace"))


def check_rdap(ip: str) -> dict:
    try:
        data = fetch_json(f"https://rdap.org/ip/{ip}", timeout=10.0)
        entities = []
        for ent in data.get("entities", []):
            vcard = ent.get("vcardArray") or ["", []]
            names = [
                str(item[3])
                for item in vcard[1]
                if isinstance(item, list) and len(item) > 3 and item[0] in ("fn", "org")
            ]
            if names:
                entities.append({"roles": ent.get("roles", []), "names": names[:3]})
        return {
            "ok": True,
            "name": data.get("name"),
            "country": data.get("country"),
            "startAddress": data.get("startAddress"),
            "endAddress": data.get("endAddress"),
            "entities": entities[:4],
        }
    except Exception as exc:
        return {"ok": False, "error": f"{type(exc).__name__}: {exc}"}


def check_ip_api(ip: str) -> dict:
    fields = "status,message,country,countryCode,regionName,city,timezone,isp,org,as,asname,mobile,proxy,hosting"
    try:
        data = fetch_json(f"http://ip-api.com/json/{ip}?fields={fields}", timeout=10.0)
        return {"ok": data.get("status") == "success", **data}
    except Exception as exc:
        return {"ok": False, "error": f"{type(exc).__name__}: {exc}"}


def check_ipinfo(ip: str) -> dict:
    try:
        data = fetch_json(f"https://ipinfo.io/{ip}/json", timeout=10.0)
        return {
            "ok": True,
            "country": data.get("country"),
            "region": data.get("region"),
            "city": data.get("city"),
            "org": data.get("org"),
            "timezone": data.get("timezone"),
        }
    except Exception as exc:
        return {"ok": False, "error": f"{type(exc).__name__}: {exc}"}


def check_proxy_egress(proxy_url: str, expected_ip: str) -> dict:
    out = {"proxy": proxy_url, "expected_ip": expected_ip}
    t0 = time.monotonic()
    r = subprocess.run(
        [
            "curl", "-4sS", "-x", proxy_url, "--max-time", "12",
            "https://www.cloudflare.com/cdn-cgi/trace",
        ],
        capture_output=True, text=True, check=False,
    )
    out["trace_ms"] = round((time.monotonic() - t0) * 1000)
    if r.returncode != 0:
        out["ok"] = False
        out["error"] = r.stderr.strip()[:200]
        return out
    kv = dict(line.split("=", 1) for line in r.stdout.splitlines() if "=" in line)
    out["actual_ip"] = kv.get("ip")
    out["loc"] = kv.get("loc")
    out["colo"] = kv.get("colo")
    out["ip_match"] = out["actual_ip"] == expected_ip

    endpoints = {}
    for label, url in [
        ("api.anthropic.com", "https://api.anthropic.com/"),
        ("claude.ai/login", "https://claude.ai/login"),
    ]:
        t1 = time.monotonic()
        r2 = subprocess.run(
            [
                "curl", "-4sS", "-x", proxy_url, "--max-time", "12",
                "-o", "/dev/null", "-w", "%{http_code}", url,
            ],
            capture_output=True, text=True, check=False,
        )
        endpoints[label] = {
            "rc": r2.returncode,
            "http": r2.stdout.strip(),
            "ms": round((time.monotonic() - t1) * 1000),
        }
    out["anthropic"] = endpoints
    out["ok"] = bool(
        out["ip_match"]
        and endpoints["api.anthropic.com"]["rc"] == 0
        and endpoints["claude.ai/login"]["rc"] == 0
    )
    return out


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Check IP ASN/ISP residential purity and optional proxy egress match."
    )
    parser.add_argument("ip", help="Candidate public IPv4 egress address to verify")
    parser.add_argument(
        "--proxy",
        help="Optional local HTTP proxy URL (e.g. http://127.0.0.1:17898) to test live egress",
    )
    parser.add_argument("--output", help="Optional path to write full JSON report")
    args = parser.parse_args()

    try:
        addr = ipaddress.ip_address(args.ip)
        if not addr.is_global:
            print(f"ERROR: {args.ip} is not a public routable IP address.", file=sys.stderr)
            return 1
    except ValueError:
        print(f"ERROR: Invalid IP address: {args.ip}", file=sys.stderr)
        return 1

    report = {
        "ip": args.ip,
        "rdap": check_rdap(args.ip),
        "ip_api": check_ip_api(args.ip),
        "ipinfo": check_ipinfo(args.ip),
    }
    if args.proxy:
        report["proxy_check"] = check_proxy_egress(args.proxy, args.ip)

    if args.output:
        out_path = Path(args.output)
        out_path.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        print(f"Report written to: {out_path}")

    api = report["ip_api"]
    info = report["ipinfo"]
    rdap = report["rdap"]
    print(f"IP:       {args.ip}")
    print(f"Country:  {api.get('country') or info.get('country') or rdap.get('country')} ({api.get('city') or info.get('city')})")
    print(f"Timezone: {api.get('timezone') or info.get('timezone')}")
    print(f"ISP/ASN:  {api.get('isp')} | {api.get('as') or info.get('org')}")
    print(f"Flags:    hosting={api.get('hosting')} | proxy={api.get('proxy')} | mobile={api.get('mobile')}")

    warnings = []
    if api.get("hosting") is True:
        warnings.append("Flagged as datacenter/hosting IP")
    if api.get("proxy") is True:
        warnings.append("Flagged as known proxy/VPN IP")
    if (api.get("countryCode") or info.get("country")) in ("CN", "HK", "MO", "RU", "BY", "KP", "IR", "SY"):
        warnings.append("Country/region is restricted for Claude")

    if "proxy_check" in report:
        pc = report["proxy_check"]
        print(
            f"Proxy:    actual_ip={pc.get('actual_ip')} match={pc.get('ip_match')} "
            f"loc={pc.get('loc')} trace={pc.get('trace_ms')}ms"
        )
        if not pc.get("ok"):
            warnings.append(f"Live proxy check failed: {pc.get('error') or 'IP mismatch or unreachable'}")

    if warnings:
        print("STATUS:   WARN/FAIL -> " + "; ".join(warnings))
        return 1
    print("STATUS:   PASS (non-hosting ISP IP; verify browser trust score at https://ip.net.coffee/claude/)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
