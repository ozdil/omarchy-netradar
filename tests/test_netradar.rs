use std::fs;
use std::io::Write;
use std::os::unix::fs::{PermissionsExt, symlink};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::Duration;

fn unique_temp_dir(label: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!(
        "netradar_test_{}_{}_{}",
        label,
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0)
    ));
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).unwrap();
    let mut perms = fs::metadata(&dir).unwrap().permissions();
    perms.set_mode(0o700);
    fs::set_permissions(&dir, perms).unwrap();
    dir
}

fn engine_cmd() -> Command {
    Command::new(env!("CARGO_BIN_EXE_netradar-engine"))
}

#[test]
fn test_cli_help() {
    let output = engine_cmd()
        .arg("--help")
        .output()
        .expect("Failed to run netradar-engine --help");
    assert!(output.status.success());
    let stdout = String::from_utf8_lossy(&output.stdout);
    assert!(stdout.contains("NetRadar Engine"));
    assert!(stdout.contains("--scan"));
    assert!(stdout.contains("--ping"));
}

#[test]
fn test_cli_scan_json_output() {
    let state_dir = unique_temp_dir("scan_state");
    let output = engine_cmd()
        .env("XDG_STATE_HOME", &state_dir)
        .arg("--scan")
        .output()
        .expect("Failed to run netradar-engine --scan");
    let _ = fs::remove_dir_all(&state_dir);
    assert!(output.status.success());
    let stdout = String::from_utf8_lossy(&output.stdout);

    // Output must be valid JSON matching ScanResult schema
    let json: serde_json::Value = serde_json::from_str(&stdout).expect("Output must be valid JSON");
    assert!(json.get("interface").is_some());
    assert!(json.get("local_ip").is_some());
    assert!(json.get("gateway").is_some());
    assert!(json.get("devices").is_some());

    let devices = json["devices"].as_array().expect("devices must be an array");
    assert!(!devices.is_empty(), "Must detect at least the local host");

    let first = &devices[0];
    assert!(first.get("ip").is_some());
    assert!(first.get("mac").is_some());
    assert!(first.get("vendor").is_some());
    assert!(first.get("category").is_some());
}

#[test]
fn test_cli_status() {
    let state_dir = unique_temp_dir("status_state");
    let output = engine_cmd()
        .env("XDG_STATE_HOME", &state_dir)
        .arg("--status")
        .output()
        .expect("Failed to run netradar-engine --status");
    let _ = fs::remove_dir_all(&state_dir);
    assert!(output.status.success());
    let stdout = String::from_utf8_lossy(&output.stdout);
    assert!(stdout.contains("NetRadar:"));
    assert!(stdout.contains("devices on"));
}

#[test]
fn test_atomic_file_and_symlink_rejection() {
    use netradar_engine::security::{atomic_write_0600, safe_read_0600};

    let test_dir = unique_temp_dir("sec");
    let target_file = test_dir.join("test_sec_device.json");
    let content = b"{\"TEST\":\"DATA\"}";

    atomic_write_0600(&target_file, content).expect("atomic write should succeed");
    let meta = fs::metadata(&target_file).unwrap();
    assert_eq!(meta.permissions().mode() & 0o777, 0o600);
    assert_eq!(safe_read_0600(&target_file).unwrap(), content);

    // Reject live symlink on read and write
    let symlink_path = test_dir.join("symlink_target");
    symlink(&target_file, &symlink_path).unwrap();
    assert!(safe_read_0600(&symlink_path).is_err());
    assert!(atomic_write_0600(&symlink_path, b"{}").is_err());

    // Reject dangling symlink on write
    let dangling_target = test_dir.join("does_not_exist");
    let dangling_link = test_dir.join("dangling_link");
    symlink(&dangling_target, &dangling_link).unwrap();
    assert!(atomic_write_0600(&dangling_link, b"{}").is_err());
    assert!(!dangling_target.exists());

    // Reject group/other-readable permissions on read
    let mut perms = fs::metadata(&target_file).unwrap().permissions();
    perms.set_mode(0o644);
    fs::set_permissions(&target_file, perms).unwrap();
    assert!(safe_read_0600(&target_file).is_err());

    let _ = fs::remove_dir_all(&test_dir);
}

#[test]
fn test_cli_input_validation_ping_invalid_ip() {
    let output = engine_cmd()
        .args(["--ping", "not-an-ip"])
        .output()
        .expect("Failed to execute");
    assert!(!output.status.success(), "Invalid IP must be rejected");
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(stderr.contains("Invalid IPv4 address"));
}

#[test]
fn test_cli_input_validation_ping_public_ip() {
    let output = engine_cmd()
        .args(["--ping", "8.8.8.8"])
        .output()
        .expect("Failed to execute");
    assert!(!output.status.success(), "Public IP must be rejected for ping");
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(stderr.contains("private or local subnet"));
}

#[test]
fn test_cli_input_validation_set_alias_invalid_mac() {
    let output = engine_cmd()
        .args(["--set-alias", "MALICIOUS_MAC", "MyDevice"])
        .output()
        .expect("Failed to execute");
    assert!(!output.status.success(), "Malformed MAC must be rejected");
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(stderr.contains("Invalid MAC address format"));
}

#[test]
fn test_cli_set_alias_stdin_and_json_escaping() {
    let state_dir = unique_temp_dir("alias_state");
    let mut child = engine_cmd()
        .env("XDG_STATE_HOME", &state_dir)
        .args(["--set-alias", "11-22-33-44-55-66"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .expect("Failed to spawn process");

    if let Some(mut stdin) = child.stdin.take() {
        stdin.write_all(b"Office \"Core\" \\ Switch\n").unwrap();
    }
    let output = child.wait_with_output().expect("Failed to wait on child");
    assert!(output.status.success(), "Setting alias via stdin must succeed");
    let stdout = String::from_utf8_lossy(&output.stdout);
    let parsed: serde_json::Value =
        serde_json::from_str(&stdout).expect("Alias output must remain valid JSON");
    assert_eq!(parsed["success"], true);
    assert_eq!(parsed["mac"], "11:22:33:44:55:66");
    assert_eq!(parsed["alias"], "Office \"Core\" \\ Switch");

    let saved = fs::read_to_string(state_dir.join("omarchy/netradar/devices.json")).unwrap();
    assert!(saved.contains("11:22:33:44:55:66"));
    let _ = fs::remove_dir_all(&state_dir);
}

#[test]
fn test_cli_input_validation_trust_invalid_mac() {
    let output = engine_cmd()
        .args(["--trust", "ZZ:ZZ:ZZ:ZZ:ZZ:ZZ"])
        .output()
        .expect("Failed to execute");
    assert!(!output.status.success(), "Invalid hex MAC must be rejected");
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(stderr.contains("Invalid MAC address format"));
}

#[test]
fn test_cli_input_validation_traffic_invalid_iface() {
    for bad in ["eth0;rm -rf", "-a", "--help", "..", "lo\n"] {
        let output = engine_cmd()
            .args(["--traffic", bad])
            .output()
            .expect("Failed to execute");
        assert!(!output.status.success(), "Dangerous interface '{bad}' must be rejected");
        let stderr = String::from_utf8_lossy(&output.stderr);
        assert!(stderr.contains("Invalid network interface name"));
    }
}

#[test]
fn test_cli_ssh_rejects_option_injection_and_invalid_targets() {
    for bad in [
        "-oProxyCommand=id",
        "--proxy=evil",
        "-Jattacker",
        "192.168.1.1;id",
        "192.168.1.1\n",
        "user@192.168.1.1",
        "8.8.8.8",
        "999.999.999.999",
        "router.local",
        " 192.168.1.1",
    ] {
        let output = engine_cmd()
            .args(["--ssh", bad])
            .output()
            .expect("Failed to execute --ssh");
        assert!(!output.status.success(), "--ssh must reject '{bad}'");
    }
}

#[test]
fn test_cli_web_rejects_invalid_targets_and_ports() {
    for bad_ip in ["-oProxyCommand=id", "file:///etc/passwd", "javascript:alert(1)", "8.8.8.8", "192.168.1.1/admin"] {
        let output = engine_cmd()
            .args(["--web", bad_ip])
            .output()
            .expect("Failed to execute --web");
        assert!(!output.status.success(), "--web must reject IP '{bad_ip}'");
    }
    for bad_port in ["0", "080", "65536", "99999", "-1", "abc", "80;id"] {
        let output = engine_cmd()
            .args(["--web", "192.168.1.1", bad_port])
            .output()
            .expect("Failed to execute --web");
        assert!(!output.status.success(), "--web must reject port '{bad_port}'");
    }
}

#[test]
fn test_security_ssh_and_url_validators() {
    use netradar_engine::security::{
        build_ssh_args, build_web_url, is_safe_iface, is_valid_alias, is_valid_hostname,
        is_valid_ssh_destination, validate_web_url,
    };

    // SSH destination validation
    assert!(is_valid_ssh_destination("192.168.1.1"));
    assert!(is_valid_ssh_destination("10.0.0.5"));
    assert!(is_valid_ssh_destination("router.local"));
    assert!(!is_valid_ssh_destination("-oProxyCommand=id"));
    assert!(!is_valid_ssh_destination("-e"));
    assert!(!is_valid_ssh_destination("192.168.1.1;id"));
    assert!(!is_valid_ssh_destination("192.168.1.1 id"));
    assert!(!is_valid_ssh_destination("192.168.1.1\n"));
    assert!(!is_valid_ssh_destination("user@192.168.1.1"));
    assert!(!is_valid_ssh_destination("8.8.8.8"));
    assert!(!is_valid_ssh_destination("999.999.999.999"));

    // SSH argv builder always passes -e none -- <ip>
    assert_eq!(
        build_ssh_args("192.168.1.25"),
        Some(vec![
            "-e".to_string(),
            "none".to_string(),
            "--".to_string(),
            "192.168.1.25".to_string(),
        ])
    );
    assert!(build_ssh_args("-oProxyCommand=id").is_none());
    assert!(build_ssh_args("8.8.8.8").is_none());

    // Hostname validation
    assert!(is_valid_hostname("nas-01.home.arpa"));
    assert!(!is_valid_hostname("-bad.local"));
    assert!(!is_valid_hostname("bad-.local"));
    assert!(!is_valid_hostname(".leading.dot"));
    assert!(!is_valid_hostname("trailing.dot."));
    assert!(!is_valid_hostname("999.999.999.999"));
    assert!(!is_valid_hostname("bad host"));

    // Web URL validation
    assert_eq!(validate_web_url("http://192.168.1.1"), Some("http://192.168.1.1".to_string()));
    assert_eq!(validate_web_url("https://192.168.1.1:8443/ui"), Some("https://192.168.1.1:8443/ui".to_string()));
    assert_eq!(validate_web_url("http://router.local:8080"), Some("http://router.local:8080".to_string()));
    assert!(validate_web_url("file:///etc/passwd").is_none());
    assert!(validate_web_url("javascript:alert(1)").is_none());
    assert!(validate_web_url("data:text/html,<script>alert(1)</script>").is_none());
    assert!(validate_web_url("ftp://192.168.1.1").is_none());
    assert!(validate_web_url("http://-oProxyCommand").is_none());
    assert!(validate_web_url("http://192.168.1.1:0").is_none());
    assert!(validate_web_url("http://192.168.1.1:65536").is_none());
    assert!(validate_web_url("http://192.168.1.1:080").is_none());
    assert!(validate_web_url("http://user:pass@192.168.1.1").is_none());
    assert!(validate_web_url("http://192.168.1.1\\evil").is_none());
    assert!(validate_web_url("http://192.168.1.1\r\n").is_none());
    assert!(validate_web_url("http://192.168.1.1/\u{202e}exe").is_none());

    // build_web_url
    assert_eq!(build_web_url("192.168.1.1", 80), Some("http://192.168.1.1".to_string()));
    assert_eq!(build_web_url("192.168.1.1", 443), Some("https://192.168.1.1".to_string()));
    assert_eq!(build_web_url("192.168.1.1", 8080), Some("http://192.168.1.1:8080".to_string()));
    assert!(build_web_url("192.168.1.1", 0).is_none());
    assert!(build_web_url("8.8.8.8", 80).is_none());
    assert!(build_web_url("-oProxyCommand=id", 80).is_none());

    // Interface & alias guards
    assert!(is_safe_iface("wlan0"));
    assert!(is_safe_iface("eth0.100"));
    assert!(!is_safe_iface("-a"));
    assert!(!is_safe_iface("."));
    assert!(!is_safe_iface(".."));
    assert!(!is_safe_iface("eth0\n"));
    assert!(!is_valid_alias("bad\nalias"));
    assert!(!is_valid_alias("bad\u{202e}alias"));
    assert!(is_valid_alias("Ozan's Laptop (Wi-Fi)"));
}

#[test]
fn test_bounded_read_file_size_limit() {
    use netradar_engine::security::safe_read_0600;

    let test_dir = unique_temp_dir("oversize");
    let target_file = test_dir.join("oversized.json");
    let oversize_data = vec![b'A'; (1024 * 1024) + 100];
    fs::write(&target_file, &oversize_data).unwrap();
    let mut perms = fs::metadata(&target_file).unwrap().permissions();
    perms.set_mode(0o600);
    fs::set_permissions(&target_file, perms).unwrap();

    assert!(safe_read_0600(&target_file).is_err());

    let _ = fs::remove_dir_all(&test_dir);
}

#[test]
fn test_zero_emojis_in_source_code() {
    let manifest_dir = std::env::var("CARGO_MANIFEST_DIR").unwrap_or_else(|_| ".".to_string());
    let src_dir = Path::new(&manifest_dir).join("src");

    for entry in fs::read_dir(src_dir).unwrap() {
        let entry = entry.unwrap();
        let path = entry.path();
        if path.extension().map(|s| s == "rs").unwrap_or(false) {
            let content = fs::read_to_string(&path).unwrap();
            for (line_no, line) in content.lines().enumerate() {
                for c in line.chars() {
                    let code = c as u32;
                    if (0xE000..=0xF8FF).contains(&code) || (0xF0000..=0x10FFFD).contains(&code) {
                        continue;
                    }
                    let is_emoji = (0x1F300..=0x1F9FF).contains(&code)
                        || (0x2600..=0x27BF).contains(&code)
                        || (0x1F600..=0x1F64F).contains(&code)
                        || (0x1F680..=0x1F6FF).contains(&code)
                        || (0x2300..=0x23FF).contains(&code);
                    assert!(
                        !is_emoji,
                        "Emoji detected in {}:{} character '{}'",
                        path.display(),
                        line_no + 1,
                        c
                    );
                }
            }
        }
    }
}

#[test]
fn test_is_valid_unicast_mac() {
    use netradar_engine::security::is_valid_unicast_mac;

    assert!(is_valid_unicast_mac("00:1A:2B:3C:4D:5E"));
    assert!(is_valid_unicast_mac("52:54:00:12:34:56"));
    assert!(is_valid_unicast_mac("A0:B1:C2:D3:E4:F5"));
    assert!(is_valid_unicast_mac("00-1A-2B-3C-4D-5E"));

    assert!(!is_valid_unicast_mac("01:00:5E:00:00:01"));
    assert!(!is_valid_unicast_mac("33:33:00:00:00:01"));
    assert!(!is_valid_unicast_mac("01:80:C2:00:00:00"));
    assert!(!is_valid_unicast_mac("FF:FF:FF:FF:FF:FF"));
    assert!(!is_valid_unicast_mac("ff:ff:ff:ff:ff:ff"));
    assert!(!is_valid_unicast_mac("00:00:00:00:00:00"));
    assert!(!is_valid_unicast_mac(""));
    assert!(!is_valid_unicast_mac("invalid"));
    assert!(!is_valid_unicast_mac(" 00:1A:2B:3C:4D:5E "));
    assert!(!is_valid_unicast_mac("00:11:22:33:44"));
    assert!(!is_valid_unicast_mac("00:11:22:33:44:55:66"));
    assert!(!is_valid_unicast_mac("GG:11:22:33:44:55"));
}

#[test]
fn test_safe_storage_hardlink_rejection() {
    use netradar_engine::security::{atomic_write_0600, safe_read_0600};

    let test_dir = unique_temp_dir("hardlink");
    let target_file = test_dir.join("original.json");
    let link_file = test_dir.join("hardlink.json");

    atomic_write_0600(&target_file, b"{\"test\": \"data\"}").expect("Initial write should succeed");
    fs::hard_link(&target_file, &link_file).expect("Hardlink creation should succeed");

    assert!(safe_read_0600(&target_file).is_err(), "safe_read_0600 must reject hardlinked file");
    assert!(atomic_write_0600(&target_file, b"{\"test\": \"overwrite\"}").is_err(), "atomic_write_0600 must reject hardlinked file");

    let _ = fs::remove_dir_all(&test_dir);
}

#[test]
fn test_spawn_isolated_no_new_privs() {
    use netradar_engine::security::run_with_monotonic_deadline;

    let output_bytes = run_with_monotonic_deadline(
        "cat",
        &["/proc/self/status"],
        Duration::from_secs(2),
    ).expect("Execution of cat should succeed");

    let status_str = String::from_utf8_lossy(&output_bytes);
    let no_new_privs_line = status_str
        .lines()
        .find(|line| line.starts_with("NoNewPrivs:"))
        .expect("NoNewPrivs line must exist in /proc/self/status");

    assert_eq!(
        no_new_privs_line.trim(),
        "NoNewPrivs:\t1",
        "Subprocess must run with PR_SET_NO_NEW_PRIVS kernel confinement"
    );
}

#[test]
fn test_cli_version() {
    let output = engine_cmd()
        .arg("--version")
        .output()
        .expect("Failed to run netradar-engine --version");
    assert!(output.status.success());
    let stdout = String::from_utf8_lossy(&output.stdout);
    assert!(stdout.contains(&format!("netradar-engine {}", env!("CARGO_PKG_VERSION"))));
}

#[test]
fn test_expanded_oui_lookup() {
    use netradar_engine::oui::lookup_vendor;

    let vestel = lookup_vendor("64:D8:1B:11:22:33");
    assert_eq!(vestel.name, "Vestel Smart TV");
    assert_eq!(vestel.category, "tv");

    let intel = lookup_vendor("4C:A9:54:AA:BB:CC");
    assert_eq!(intel.name, "Intel Corporation");
    assert_eq!(intel.category, "pc");

    let wnc = lookup_vendor("E8:C7:CF:12:34:56");
    assert_eq!(wnc.name, "WNC Corporation");
    assert_eq!(wnc.category, "router");

    let lg = lookup_vendor("2C:2B:F9:01:02:03");
    assert_eq!(lg.name, "LG Electronics");
    assert_eq!(lg.category, "tv");

    // Previously lowercase prefix "844bf0" must match
    let huawei = lookup_vendor("84:4B:F0:11:22:33");
    assert_eq!(huawei.name, "Huawei Device Co.");
    assert_eq!(huawei.category, "phone");

    // Multibyte UTF-8 input must never panic on slicing
    let invalid = lookup_vendor("éééééé");
    assert_eq!(invalid.name, "Unknown Device");
}

#[test]
fn test_local_hostname_and_hosts_map() {
    use netradar_engine::scanner::{get_local_hostname, load_hosts_map};

    let hostname = get_local_hostname();
    assert!(!hostname.is_empty(), "Hostname should never be empty");

    let hosts_map = load_hosts_map();
    if !hosts_map.is_empty() {
        assert!(hosts_map.contains_key("127.0.0.1") || hosts_map.contains_key("::1"));
    }
}
