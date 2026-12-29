use std::fs::{self, OpenOptions};
use std::io::{self, Read, Write};
use std::os::unix::fs::{MetadataExt, OpenOptionsExt, PermissionsExt};
use std::os::unix::io::AsRawFd;
use std::os::unix::process::CommandExt;
use std::path::Path;
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant};

/// Maximum pipe read buffer limit (64 KiB) as mandated by Omarchy Security Architecture.
pub const MAX_BUFFER_CAP: usize = 64 * 1024;

/// Maximum allowable size for persistent registry files (1 MiB).
pub const MAX_REGISTRY_FILE_SIZE: u64 = 1024 * 1024;

/// RAII Guard ensuring subprocess groups are reaped unconditionally upon drop.
pub struct ProcessGroupGuard {
    pub child: Option<Child>,
}

impl ProcessGroupGuard {
    pub fn new(child: Child) -> Self {
        Self { child: Some(child) }
    }

    #[allow(dead_code)]
    pub fn take(&mut self) -> Option<Child> {
        self.child.take()
    }
}

impl Drop for ProcessGroupGuard {
    fn drop(&mut self) {
        if let Some(mut child) = self.child.take() {
            reap_process_group(&mut child);
        }
    }
}

/// Unconditionally terminates an entire process group (-pid) with SIGTERM, 10ms grace, then SIGKILL.
pub fn reap_process_group(child: &mut Child) {
    let pid = child.id() as i32;
    if pid <= 1 {
        let _ = child.wait();
        return;
    }

    let exited = matches!(child.try_wait(), Ok(Some(_)));

    // Send SIGTERM to the process group (-pid)
    // SAFETY: pid is a valid child PID spawned with process_group(0).
    unsafe {
        libc::kill(-pid, libc::SIGTERM);
    }

    // Brief grace period (10ms)
    std::thread::sleep(Duration::from_millis(10));

    // Send SIGKILL to the process group to eliminate any recalcitrant descendants
    // SAFETY: pid is valid and points to the isolated process group.
    unsafe {
        libc::kill(-pid, libc::SIGKILL);
    }

    // Reclaim direct child to prevent zombies
    if !exited {
        let _ = child.wait();
    }
}

/// Spawns an isolated command adhering to Omarchy Subprocess Security Standards:
/// - Isolated process group (`process_group(0)`)
/// - Cleared environment with strict whitelist (`PATH=/usr/bin:/bin`, `LC_ALL=C`)
pub fn spawn_isolated(program: &str, args: &[&str]) -> io::Result<ProcessGroupGuard> {
    let mut cmd = Command::new(program);
    cmd.args(args);
    cmd.env_clear();
    cmd.env("PATH", "/usr/bin:/bin");
    cmd.env("LC_ALL", "C");
    cmd.process_group(0);
    unsafe {
        cmd.pre_exec(|| {
            if libc::prctl(libc::PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) != 0 {
                return Err(io::Error::last_os_error());
            }
            Ok(())
        });
    }
    cmd.stdin(Stdio::null());
    cmd.stdout(Stdio::piped());
    cmd.stderr(Stdio::piped());

    let child = cmd.spawn()?;
    Ok(ProcessGroupGuard::new(child))
}

/// Reads from a pipe with O_NONBLOCK and bounded monotonic deadline polling.
pub fn run_with_monotonic_deadline(
    program: &str,
    args: &[&str],
    timeout: Duration,
) -> io::Result<Vec<u8>> {
    let mut guard = spawn_isolated(program, args)?;
    let child = guard
        .child
        .as_mut()
        .ok_or_else(|| io::Error::other("Failed to get child reference"))?;

    let mut stdout = child
        .stdout
        .take()
        .ok_or_else(|| io::Error::other("Failed to take child stdout"))?;

    let fd = stdout.as_raw_fd();

    // Set O_NONBLOCK on stdout
    // SAFETY: fd is valid stdout file descriptor of child
    unsafe {
        let flags = libc::fcntl(fd, libc::F_GETFL, 0);
        if flags >= 0 {
            libc::fcntl(fd, libc::F_SETFL, flags | libc::O_NONBLOCK);
        }
    }

    let deadline = Instant::now() + timeout;
    let mut output = Vec::with_capacity(4096);
    let mut buf = [0u8; 4096];

    loop {
        let now = Instant::now();
        if now >= deadline {
            return Err(io::Error::new(
                io::ErrorKind::TimedOut,
                "Command exceeded monotonic deadline",
            ));
        }

        let remaining = deadline.saturating_duration_since(now);
        let poll_ms = (remaining.as_millis().min(50)) as i32;

        let mut pollfd = libc::pollfd {
            fd,
            events: libc::POLLIN | libc::POLLHUP | libc::POLLERR,
            revents: 0,
        };

        // SAFETY: pollfd is valid reference
        let ret = unsafe { libc::poll(&mut pollfd, 1, poll_ms) };

        if ret > 0 && (pollfd.revents & (libc::POLLIN | libc::POLLHUP | libc::POLLERR)) != 0 {
            match stdout.read(&mut buf) {
                Ok(0) => {
                    if let Ok(Some(_)) = child.try_wait() {
                        break;
                    }
                    std::thread::sleep(Duration::from_millis(1));
                }
                Ok(n) => {
                    if output.len() + n > MAX_BUFFER_CAP {
                        return Err(io::Error::new(
                            io::ErrorKind::InvalidData,
                            "Buffer overrun: output exceeded 64 KiB cap",
                        ));
                    }
                    output.extend_from_slice(&buf[..n]);
                }
                Err(ref e) if e.kind() == io::ErrorKind::WouldBlock => {}
                Err(e) => return Err(e),
            }
        }

        // Check if child exited
        if let Ok(Some(_)) = child.try_wait() {
            // Drain remaining non-blocking data
            loop {
                match stdout.read(&mut buf) {
                    Ok(0) => break,
                    Ok(n) => {
                        if output.len() + n > MAX_BUFFER_CAP {
                            return Err(io::Error::new(
                                io::ErrorKind::InvalidData,
                                "Buffer overrun: output exceeded 64 KiB cap",
                            ));
                        }
                        output.extend_from_slice(&buf[..n]);
                    }
                    Err(ref e) if e.kind() == io::ErrorKind::WouldBlock => break,
                    Err(e) => return Err(e),
                }
            }
            break;
        }
    }

    Ok(output)
}

fn random_hex_suffix() -> String {
    let mut bytes = [0u8; 16];
    // SAFETY: bytes is a valid mutable stack buffer.
    let rc = unsafe { libc::getrandom(bytes.as_mut_ptr() as *mut libc::c_void, bytes.len(), 0) };
    if rc == bytes.len() as isize {
        let mut s = String::with_capacity(32);
        for b in bytes {
            use std::fmt::Write;
            let _ = write!(&mut s, "{:02x}", b);
        }
        return s;
    }
    let nanos = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    format!("{:x}", nanos)
}

/// Atomically writes content to a sensitive file with 0600 permissions, rejecting symlinks and hardlinks.
pub fn atomic_write_0600(target_path: &Path, content: &[u8]) -> io::Result<()> {
    let current_uid = unsafe { libc::geteuid() };

    if let Some(parent) = target_path.parent().filter(|p| !p.as_os_str().is_empty()) {
        fs::create_dir_all(parent)?;
        let parent_meta = fs::symlink_metadata(parent)?;
        if parent_meta.file_type().is_symlink() {
            return Err(io::Error::new(
                io::ErrorKind::PermissionDenied,
                "Parent directory is a symlink",
            ));
        }
        if !parent_meta.file_type().is_dir() {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "Parent path is not a directory",
            ));
        }
        if parent_meta.uid() != current_uid {
            return Err(io::Error::new(
                io::ErrorKind::PermissionDenied,
                "Parent directory not owned by current user",
            ));
        }
        // Enforce parent directory mode 0700 if group/other bits are set
        let mode = parent_meta.permissions().mode() & 0o777;
        if (mode & 0o077) != 0 {
            let mut perms = parent_meta.permissions();
            perms.set_mode(0o700);
            fs::set_permissions(parent, perms)?;
        }
    }

    // Verify existing target via symlink_metadata (also catches dangling symlinks).
    match fs::symlink_metadata(target_path) {
        Ok(meta) => {
            if meta.file_type().is_symlink() {
                return Err(io::Error::new(
                    io::ErrorKind::PermissionDenied,
                    "Refusing to write to symlink",
                ));
            }
            if !meta.file_type().is_file() {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidInput,
                    "Refusing to overwrite non-regular file",
                ));
            }
            if meta.uid() != current_uid {
                return Err(io::Error::new(
                    io::ErrorKind::PermissionDenied,
                    "Refusing to overwrite file not owned by current user",
                ));
            }
            if meta.nlink() > 1 {
                return Err(io::Error::new(
                    io::ErrorKind::PermissionDenied,
                    "Refusing to overwrite file with multiple hard links",
                ));
            }
        }
        Err(e) if e.kind() == io::ErrorKind::NotFound => {}
        Err(e) => return Err(e),
    }

    let parent_dir = target_path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));

    let tmp_path = parent_dir.join(format!(
        ".tmp_{}_{}",
        std::process::id(),
        random_hex_suffix()
    ));

    let write_result = (|| -> io::Result<()> {
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .custom_flags(libc::O_NOFOLLOW)
            .open(&tmp_path)?;

        file.write_all(content)?;
        file.sync_all()?;
        drop(file);
        fs::rename(&tmp_path, target_path)?;
        Ok(())
    })();

    if write_result.is_err() {
        let _ = fs::remove_file(&tmp_path);
    }

    write_result
}

/// Reads a sensitive file safely, validating it is a regular file with 0600 mode owned by current user.
/// Strictly enforces maximum 1 MiB size cap to prevent memory exhaustion / DoS attacks.
/// Rejects symlinks, hardlinks, and group/other-accessible files.
pub fn safe_read_0600(path: &Path) -> io::Result<Vec<u8>> {
    // Open with O_NOFOLLOW first, then inspect the opened fd to avoid TOCTOU races.
    let file = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC)
        .open(path)
        .map_err(|e| {
            if e.raw_os_error() == Some(libc::ELOOP) {
                io::Error::new(io::ErrorKind::PermissionDenied, "Refusing to read symlink")
            } else {
                e
            }
        })?;

    let meta = file.metadata()?;
    if !meta.file_type().is_file() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "Target is not a regular file",
        ));
    }

    let current_uid = unsafe { libc::geteuid() };
    if meta.uid() != current_uid {
        return Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            "Target file is not owned by current user",
        ));
    }

    if (meta.permissions().mode() & 0o077) != 0 {
        return Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            "Target file permissions must not allow group or other access",
        ));
    }

    if meta.nlink() > 1 {
        return Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            "Target file has multiple hard links",
        ));
    }

    if meta.len() > MAX_REGISTRY_FILE_SIZE {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "File size exceeds 1 MiB maximum threshold",
        ));
    }

    let mut data = Vec::with_capacity(meta.len().min(MAX_REGISTRY_FILE_SIZE) as usize);
    let mut bounded_reader = file.take(MAX_REGISTRY_FILE_SIZE + 1);
    bounded_reader.read_to_end(&mut data)?;

    if data.len() as u64 > MAX_REGISTRY_FILE_SIZE {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "File stream expanded beyond 1 MiB cap",
        ));
    }

    Ok(data)
}

/// Validates IEEE 802 MAC address format (e.g. AA:BB:CC:DD:EE:FF or AA-BB-CC-DD-EE-FF).
pub fn is_valid_mac(mac: &str) -> bool {
    if mac.is_empty() || mac != mac.trim() {
        return false;
    }
    let parts: Vec<&str> = if mac.contains(':') {
        mac.split(':').collect()
    } else if mac.contains('-') {
        mac.split('-').collect()
    } else {
        return false;
    };

    if parts.len() != 6 {
        return false;
    }

    for part in parts {
        if part.len() != 2 || !part.chars().all(|c| c.is_ascii_hexdigit()) {
            return false;
        }
    }
    true
}

/// Validates that a MAC address is a valid, unicast hardware address.
/// Rejects:
/// - Malformed MAC addresses
/// - All-zero addresses (00:00:00:00:00:00)
/// - Broadcast addresses (FF:FF:FF:FF:FF:FF)
/// - Multicast addresses (least significant bit of first octet is 1, e.g. 01:00:5E:...)
pub fn is_valid_unicast_mac(mac: &str) -> bool {
    if !is_valid_mac(mac) {
        return false;
    }
    let parts: Vec<&str> = if mac.contains(':') {
        mac.split(':').collect()
    } else {
        mac.split('-').collect()
    };

    let mut bytes = [0u8; 6];
    for (i, part) in parts.iter().enumerate() {
        match u8::from_str_radix(part, 16) {
            Ok(b) => bytes[i] = b,
            Err(_) => return false,
        }
    }

    // Reject all-zero
    if bytes.iter().all(|&b| b == 0) {
        return false;
    }

    // Reject broadcast
    if bytes.iter().all(|&b| b == 0xFF) {
        return false;
    }

    // Reject multicast (bit 0 of the first octet is 1)
    if (bytes[0] & 0x01) != 0 {
        return false;
    }

    true
}

fn is_bidi_or_invisible(c: char) -> bool {
    matches!(
        c,
        '\u{00A0}'
            | '\u{200B}'..='\u{200F}'
            | '\u{2028}'..='\u{202E}'
            | '\u{2066}'..='\u{2069}'
            | '\u{FEFF}'
    )
}

/// Validates device alias (max 64 chars, printable UTF-8, no control or bidi override characters).
pub fn is_valid_alias(alias: &str) -> bool {
    if alias.chars().any(|c| c.is_control() || is_bidi_or_invisible(c)) {
        return false;
    }
    let trimmed = alias.trim();
    !trimmed.is_empty() && trimmed.chars().count() <= 64
}

/// Validates network interface name (alphanumeric, dots, dashes, underscores, max 16 chars, no leading dash).
pub fn is_safe_iface(iface: &str) -> bool {
    if iface.is_empty()
        || iface.len() > 16
        || iface.starts_with('-')
        || iface == "."
        || iface == ".."
    {
        return false;
    }
    iface
        .chars()
        .all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-' || c == '.')
}

/// Checks if IPv4 address is in private (RFC 1918), loopback, or link-local range.
pub fn is_private_or_local_ipv4(ip: std::net::Ipv4Addr) -> bool {
    ip.is_loopback() || ip.is_private() || ip.is_link_local()
}

/// Parses an exact IPv4 string and verifies it belongs to a private, loopback, or link-local range.
/// Rejects leading dashes, whitespace, control characters, shell metacharacters, and public/special IPs.
pub fn parse_private_target_ipv4(raw: &str) -> Option<std::net::Ipv4Addr> {
    if raw.is_empty() || raw.starts_with('-') || raw.len() > 15 {
        return None;
    }
    let ip = raw.parse::<std::net::Ipv4Addr>().ok()?;
    if !is_private_or_local_ipv4(ip) {
        return None;
    }
    Some(ip)
}

/// Validates a strict RFC 1123 ASCII hostname (no leading dash, whitespace, control chars, or shell metacharacters).
pub fn is_valid_hostname(host: &str) -> bool {
    if host.is_empty() || host.len() > 253 || host.starts_with('-') || host.ends_with('.') || host.starts_with('.') {
        return false;
    }
    if host.bytes().all(|b| b.is_ascii_digit() || b == b'.') {
        // Purely numeric dotted strings must be valid IPv4 addresses, not arbitrary hostnames.
        return host.parse::<std::net::Ipv4Addr>().is_ok();
    }
    for label in host.split('.') {
        if label.is_empty() || label.len() > 63 {
            return false;
        }
        if label.starts_with('-') || label.ends_with('-') {
            return false;
        }
        if !label.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-') {
            return false;
        }
    }
    true
}

/// Validates an SSH destination (must be a private/local IPv4 address or strict RFC 1123 hostname).
/// Explicitly blocks option injection (leading `-`, `-oProxyCommand`), whitespace, control chars, and shell metacharacters.
pub fn is_valid_ssh_destination(dest: &str) -> bool {
    if dest.is_empty() || dest.starts_with('-') {
        return false;
    }
    if let Ok(ip) = dest.parse::<std::net::Ipv4Addr>() {
        return is_private_or_local_ipv4(ip);
    }
    if dest.bytes().all(|b| b.is_ascii_digit() || b == b'.') {
        return false;
    }
    is_valid_hostname(dest)
}

/// Builds hardened SSH arguments for a private/local IPv4 target.
/// Disables escape sequences (`-e none`) and terminates options with `--` before the destination.
pub fn build_ssh_args(ip_str: &str) -> Option<Vec<String>> {
    let ip = parse_private_target_ipv4(ip_str)?;
    Some(vec![
        "-e".to_string(),
        "none".to_string(),
        "--".to_string(),
        ip.to_string(),
    ])
}

fn is_valid_port_str(port_str: &str) -> Option<u16> {
    if port_str.is_empty()
        || port_str.len() > 5
        || port_str.starts_with('0')
        || !port_str.bytes().all(|b| b.is_ascii_digit())
    {
        return None;
    }
    let port: u16 = port_str.parse().ok()?;
    if port == 0 { None } else { Some(port) }
}

/// Validates an external web launcher URL strictly to `http://` or `https://` with valid host and optional port.
/// Rejects `file:`, `javascript:`, `data:`, userinfo (`@`), backslashes, whitespace, control/bidi chars, and leading dashes.
pub fn validate_web_url(raw: &str) -> Option<String> {
    if raw.is_empty() || raw.len() > 2048 {
        return None;
    }
    if raw.chars().any(|c| c.is_whitespace() || c.is_control() || is_bidi_or_invisible(c) || c == '\\') {
        return None;
    }
    let (scheme, rest) = if let Some(r) = raw.strip_prefix("https://").or_else(|| {
        raw.get(..8).filter(|p| p.eq_ignore_ascii_case("https://")).map(|_| &raw[8..])
    }) {
        ("https", r)
    } else {
        let r = raw.strip_prefix("http://").or_else(|| {
            raw.get(..7).filter(|p| p.eq_ignore_ascii_case("http://")).map(|_| &raw[7..])
        })?;
        ("http", r)
    };

    let authority_end = rest.find(['/', '?', '#']).unwrap_or(rest.len());
    let authority = &rest[..authority_end];
    let suffix = &rest[authority_end..];

    if authority.is_empty() || authority.contains('@') {
        return None;
    }

    let (host, port_part) = match authority.split_once(':') {
        Some((h, p)) => {
            if p.contains(':') {
                return None;
            }
            let port = is_valid_port_str(p)?;
            (h, Some(port))
        }
        None => (authority, None),
    };

    if !is_valid_hostname(host) {
        return None;
    }

    if let Some(port) = port_part {
        Some(format!("{}://{}:{}{}", scheme, host, port, suffix))
    } else {
        Some(format!("{}://{}{}", scheme, host, suffix))
    }
}

/// Builds a validated `http://` or `https://` URL for a private/local IPv4 host and non-zero port.
pub fn build_web_url(ip_str: &str, port: u16) -> Option<String> {
    let ip = parse_private_target_ipv4(ip_str)?;
    if port == 0 {
        return None;
    }
    let proto = if port == 443 { "https" } else { "http" };
    let candidate = if port == 80 || port == 443 {
        format!("{}://{}", proto, ip)
    } else {
        format!("{}://{}:{}", proto, ip, port)
    };
    validate_web_url(&candidate)
}
