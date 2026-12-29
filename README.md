# NetRadar

[![Version](https://img.shields.io/badge/Version-1.4.0-00e5ff?style=for-the-badge)](CHANGELOG.md)
[![License: MIT](https://img.shields.io/badge/License-MIT-22c55e?style=for-the-badge)](LICENSE)
[![Buy Me A Coffee](https://img.shields.io/badge/Buy_Me_A_Coffee-Support_Development-FFDD00?style=for-the-badge&logo=buy-me-a-coffee&logoColor=black)](https://buymeacoffee.com/ozdil)

> **Ultra-fast, minimalist, and secure local network scanner and device radar for Omarchy Linux.**

Built natively with **Quickshell (QML)** and a hardened **Rust Engine (`netradar-engine`)**, NetRadar discovers and monitors devices on your local Wi-Fi and Ethernet networks with zero root privileges, instant manufacturer identification, and full Omarchy 4.6 dynamic theming.

![NetRadar Preview](preview.png)

---

## Features

- **Sub-Second Discovery with Zero Root / No Setuid:**
  - Operates completely unprivileged using kernel neighbor tables (`ip -j neigh`, `ip -j route`, `ip -j -4 addr`), bounded mDNS UDP sweeps on `/24`-`/30` local subnets, and bounded POSIX reverse DNS resolution.
  - No dangerous raw packet drivers or elevated setuid binaries.
- **Instant Hardware Manufacturer (OUI) Identification:**
  - Embedded high-speed MAC prefix lookup table.
  - Automatically identifies and categorizes devices: Apple, Samsung, Intel, Google, Xiaomi, Huawei, Amazon, Raspberry Pi, Espressif (IoT), TP-Link, MikroTik, Cisco, VMware, etc.
- **Omarchy 4.6 / Qt 6.12 Dynamic Theme Awareness:**
  - Top bar widget uses qualified `Commons.Color.*` and standardized Omarchy 4.6 theme tokens (zero hardcoded surface/text hex colors, vertical bar ready).
  - Standalone dashboard dynamically reads `$XDG_STATE_HOME/omarchy/current/theme/colors.toml` (falling back to `~/.local/state/omarchy/current/theme/colors.toml`) with automatic luminance-based light/dark mode detection.
- **1-Click Clipboard Copy:**
  - Dedicated copy pills for IP and MAC hardware addresses with `wl-copy --` option-injection protection and instant Wayland visual feedback.
- **Live Latency (Ping) Probes:**
  - Measures millisecond round-trip time with reachability status indicators.
- **Instant Filter & Search:**
  - Real-time search across IP, MAC, hostname, manufacturer name, or custom device nicknames using bounded clipboard-safe `BoundedTextInput`.
  - Filter chips: All, Routers, Computers, Phones, IoT.
- **Dual Mode Operation:**
  - **Quickshell Top Bar Widget (`Panel.qml`)**: Compact radar dropdown integrated into Omarchy horizontal or vertical bars with active device counter badge.
  - **Standalone Desktop Application (`netradar`, `netradar-dashboard`, `qml/shell.qml`)**: Spacious dashboard with category filters and diagnostic views. `netradar-dashboard` toggles the Omarchy bar widget first via `omarchy-shell ozdil.netradar toggle`, and supports `--standalone` and `--cli`.

---

## System Architecture

```mermaid
flowchart TD
    subgraph UI ["Quickshell (Wayland / QML Layer)"]
        A["Top Bar Widget: Panel.qml"]
        B["Desktop Dashboard: MainWindow.qml"]
        C["Dynamic Theme: Theme.qml"]
        C -.->|Reactive Colors| B
    end

    subgraph Security ["Omarchy Security Architecture (CONTRIBUTING.md)"]
        D["Isolated Process Group: cmd.process_group(0)"]
        E["Monotonic Deadline & Non-Blocking O_NONBLOCK Pipe"]
        F["Unconditional Reaping: SIGTERM -> 10ms -> SIGKILL"]
        G["64 KiB Bounded Buffer Cap"]
        H["Mode 0600/0700 Storage & Symlink/Hardlink Rejection"]
    end

    subgraph Engine ["Rust Core Engine (netradar-engine)"]
        I["Kernel ip -j neigh / route / addr"]
        J["Safe Unprivileged UDP/ICMP Latency Probe"]
        K["Bounded POSIX getnameinfo Reverse DNS"]
        L["Embedded IEEE OUI Vendor Database"]
    end

    A -->|IPC / Subprocess| D
    B -->|IPC / Subprocess| D
    D --> E --> Engine
    Engine --> G --> UI
```

---

## Security Compliance (CONTRIBUTING.md)

NetRadar is engineered from the ground up to satisfy strict Omarchy Linux Application, Engine & Plugin Security Architecture Standards:

1. **Subprocess Group Isolation:** All helper commands execute with `cmd.process_group(0)` in their own independent process group and `PR_SET_NO_NEW_PRIVS`.
2. **Monotonic Deadlines & Non-Blocking I/O:** Pipe file descriptors are placed in `O_NONBLOCK` mode and polled using monotonic clocks (`Instant::now() >= deadline`).
3. **Unconditional Reaping (`SIGTERM` -> `SIGKILL`):** When timeouts or cancellations occur, the entire process group is signaled with `SIGTERM`, granted a 10ms grace period, and unconditionally terminated with `SIGKILL`.
4. **Hardened SSH & Web Launchers:** Strict private/local IPv4 and RFC 1123 hostname checks block leading `-` option injection (such as `-oProxyCommand`), whitespace, control characters, and shell metacharacters. SSH invokes `ssh -e none -- <ip>`. Web launches validate strictly `http://` or `https://` URLs with ports `1-65535` and pass `--` to `xdg-open`.
5. **Plain Text Rendering (`Text.PlainText`):** All dynamic strings (IPs, MACs, hostnames, vendors, aliases) in QML explicitly use `textFormat: Text.PlainText` to eliminate HTML/script injection risks.
6. **Mode 0600/0700 Persistence:** Device aliases and configuration in `$XDG_STATE_HOME/omarchy/netradar/devices.json` (fallback `~/.local/state/omarchy/netradar/devices.json`) are written atomically via random temp files, verifying `O_NOFOLLOW` + `fstat`, rejecting live/dangling symlinks, hardlinks, and group/other-accessible modes, with a strict 1 MiB bounded read cap.
7. **Network Scope Protection:** IP probing, sweeps, and latency tests are strictly bounded to private RFC 1918, loopback, or link-local subnets, preventing unintentional public network scanning.

---

## Installation

### Building from Source

```bash
# Clone repository
git clone https://github.com/ozdil/omarchy-netradar.git
cd omarchy-netradar

# Build release binary
cargo build --release --locked

# Install binaries and desktop launcher
install -Dm755 target/release/netradar-engine ~/.local/bin/netradar-engine
install -Dm755 netradar ~/.local/bin/netradar
install -Dm755 netradar-dashboard ~/.local/bin/netradar-dashboard
install -Dm755 netradar-status ~/.local/bin/netradar-status
install -Dm644 netradar.desktop ~/.local/share/applications/netradar.desktop
```

---

## CLI Usage

```bash
# Full JSON scan output (for scripts and integrations)
netradar-engine --scan

# Single-line human readable status
netradar-status

# Ping a specific IP (private subnet only)
netradar-engine --ping 192.168.1.1

# Assign a custom nickname to a device (also accepts stdin when omitted)
netradar-engine --set-alias "AC:71:2E:95:48:56" "Main Office Router"

# Toggle Omarchy bar panel (or pass --standalone / --cli)
netradar-dashboard
netradar-dashboard --standalone
netradar-dashboard --cli --status

# Launch GUI Dashboard directly
netradar
```

---

## Support & Sponsorship

If you find NetRadar useful and want to support independent, open-source Linux development:

<a href="https://buymeacoffee.com/ozdil" target="_blank"><img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" alt="Buy Me A Coffee" style="height: 50px !important;width: 180px !important;" ></a>

---

## License

MIT License (c) 2026 Ozan Özdil.
