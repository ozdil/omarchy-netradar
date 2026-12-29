use crate::oui;
use crate::security;
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::fs;
use std::io;
use std::net::{IpAddr, Ipv4Addr, SocketAddr, TcpStream, UdpSocket};
use std::path::PathBuf;
use std::time::{Duration, Instant};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ServicePort {
    pub port: u16,
    pub name: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Device {
    pub ip: String,
    pub mac: String,
    pub hostname: String,
    pub vendor: String,
    pub category: String,
    pub icon: String,
    pub latency_ms: Option<f32>,
    pub is_gateway: bool,
    pub is_local: bool,
    pub state: String,
    pub alias: Option<String>,
    pub is_trusted: bool,
    pub is_new: bool,
    pub services: Vec<ServicePort>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TrafficStats {
    pub rx_bytes: u64,
    pub tx_bytes: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ScanResult {
    pub interface: String,
    pub local_ip: String,
    pub gateway: String,
    pub gateway_mac: String,
    pub arp_spoof_warning: bool,
    pub subnet_mask: u8,
    pub device_count: usize,
    pub scan_duration_ms: u64,
    pub traffic: Option<TrafficStats>,
    pub new_devices_detected: usize,
    pub devices: Vec<Device>,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct DeviceRegistry {
    pub aliases: HashMap<String, String>,
    pub trusted_macs: Vec<String>,
    pub known_macs: Vec<String>,
    pub gateway_mac: Option<String>,
    pub gateway_ip: Option<String>,
}

#[derive(Debug, Deserialize)]
struct IpRouteEntry {
    #[allow(dead_code)] dst: String,
    gateway: Option<String>,
    #[allow(dead_code)] dev: Option<String>,
    prefsrc: Option<String>,
}

#[derive(Debug, Deserialize)]
struct IpNeighEntry {
    #[allow(dead_code)] dst: String,
    #[allow(dead_code)] dev: Option<String>,
    lladdr: Option<String>,
    state: Option<Vec<String>>,
}

#[derive(Debug, Deserialize)]
struct AddrInfo {
    local: String,
    prefixlen: u8,
}

#[derive(Debug, Deserialize)]
struct IpAddrEntry {
    #[allow(dead_code)] ifname: String,
    addr_info: Option<Vec<AddrInfo>>,
}

/// Maximum number of neighbor entries processed per scan.
pub const MAX_NEIGHBORS: usize = 512;

/// Maximum number of known MAC addresses retained in persistent state.
pub const MAX_KNOWN_MACS: usize = 2048;

/// Maximum concurrent reverse DNS lookup worker threads.
const MAX_ACTIVE_RDNS_THREADS: usize = 8;

static ACTIVE_RDNS_THREADS: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);

fn normalize_mac(mac: &str) -> String {
    mac.to_ascii_uppercase().replace('-', ":")
}

/// Returns the registry file path in 0600 storage using XDG_STATE_HOME or HOME/.local/state.
/// Never falls back to predictable world-writable paths like /tmp.
pub fn try_get_registry_path() -> io::Result<PathBuf> {
    if let Ok(xdg) = std::env::var("XDG_STATE_HOME") {
        let p = PathBuf::from(&xdg);
        if !xdg.is_empty()
            && p.is_absolute()
            && !p.components().any(|c| matches!(c, std::path::Component::ParentDir))
        {
            return Ok(p.join("omarchy/netradar/devices.json"));
        }
    }
    if let Ok(home) = std::env::var("HOME") {
        let p = PathBuf::from(&home);
        if !home.is_empty()
            && p.is_absolute()
            && !p.components().any(|c| matches!(c, std::path::Component::ParentDir))
        {
            return Ok(p.join(".local/state/omarchy/netradar/devices.json"));
        }
    }
    Err(io::Error::new(
        io::ErrorKind::NotFound,
        "Neither XDG_STATE_HOME nor HOME is set to a valid absolute path",
    ))
}

/// Returns the registry file path when XDG_STATE_HOME or HOME is configured.
pub fn get_registry_path() -> Option<PathBuf> {
    try_get_registry_path().ok()
}

/// Loads persistent device registry from 0600 storage.
pub fn load_registry() -> DeviceRegistry {
    let Ok(path) = try_get_registry_path() else {
        return DeviceRegistry::default();
    };
    if !path.exists() {
        return DeviceRegistry::default();
    }
    match security::safe_read_0600(&path) {
        Ok(data) => serde_json::from_slice(&data).unwrap_or_default(),
        Err(_) => DeviceRegistry::default(),
    }
}

/// Atomically saves device registry with 0600 permissions.
pub fn save_registry(registry: &DeviceRegistry) -> io::Result<()> {
    let serialized = serde_json::to_vec_pretty(registry)
        .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;

    let path = try_get_registry_path()?;
    security::atomic_write_0600(&path, &serialized)
}

/// Sets or clears custom alias for a MAC.
pub fn save_alias(mac: &str, alias: &str) -> io::Result<()> {
    if !security::is_valid_mac(mac) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "Invalid MAC address format (must be 6 hex octets)",
        ));
    }
    let clean_alias = alias.trim();
    if !clean_alias.is_empty() && !security::is_valid_alias(clean_alias) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "Invalid alias: maximum 64 characters, no control or bidi characters allowed",
        ));
    }

    let mut reg = load_registry();
    let clean_mac = normalize_mac(mac);
    if clean_alias.is_empty() {
        reg.aliases.remove(&clean_mac);
    } else {
        reg.aliases.insert(clean_mac, clean_alias.to_string());
    }
    save_registry(&reg)
}

/// Toggles or sets trust status for a device MAC.
pub fn set_trust(mac: &str, trust: bool) -> io::Result<()> {
    if !security::is_valid_mac(mac) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "Invalid MAC address format (must be 6 hex octets)",
        ));
    }

    let mut reg = load_registry();
    let clean_mac = normalize_mac(mac);
    if trust {
        if !reg.trusted_macs.contains(&clean_mac) {
            reg.trusted_macs.push(clean_mac);
        }
    } else {
        reg.trusted_macs.retain(|m| m != &clean_mac);
    }
    save_registry(&reg)
}

/// Probes common white-hat management ports with short non-intrusive TCP timeout.
/// Strictly limited to private/local IPv4 addresses to prevent accidental external network scanning.
pub fn probe_services(ip_str: &str) -> Vec<ServicePort> {
    let Ok(ip) = ip_str.parse::<Ipv4Addr>() else {
        return Vec::new();
    };

    if !security::is_private_or_local_ipv4(ip) {
        return Vec::new();
    }

    let target_ports = [
        (80, "HTTP"),
        (443, "HTTPS"),
        (8080, "WebUI"),
        (22, "SSH"),
        (53, "DNS"),
        (445, "SMB"),
    ];

    let mut open_services = Vec::new();
    let timeout = Duration::from_millis(130);

    for (port, name) in target_ports {
        let sock_addr = SocketAddr::new(IpAddr::V4(ip), port);
        if TcpStream::connect_timeout(&sock_addr, timeout).is_ok() {
            open_services.push(ServicePort {
                port,
                name: name.to_string(),
            });
        }
    }

    open_services
}

/// Reads instant byte traffic for network interface from /proc/net/dev.
pub fn read_traffic_stats(iface: &str) -> Option<TrafficStats> {
    if !security::is_safe_iface(iface) {
        return None;
    }

    use io::Read;
    let file = fs::File::open("/proc/net/dev").ok()?;
    let mut reader = file.take(security::MAX_BUFFER_CAP as u64);
    let mut content = String::new();
    reader.read_to_string(&mut content).ok()?;

    for line in content.lines() {
        let line = line.trim();
        if let Some(colon_idx) = line.find(':') {
            if line[..colon_idx].trim() != iface {
                continue;
            }
            let rest = line[colon_idx + 1..].trim();
            let parts: Vec<&str> = rest.split_whitespace().collect();
            if parts.len() >= 9 {
                let rx = parts[0].parse::<u64>().ok()?;
                let tx = parts[8].parse::<u64>().ok()?;
                return Some(TrafficStats {
                    rx_bytes: rx,
                    tx_bytes: tx,
                });
            }
        }
    }
    None
}

/// Maximum overall DNS scan budget across all discovered neighbor devices.
pub const MAX_DNS_SCAN_BUDGET: Duration = Duration::from_millis(1500);

/// Maximum duration permitted for an individual reverse DNS lookup.
pub const PER_HOST_DNS_TIMEOUT: Duration = Duration::from_millis(150);

/// Maximum total duration budget for the entire scan operation.
pub const MAX_TOTAL_SCAN_TIME: Duration = Duration::from_millis(4000);

/// Safely discovers the local system hostname with fallback to /etc/hostname (bounded read).
pub fn get_local_hostname() -> String {
    if let Ok(name) = std::env::var("HOSTNAME") {
        let trimmed = name.trim();
        if !trimmed.is_empty() {
            return trimmed.to_string();
        }
    }

    if let Ok(file) = fs::File::open("/etc/hostname") {
        use io::Read;
        let mut reader = file.take(256);
        let mut buf = String::new();
        if reader.read_to_string(&mut buf).is_ok() {
            let trimmed = buf.trim();
            if !trimmed.is_empty() {
                return trimmed.to_string();
            }
        }
    }

    "Omarchy Workstation".to_string()
}

/// Loads /etc/hosts static IP to hostname mappings once (bounded to 1 MiB).
pub fn load_hosts_map() -> HashMap<String, String> {
    let mut map = HashMap::new();
    if let Ok(file) = fs::File::open("/etc/hosts") {
        use io::Read;
        let mut reader = file.take(1024 * 1024);
        let mut hosts = String::new();
        if reader.read_to_string(&mut hosts).is_ok() {
            for line in hosts.lines() {
                let line = line.trim();
                if line.starts_with('#') || line.is_empty() {
                    continue;
                }
                let parts: Vec<&str> = line.split_whitespace().collect();
                if parts.len() >= 2 {
                    map.insert(parts[0].to_string(), parts[1].to_string());
                }
            }
        }
    }
    map
}

/// Resolves IP to hostname using reverse DNS (getnameinfo) safely with strict timeout and fallback.
#[allow(dead_code)]
pub fn resolve_hostname(ip_str: &str) -> String {
    resolve_hostname_bounded(ip_str, PER_HOST_DNS_TIMEOUT)
}

/// Resolves IP to hostname within a bounded timeout with optional cached /etc/hosts map.
pub fn resolve_hostname_with_cache(
    ip_str: &str,
    hosts_cache: Option<&HashMap<String, String>>,
    timeout: Duration,
) -> String {
    let Ok(ip) = ip_str.parse::<Ipv4Addr>() else {
        return String::new();
    };

    if !security::is_private_or_local_ipv4(ip) {
        return String::new();
    }

    // Fast-path: Check /etc/hosts cache if provided
    if let Some(cache) = hosts_cache {
        if let Some(host) = cache.get(ip_str) {
            return host.clone();
        }
    } else if let Ok(file) = fs::File::open("/etc/hosts") {
        use io::Read;
        let mut reader = file.take(1024 * 1024);
        let mut hosts = String::new();
        if reader.read_to_string(&mut hosts).is_ok() {
            for line in hosts.lines() {
                let line = line.trim();
                if line.starts_with('#') || line.is_empty() {
                    continue;
                }
                let parts: Vec<&str> = line.split_whitespace().collect();
                if parts.len() >= 2 && parts[0] == ip_str {
                    return parts[1].to_string();
                }
            }
        }
    }

    if timeout.is_zero() {
        return String::new();
    }

    // Network reverse DNS with bounded timeout and concurrency cap via dedicated worker channel
    if ACTIVE_RDNS_THREADS.load(std::sync::atomic::Ordering::Relaxed) >= MAX_ACTIVE_RDNS_THREADS {
        return String::new();
    }
    ACTIVE_RDNS_THREADS.fetch_add(1, std::sync::atomic::Ordering::Relaxed);

    struct ThreadSlotGuard;
    impl Drop for ThreadSlotGuard {
        fn drop(&mut self) {
            ACTIVE_RDNS_THREADS.fetch_sub(1, std::sync::atomic::Ordering::Relaxed);
        }
    }

    let (tx, rx) = std::sync::mpsc::channel();
    let octets = ip.octets();

    let spawn_res = std::thread::Builder::new()
        .name("netradar-rdns".into())
        .spawn(move || {
            let _slot_guard = ThreadSlotGuard;
            let sa = libc::sockaddr_in {
                sin_family: libc::AF_INET as libc::sa_family_t,
                sin_port: 0,
                sin_addr: libc::in_addr {
                    s_addr: u32::from_ne_bytes(octets),
                },
                sin_zero: [0; 8],
            };

            let mut host_buf = [0u8; 1024];

            // SAFETY: sa is a valid sockaddr_in struct; host_buf is valid buffer
            let res = unsafe {
                libc::getnameinfo(
                    &sa as *const libc::sockaddr_in as *const libc::sockaddr,
                    std::mem::size_of::<libc::sockaddr_in>() as libc::socklen_t,
                    host_buf.as_mut_ptr() as *mut libc::c_char,
                    host_buf.len() as libc::socklen_t,
                    std::ptr::null_mut(),
                    0,
                    libc::NI_NAMEREQD,
                )
            };

            if res == 0 {
                if let Ok(c_str) = std::ffi::CStr::from_bytes_until_nul(&host_buf) {
                    if let Ok(s) = c_str.to_str() {
                        let trimmed = s.trim();
                        if !trimmed.is_empty() {
                            let _ = tx.send(trimmed.to_string());
                            return;
                        }
                    }
                }
            }
            let _ = tx.send(String::new());
        });

    if spawn_res.is_err() {
        ACTIVE_RDNS_THREADS.fetch_sub(1, std::sync::atomic::Ordering::Relaxed);
        return String::new();
    }

    rx.recv_timeout(timeout).unwrap_or_default()
}

/// Resolves IP to hostname within a bounded timeout.
pub fn resolve_hostname_bounded(ip_str: &str, timeout: Duration) -> String {
    resolve_hostname_with_cache(ip_str, None, timeout)
}

/// Triggers a fast, non-privileged subnet sweep on private RFC 1918 / local subnets (/24 to /30)
/// to warm the kernel ARP table. Sends a single lightweight UDP datagram to port 5353 (mDNS)
/// across the bounded local subnet host range without raw sockets.
pub fn trigger_active_arp_sweep(local_ip_str: &str, subnet_mask: u8) {
    if !(24..=30).contains(&subnet_mask) {
        return;
    }
    let Some(local_ip) = security::parse_private_target_ipv4(local_ip_str) else {
        return;
    };
    if local_ip.is_loopback() {
        return;
    }

    let ip_u32 = u32::from(local_ip);
    let mask = (!0u32) << (32 - subnet_mask);
    let network = ip_u32 & mask;
    let broadcast = network | !mask;
    if broadcast <= network + 1 {
        return;
    }

    let Ok(socket) = UdpSocket::bind("0.0.0.0:0") else {
        return;
    };
    let _ = socket.set_nonblocking(true);

    for addr_u32 in (network + 1)..broadcast {
        if addr_u32 == ip_u32 {
            continue;
        }
        let target_ip = Ipv4Addr::from(addr_u32);
        if !security::is_private_or_local_ipv4(target_ip) {
            continue;
        }
        let target_addr = SocketAddr::new(IpAddr::V4(target_ip), 5353);
        let _ = socket.send_to(&[0], target_addr);
    }

    // Short grace period to allow local network stack to process ARP replies
    std::thread::sleep(Duration::from_millis(150));
}

/// Performs a non-blocking ping / latency probe for an IP address.
/// Strictly limited to private/local IPv4 addresses and protected against argument injection.
pub fn measure_latency(ip_str: &str) -> Option<f32> {
    let Ok(ip) = ip_str.parse::<Ipv4Addr>() else {
        return None;
    };

    if !security::is_private_or_local_ipv4(ip) {
        return None;
    }

    let ip_string = ip.to_string();

    let output = security::run_with_monotonic_deadline(
        "ping",
        &["-c", "1", "-W", "1", "-q", "--", &ip_string],
        Duration::from_millis(350),
    );

    if let Ok(out) = output {
        let text = String::from_utf8_lossy(&out);
        if let Some(rtt_line) = text.lines().find(|l| l.contains("rtt min/avg")) {
            if let Some(eq_idx) = rtt_line.find('=') {
                let stats = rtt_line[eq_idx + 1..].trim();
                let parts: Vec<&str> = stats.split('/').collect();
                if parts.len() >= 2 {
                    if let Ok(avg) = parts[1].parse::<f32>() {
                        return Some(avg);
                    }
                }
            }
        }
    }

    // Fallback: fast TCP connect probe to common service ports (80, 443, 22)
    let tcp_ports = [80, 443, 22];
    for port in tcp_ports {
        let target = SocketAddr::new(IpAddr::V4(ip), port);
        let tcp_start = Instant::now();
        if TcpStream::connect_timeout(&target, Duration::from_millis(80)).is_ok() {
            let elapsed_ms = tcp_start.elapsed().as_secs_f32() * 1000.0;
            return Some((elapsed_ms * 10.0).round() / 10.0);
        }
    }

    None
}

/// Executes full network radar scan across active interfaces and neighbor tables.
pub fn perform_scan(probe_gw_ports: bool) -> io::Result<ScanResult> {
    let scan_start = Instant::now();

    // 1. Get default route info
    let route_raw = security::run_with_monotonic_deadline(
        "ip",
        &["-j", "route", "show", "default"],
        Duration::from_millis(800),
    )?;

    let routes: Vec<IpRouteEntry> = serde_json::from_slice(&route_raw)
        .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;

    let default_route = routes.into_iter().next().unwrap_or(IpRouteEntry {
        dst: "default".to_string(),
        gateway: Some("127.0.0.1".to_string()),
        dev: Some("eth0".to_string()),
        prefsrc: Some("127.0.0.1".to_string()),
    });

    let iface = default_route.dev.unwrap_or_else(|| "wlan0".to_string());
    let gateway = default_route.gateway.unwrap_or_else(|| "192.168.1.1".to_string());
    let local_ip = default_route.prefsrc.unwrap_or_else(|| "127.0.0.1".to_string());

    // 2. Get subnet mask (strictly validate iface name before passing to ip)
    let mut subnet_mask = 24u8;
    if security::is_safe_iface(&iface) {
        if let Ok(addr_raw) = security::run_with_monotonic_deadline(
            "ip",
            &["-j", "-4", "addr", "show", "dev", &iface],
            Duration::from_millis(800),
        ) {
            if let Ok(addr_entries) = serde_json::from_slice::<Vec<IpAddrEntry>>(&addr_raw) {
                for entry in addr_entries {
                    if let Some(infos) = entry.addr_info {
                        for info in infos {
                            if info.local == local_ip && info.prefixlen <= 32 {
                                subnet_mask = info.prefixlen;
                                break;
                            }
                        }
                    }
                }
            }
        }
    }

    // 3. Trigger active unprivileged ARP sweep to populate neighbor table
    trigger_active_arp_sweep(&local_ip, subnet_mask);

    // 4. Get neighbor devices from kernel
    let neigh_raw = security::run_with_monotonic_deadline(
        "ip",
        &["-j", "neigh", "show"],
        Duration::from_millis(1500),
    )?;

    let neighbors: Vec<IpNeighEntry> = serde_json::from_slice(&neigh_raw)
        .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;

    let mut reg = load_registry();
    let trusted_set: HashSet<String> = reg.trusted_macs.iter().cloned().collect();
    let known_set: HashSet<String> = reg.known_macs.iter().cloned().collect();

    let mut device_map: HashMap<String, Device> = HashMap::new();
    let mut gateway_mac = String::new();
    let mut new_devices_count = 0usize;

    // Load static /etc/hosts cache once for the entire scan
    let hosts_cache = load_hosts_map();

    // Measure gateway latency if gateway is valid RFC 1918 IPv4
    let gw_latency = if security::parse_private_target_ipv4(&gateway).is_some() {
        measure_latency(&gateway)
    } else {
        None
    };

    // Add local machine as self device
    let self_services = if probe_gw_ports { probe_services(&local_ip) } else { Vec::new() };
    device_map.insert(
        local_ip.clone(),
        Device {
            ip: local_ip.clone(),
            mac: "Self (Host)".to_string(),
            hostname: get_local_hostname(),
            vendor: "Omarchy Linux Host".to_string(),
            category: "pc".to_string(),
            icon: "󰌢".to_string(),
            latency_ms: Some(0.1),
            is_gateway: local_ip == gateway,
            is_local: true,
            state: "REACHABLE".to_string(),
            alias: reg.aliases.get("SELF").cloned(),
            is_trusted: true,
            is_new: false,
            services: self_services,
        },
    );

    // Total DNS time budget across all neighbor devices to prevent scan stall
    let dns_budget_start = Instant::now();

    // Process detected neighbor devices (bounded to MAX_NEIGHBORS)
    for neigh in neighbors.into_iter().take(MAX_NEIGHBORS) {
        let ip = neigh.dst;
        if ip.starts_with("fe80:") || ip.starts_with("ff02:") {
            continue;
        }

        // Validate IPv4 and restrict to private/local ranges
        let Some(_parsed_ip) = security::parse_private_target_ipv4(&ip) else {
            continue;
        };

        let mac = normalize_mac(&neigh.lladdr.unwrap_or_else(|| "00:00:00:00:00:00".to_string()));
        if mac == "00:00:00:00:00:00" || mac.is_empty() || !security::is_valid_mac(&mac) {
            continue;
        }

        let is_gw = ip == gateway;
        if is_gw && security::is_valid_unicast_mac(&mac) {
            gateway_mac = mac.clone();
        }

        let is_trusted = is_gw || trusted_set.contains(&mac);
        let is_new = !known_set.contains(&mac) && !is_gw;
        if is_new {
            new_devices_count += 1;
        }

        let vendor_info = oui::lookup_vendor(&mac);
        let category = if is_gw { "router" } else { vendor_info.category };
        let icon = if is_gw { "󰈀" } else { vendor_info.icon };
        let vendor_name = if is_gw {
            format!("{} (Gateway / Router)", vendor_info.name)
        } else {
            vendor_info.name.to_string()
        };

        let state_str = neigh
            .state
            .and_then(|s| s.into_iter().next())
            .unwrap_or_else(|| "STALE".to_string());

        let scan_elapsed = scan_start.elapsed();
        let dns_elapsed = dns_budget_start.elapsed();

        let hostname = if let Some(cached) = hosts_cache.get(&ip) {
            cached.clone()
        } else if scan_elapsed < MAX_TOTAL_SCAN_TIME && dns_elapsed < MAX_DNS_SCAN_BUDGET {
            let remaining_dns = MAX_DNS_SCAN_BUDGET.saturating_sub(dns_elapsed);
            let remaining_scan = MAX_TOTAL_SCAN_TIME.saturating_sub(scan_elapsed);
            let per_lookup_timeout = remaining_dns.min(remaining_scan).min(PER_HOST_DNS_TIMEOUT);
            resolve_hostname_with_cache(&ip, Some(&hosts_cache), per_lookup_timeout)
        } else {
            String::new()
        };
        let alias = reg.aliases.get(&mac).cloned();

        // Probe services if it's the gateway or if requested
        let services = if is_gw && probe_gw_ports {
            probe_services(&ip)
        } else {
            Vec::new()
        };

        let latency = if is_gw { gw_latency } else { None };

        let device = Device {
            ip: ip.clone(),
            mac: mac.clone(),
            hostname,
            vendor: vendor_name,
            category: category.to_string(),
            icon: icon.to_string(),
            latency_ms: latency,
            is_gateway: is_gw,
            is_local: false,
            state: state_str,
            alias,
            is_trusted,
            is_new,
            services,
        };

        device_map.insert(ip, device);

        // Update known macs registry (bounded to MAX_KNOWN_MACS)
        if !reg.known_macs.contains(&mac) {
            reg.known_macs.push(mac);
            if reg.known_macs.len() > MAX_KNOWN_MACS {
                let excess = reg.known_macs.len() - MAX_KNOWN_MACS;
                reg.known_macs.drain(0..excess);
            }
        }
    }

    // ARP Spoofing detection: compare gateway MAC for the same gateway IP
    let mut arp_spoof_warning = false;
    if !gateway_mac.is_empty() && !gateway.is_empty() && security::is_valid_unicast_mac(&gateway_mac) {
        if let (Some(ref saved_ip), Some(ref saved_mac)) = (&reg.gateway_ip, &reg.gateway_mac) {
            if saved_ip == &gateway && saved_mac != &gateway_mac {
                arp_spoof_warning = true;
            }
        }
        reg.gateway_ip = Some(gateway.clone());
        reg.gateway_mac = Some(gateway_mac.clone());
    }

    // Save updated known MACs
    let _ = save_registry(&reg);

    // Read interface traffic stats
    let traffic = read_traffic_stats(&iface);

    // Sort devices: Gateway first, then Local host, then by numeric IPv4 octets
    let mut devices: Vec<Device> = device_map.into_values().collect();
    devices.sort_by(|a, b| {
        if a.is_gateway != b.is_gateway {
            return b.is_gateway.cmp(&a.is_gateway);
        }
        if a.is_local != b.is_local {
            return b.is_local.cmp(&a.is_local);
        }
        match (a.ip.parse::<Ipv4Addr>(), b.ip.parse::<Ipv4Addr>()) {
            (Ok(ip_a), Ok(ip_b)) => ip_a.cmp(&ip_b),
            _ => a.ip.cmp(&b.ip),
        }
    });

    let duration_ms = scan_start.elapsed().as_millis() as u64;

    Ok(ScanResult {
        interface: iface,
        local_ip,
        gateway,
        gateway_mac,
        arp_spoof_warning,
        subnet_mask,
        device_count: devices.len(),
        scan_duration_ms: duration_ms,
        traffic,
        new_devices_detected: new_devices_count,
        devices,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_traffic_stats_bounded_and_safe_iface() {
        // Safe interface should read or return None if iface not found
        let _ = read_traffic_stats("lo");
        // Malicious interface name must immediately return None
        assert!(read_traffic_stats("eth0; rm -rf").is_none());
        assert!(read_traffic_stats("").is_none());
    }

    #[test]
    fn test_active_sweep_bounds_rfc1918() {
        // Non-/24 subnet or public IP should safely no-op
        trigger_active_arp_sweep("8.8.8.8", 24);
        trigger_active_arp_sweep("192.168.1.50", 16);
    }

    #[test]
    fn test_measure_latency_public_ip_rejected() {
        assert!(measure_latency("1.1.1.1").is_none());
    }
}

