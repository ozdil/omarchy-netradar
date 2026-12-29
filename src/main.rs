use std::env;
use std::io::{self, BufRead, Read};
use std::process;

use netradar_engine::{scanner, security};
use serde_json::json;

fn print_usage() {
    println!(
        "NetRadar Engine v{} - Omarchy Linux Network Scanner & Radar",
        env!("CARGO_PKG_VERSION")
    );
    println!("Usage:");
    println!("  netradar-engine [OPTIONS]");
    println!();
    println!("Options:");
    println!("  --scan                 Perform full network scan and output JSON (default)");
    println!("  --ping <ip>            Measure ping latency to target IP");
    println!("  --probe <ip>           Probe common benign services (HTTP, HTTPS, SSH, WebUI) on IP");
    println!("  --ssh <ip>             Launch terminal SSH session to target IP");
    println!("  --web <ip> [port]      Open web interface in default browser");
    println!("  --set-alias <mac> [alias] Set persistent nickname/alias for a device MAC (via stdin if omitted)");
    println!("  --trust <mac>          Mark device MAC as trusted (whitelist)");
    println!("  --untrust <mac>        Remove device MAC from trusted whitelist");
    println!("  --traffic [iface]      Get raw byte counters from /proc/net/dev");
    println!("  --status               Print human-readable single-line network status");
    println!("  --version, -v          Show version information");
    println!("  --help, -h             Show this help message");
}

fn require_private_ipv4(ip: &str, flag: &str) -> std::net::Ipv4Addr {
    let Ok(parsed_ip) = ip.parse::<std::net::Ipv4Addr>() else {
        eprintln!("Error: Invalid IPv4 address for {}", flag);
        process::exit(1);
    };
    if ip.starts_with('-') || !security::is_private_or_local_ipv4(parsed_ip) {
        eprintln!("Error: Target IP must be in private or local subnet");
        process::exit(1);
    }
    parsed_ip
}

fn main() {
    let args: Vec<String> = env::args().collect();

    if args.len() > 1 {
        match args[1].as_str() {
            "--help" | "-h" => {
                print_usage();
                return;
            }
            "--version" | "-v" => {
                println!("netradar-engine {}", env!("CARGO_PKG_VERSION"));
                return;
            }
            "--ping" => {
                if args.len() < 3 {
                    eprintln!("Error: Missing IP address for --ping");
                    process::exit(1);
                }
                let parsed_ip = require_private_ipv4(&args[2], "--ping");
                let ip_str = parsed_ip.to_string();
                let lat = scanner::measure_latency(&ip_str);
                println!("{}", json!({ "ip": ip_str, "latency_ms": lat }));
                return;
            }
            "--probe" => {
                if args.len() < 3 {
                    eprintln!("Error: Missing IP address for --probe");
                    process::exit(1);
                }
                let parsed_ip = require_private_ipv4(&args[2], "--probe");
                let ip_str = parsed_ip.to_string();
                let services = scanner::probe_services(&ip_str);
                println!("{}", json!({ "ip": ip_str, "services": services }));
                return;
            }
            "--set-alias" => {
                if args.len() < 3 {
                    eprintln!("Error: Missing MAC. Usage: --set-alias <mac> [alias]");
                    process::exit(1);
                }
                let mac = &args[2];
                if !security::is_valid_mac(mac) {
                    eprintln!("Error: Invalid MAC address format (expected AA:BB:CC:DD:EE:FF)");
                    process::exit(1);
                }
                let alias = if args.len() >= 4 {
                    args[3].clone()
                } else {
                    let mut input = String::new();
                    let mut reader = io::BufReader::new(io::stdin().take(258));
                    if let Err(e) = reader.read_line(&mut input) {
                        eprintln!("Error reading alias from stdin: {}", e);
                        process::exit(1);
                    }
                    input.trim_end_matches(['\r', '\n']).to_string()
                };
                if !alias.trim().is_empty() && !security::is_valid_alias(&alias) {
                    eprintln!("Error: Invalid alias (maximum 64 characters, no control or bidi characters)");
                    process::exit(1);
                }
                let clean_alias = alias.trim();
                if let Err(e) = scanner::save_alias(mac, clean_alias) {
                    eprintln!("Failed to save alias: {}", e);
                    process::exit(1);
                }
                println!(
                    "{}",
                    json!({
                        "success": true,
                        "mac": mac.to_ascii_uppercase().replace('-', ":"),
                        "alias": clean_alias
                    })
                );
                return;
            }
            "--trust" => {
                if args.len() < 3 {
                    eprintln!("Error: Missing MAC for --trust");
                    process::exit(1);
                }
                let mac = &args[2];
                if !security::is_valid_mac(mac) {
                    eprintln!("Error: Invalid MAC address format");
                    process::exit(1);
                }
                if let Err(e) = scanner::set_trust(mac, true) {
                    eprintln!("Failed to set trust: {}", e);
                    process::exit(1);
                }
                println!(
                    "{}",
                    json!({
                        "success": true,
                        "mac": mac.to_ascii_uppercase().replace('-', ":"),
                        "is_trusted": true
                    })
                );
                return;
            }
            "--untrust" => {
                if args.len() < 3 {
                    eprintln!("Error: Missing MAC for --untrust");
                    process::exit(1);
                }
                let mac = &args[2];
                if !security::is_valid_mac(mac) {
                    eprintln!("Error: Invalid MAC address format");
                    process::exit(1);
                }
                if let Err(e) = scanner::set_trust(mac, false) {
                    eprintln!("Failed to remove trust: {}", e);
                    process::exit(1);
                }
                println!(
                    "{}",
                    json!({
                        "success": true,
                        "mac": mac.to_ascii_uppercase().replace('-', ":"),
                        "is_trusted": false
                    })
                );
                return;
            }
            "--traffic" => {
                let iface = args.get(2).map(|s| s.as_str()).unwrap_or("wlo1");
                if !security::is_safe_iface(iface) {
                    eprintln!("Error: Invalid network interface name");
                    process::exit(1);
                }
                let stats = scanner::read_traffic_stats(iface);
                println!("{}", json!(stats));
                return;
            }
            "--ssh" => {
                if args.len() < 3 {
                    eprintln!("Error: Missing IP address for --ssh");
                    process::exit(1);
                }
                let parsed_ip = require_private_ipv4(&args[2], "--ssh");
                let ip_str = parsed_ip.to_string();
                let Some(ssh_args) = security::build_ssh_args(&ip_str) else {
                    eprintln!("Error: Refusing invalid SSH target");
                    process::exit(1);
                };
                let launchers: [(&str, &[&str]); 5] = [
                    ("xdg-terminal-exec", &["--", "ssh"]),
                    ("ghostty", &["-e", "ssh"]),
                    ("foot", &["--", "ssh"]),
                    ("alacritty", &["-e", "ssh"]),
                    ("kitty", &["--", "ssh"]),
                ];
                let mut launched = false;
                for (bin, prefix) in launchers {
                    let mut cmd = std::process::Command::new(bin);
                    cmd.args(prefix);
                    cmd.args(&ssh_args);
                    if cmd.spawn().is_ok() {
                        launched = true;
                        break;
                    }
                }
                if !launched {
                    eprintln!("Error: Failed to spawn any supported terminal emulator for SSH");
                    process::exit(1);
                }
                return;
            }
            "--web" => {
                if args.len() < 3 {
                    eprintln!("Error: Missing IP address for --web");
                    process::exit(1);
                }
                let parsed_ip = require_private_ipv4(&args[2], "--web");
                let port: u16 = if let Some(raw_port) = args.get(3) {
                    if raw_port.is_empty()
                        || raw_port.starts_with('0')
                        || !raw_port.bytes().all(|b| b.is_ascii_digit())
                    {
                        eprintln!("Error: Invalid port for --web (expected 1-65535)");
                        process::exit(1);
                    }
                    match raw_port.parse::<u16>() {
                        Ok(p) if p >= 1 => p,
                        _ => {
                            eprintln!("Error: Invalid port for --web (expected 1-65535)");
                            process::exit(1);
                        }
                    }
                } else {
                    80
                };
                let ip_str = parsed_ip.to_string();
                let Some(url) = security::build_web_url(&ip_str, port) else {
                    eprintln!("Error: Refusing invalid web launcher URL");
                    process::exit(1);
                };
                if let Err(e) = std::process::Command::new("xdg-open")
                    .args(["--", &url])
                    .spawn()
                {
                    eprintln!("Error: Failed to launch xdg-open: {}", e);
                    process::exit(1);
                }
                return;
            }
            "--status" => {
                match scanner::perform_scan(false) {
                    Ok(res) => {
                        let spoof = if res.arp_spoof_warning { " [ARP SPOOFING ALERT!]" } else { "" };
                        println!(
                            "󰈀 NetRadar: {} devices on {} ({}/{}) • GW: {}{}",
                            res.device_count, res.interface, res.local_ip, res.subnet_mask, res.gateway, spoof
                        );
                    }
                    Err(e) => {
                        eprintln!("Scan error: {}", e);
                        process::exit(1);
                    }
                }
                return;
            }
            "--scan" => {
                // fall through to scan logic
            }
            other => {
                eprintln!("Unknown option: {}", other);
                print_usage();
                process::exit(1);
            }
        }
    }

    match scanner::perform_scan(true) {
        Ok(result) => {
            if let Ok(json) = serde_json::to_string(&result) {
                println!("{}", json);
            } else {
                eprintln!("{}", json!({ "error": "Failed to serialize scan result" }));
                process::exit(1);
            }
        }
        Err(e) => {
            eprintln!("{}", json!({ "error": e.to_string() }));
            process::exit(1);
        }
    }
}
