# Changelog

All notable changes to this project will be documented in this file.

## [1.4.0] - 2026-12-29

### Added
- Omarchy 4.6 / Qt 6.12 compatibility: qualified `Commons.Color.*` references and standardized theme tokens (`vertical`, `barSize`, `foreground`, `accent`, `urgent`, `warning`, `textSecondary`, `textTertiary`, `subtleFill`, `hoverFill`, `selectedFill`, `fontFamily`) in `Panel.qml`.
- Vertical bar indicator badge and active/inactive `barForeground` icon tinting in `Panel.qml`.
- Loading, empty, and error states with Retry controls in `Panel.qml` and `qml/MainWindow.qml`.
- Hardened SSH/Web/hostname validation helpers in `src/security.rs` (`parse_private_target_ipv4`, `is_valid_hostname`, `is_valid_ssh_destination`, `build_ssh_args`, `validate_web_url`, `build_web_url`) with regression tests in `tests/test_netradar.rs`.
- `omarchy-shell ozdil.netradar toggle` integration, `--standalone` / `--cli` flags, and `env -i` allowlist preservation in `netradar-dashboard`.
- GitHub Actions CI workflow (`.github/workflows/ci.yml`) running `cargo clippy --all-targets -- -D warnings`, `cargo test`, `shellcheck`, and manifest validation.

### Changed
- Removed self-asserted `"verified": true` from `manifest.json` and removed hardcoded fallback home directory paths across QML and shell launchers in favor of XDG variables.
- Updated `qml/theme/Theme.qml` to convert color strings with `Qt.color()` before channel access, auto-detect light themes by relative luminance when `mode` is absent, use a single `"JetBrainsMono Nerd Font"` family, and read `$XDG_STATE_HOME/omarchy/current`.
- Updated `src/main.rs` to read stdin aliases via `BufRead::read_line`, pass `-e none --` before SSH destinations across all terminal launchers, pass `--` to `xdg-open`, reject invalid `--web` ports instead of silently falling back to 80, exit non-zero when launcher spawn fails, and serialize all JSON output via `serde_json::json!`.
- Updated `src/scanner.rs` to honor `$XDG_STATE_HOME` without `/tmp` fallback, validate `iface` before invoking `ip -j -4 addr show dev`, match exact interface names in `/proc/net/dev`, bound rDNS worker threads and neighbor/registry sizes, normalize MAC separators, respect subnet masks `/24`-`/30` during active sweeps, and sort IPv4 addresses numerically.
- Bumped version across `manifest.json`, `Cargo.toml`, `Cargo.lock`, `qml/MainWindow.qml`, `README.md`, and `README.tr.md` to `1.4.0`.

### Fixed
- Fixed `qt612-unqualified-color` and legacy `Color.m3surface` / `Color.muted` palette usages in `Panel.qml`.
- Fixed search input keyboard shortcut capture (`blocked: searchInput.activeFocus`), About modal clipping/language/icon bugs, and conflicting `NumberAnimation on rotation` bindings in `Panel.qml` and `qml/MainWindow.qml`.
- Fixed immutable array/object updates for QML reactivity on `pingProc` and `probeProc`, and UTF-8 byte counting in `qml/BoundedTextInput.qml`.
- Fixed `atomic_write_0600` dangling symlink check, `0700` parent enforcement, random temp filenames, cleanup on failure, and `safe_read_0600` `O_NOFOLLOW` + `fstat` + `0600` permission verification.
- Fixed lowercase Huawei OUI prefix (`844bf0` -> `844BF0`) and non-ASCII slicing panic guard in `src/oui.rs`.
- Fixed `[ARP SPOOFING ALERTI!]` typo in `src/main.rs` and `wl-copy --` / `notify-send --` option guards.
- Fixed predictable `/tmp` paths in `tests/test_netradar.rs` and isolated test state via `XDG_STATE_HOME`.

## [1.3.3] - 2026-10

### Security
- Transferred device nicknames via stdin, added `BoundedTextInput` with bounded clipboard reads, and removed legacy unpinned `PKGBUILD` from the source tree.
