# claude-safe-env

An agent skill for setting up, hardening, and auditing a **strictly isolated, fail-closed, multi-device Claude environment** backed by a dedicated residential/ISP IP — **without touching or breaking your daily proxy software** (Clash Verge, Surge, Mihomo, Shadowrocket, etc.) or other AI tools (Codex, Antigravity).

> **核心定位**：把从挑选/验证住宅 ISP VPS、服务器端源 IP 硬锁、本机独立小代理（零整机影响）、独立专用浏览器 / 桌面端 / Claude Code（含 Orca、T3 Code 等外部工作区）防绕过加固，到 iPhone Clash Plus 移动配置与清痕审查的整套实测流程，封装为跨 Agent 可复用的标准 Skill。

---

## Features / 核心特性

- **Zero Host Blast Radius（零整机影响）**：绝不修改主 Clash 模式、系统代理、TUN 或全局 UDP；为 Claude 单独运行本机 `127.0.0.1:17898` 独立后台服务，日常切换 Clash Verge / Surge / 其他代理客户端或节点时，Claude、Codex、Antigravity 均不断连。
- **Fail-Closed Everywhere（全链路断线即停）**：Mac 端用 `clash-egress` SSH + `nftables` UID 级源 IP 硬锁 + Host Key 校验，手机端用 `sing-box` VLESS + Reality 纯 TCP 443 + 源 IP 绑定；服务器离线或 IP 变动时直接断网，绝不回落到本机 IP 或共享机场。
- **Battle-Tested macOS & iOS Hardening（固化所有真实坑位修复）**：
  - 使用独立 Bundle ID 的 **Google Chrome Beta**，彻底解决与日常 Chrome / Edge 抢焦点、撞图标问题；
  - 屏蔽 Chrome 后台组件下载（避免 170 MB 更新打满小带宽 VPS）与 `zsh BG_NICE` 降权；
  - 用 macOS 官方 App 级策略 `WebRtcIPHandling=disable_non_proxied_udp` 真正封死 WebRTC UDP 泄露；
  - `.app` 启动器采用原生 JXA（避免 LaunchServices 下 `/usr/bin/python3` `posix_spawn` 崩溃）与 `xattr -cr` 签名校验；
  - 仅在专用浏览器/桌面端进程内设置匹配出口国家的时区与英文语言，**不改动 macOS 全局时间与语言**；
  - 支持 Claude 桌面端 **三层锁死**（macOS MDM 描述文件 `egressProxyUrl=17898` 抵御自动更新重启 + LuLu 内核级防火墙仅放行 `17898` + 启动器防劫持熔断），并在自检脚本中自动核验 MDM、LuLu 规则、物理网卡绕过 TUN 与实连套接字；
  - 本机 `17898` 侧车绑定物理网卡出站（`interface-name` + 绑定网卡的直连 DNS），即使宿主机日常 TUN 代理在休眠唤醒后卡死或 Fake-IP 异常，Claude 依然稳连不断；
  - 内置 **零重装换服迁移 SOP**（换新服务器时本机 90% 配置零改动，只需部署新机 + 替换 `config.yaml` 与手机 YAML）；
  - 修复 iOS 独立配置被国内 DNS 污染及全局 UDP 规则误杀 `UDP/53` 的问题。
- **Phased Guided Workflow（Phase 0 → Phase 7）**：每阶段均含明确的「引导用户操作 → 实测验收 → 通过才进入下一步」卡点；账号与付费订阅环节引导用户自行选择官方合规渠道。

---

## Directory Structure

```text
claude-safe-env/
├── SKILL.md                             # Main phased orchestration playbook (Phase 0–7)
├── references/
│   ├── 01-vps-ip-and-account-guide.md   # Residential ISP VPS selection, IP verification & account hygiene
│   ├── 02-server-egress-setup.md        # Rollback-safe VPS scripts (SSH+nftables & sing-box VLESS+Reality)
│   ├── 03-mac-isolated-sidecar.md       # Standalone Mihomo 17898 sidecar, LaunchAgent & 4-point verification
│   ├── 04-mac-clients-hardening.md      # Chrome Beta, Desktop launcher, Claude Code/Orca fail-closed wrapper
│   ├── 05-mobile-clash-setup.md         # iOS Clash Plus / Mihomo local YAMLs, DoH & mobile usage discipline
│   ├── 06-audit-and-trace-cleanup.md    # Extension leak check, OAuth default-browser trap & trace cleanup
│   └── 07-server-migration.md           # Zero-reinstall VPS migration SOP & dual-IP cutover checklist
└── scripts/
    ├── verify_ip_purity.py              # Zero-dependency IP ASN/hosting/proxy & egress verifier
    └── audit_mac_isolation.sh           # Read-only macOS isolation & hardening audit script
```

---

## Installation / 安装方法

Clone directly into your agent's global skills directory:

- **Cross-agent universal (`~/.agents/skills/`)** — works with Codex, Antigravity, Claude Code, etc.:
  ```bash
  git clone https://github.com/Tomatiny031/claude-safe-env.git ~/.agents/skills/claude-safe-env
  ```
- **Claude Code (`~/.claude/skills/`)**:
  ```bash
  git clone https://github.com/Tomatiny031/claude-safe-env.git ~/.claude/skills/claude-safe-env
  ```
- **Antigravity (`~/.gemini/config/skills/`)**:
  ```bash
  git clone https://github.com/Tomatiny031/claude-safe-env.git ~/.gemini/config/skills/claude-safe-env
  ```

---

## Usage / 如何使用

After installing, start a conversation in your agent and prompt:

> 用 `claude-safe-env` 帮我从头配置一套隔离、安全、不影响电脑其他软件的 Claude 使用环境。

Or run the bundled read-only diagnostic scripts directly:

```bash
# 1. Verify an egress IP (and optional live local proxy)
python3 scripts/verify_ip_purity.py <YOUR_EGRESS_IP> --proxy http://127.0.0.1:17898

# 2. Audit an existing macOS isolated setup
bash scripts/audit_mac_isolation.sh <YOUR_EGRESS_IP> 17898
```

---

## License

[MIT](LICENSE)
