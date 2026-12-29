# NetRadar - Omarchy Linux İçin Yerel Ağ Tarayıcısı ve Cihaz Radarı

[![Version](https://img.shields.io/badge/Version-1.4.0-00e5ff?style=for-the-badge)](CHANGELOG.md)
[![License: MIT](https://img.shields.io/badge/License-MIT-22c55e?style=for-the-badge)](LICENSE)
[![Buy Me A Coffee](https://img.shields.io/badge/Buy_Me_A_Coffee-Support_Development-FFDD00?style=for-the-badge&logo=buy-me-a-coffee&logoColor=black)](https://buymeacoffee.com/ozdil)

![NetRadar Preview](preview.png)

> **Omarchy Linux masaüstü ortamı için ultra hızlı, minimalist ve güvenli yerel ağ tarayıcısı ve cihaz radarı.**

Yerel **Quickshell (QML)** ve sertleştirilmiş **Rust Motoru (`netradar-engine`)** ile geliştirilen NetRadar; root yetkisine ihtiyaç duymadan, donanım üreticisi tespiti ve tam Wayland/Omarchy 4.6 tema uyumuyla yerel Wi-Fi ve Ethernet ağınızdaki cihazları izler.

---

## Yetenekler ve Özellikler

- **Root Yetkisi Olmadan Hızlı Keşif (Zero Root / No Setuid):**
  - Çekirdek komşuluk tablosu (`ip -j neigh`, `ip -j route`, `ip -j -4 addr`), `/24`-`/30` yerel alt ağlar için sınırlı mDNS UDP taraması ve zaman aşımlı ters DNS çözümlemesi ile tamamen kullanıcı yetkileriyle çalışır.
  - Tehlikeli raw paket sürücüsü veya setuid yetki yükseltmesi gerektirmez.
- **Anında Donanım Üreticisi (OUI) Tespiti:**
  - Gömülü yüksek hızlı MAC ön eki arama tablosu.
  - Apple, Samsung, Intel, Google, Xiaomi, Huawei, Amazon, Raspberry Pi, Espressif (IoT), TP-Link, MikroTik, Cisco vb. cihazları otomatik sınıflandırır.
- **Wayland Pano Entegrasyonu:**
  - IP ve MAC adresleri için `wl-copy --` ile güvenli tek tıkla kopyalama hapları ve anlık görsel geri bildirim banner'ı.
- **Güvenli SSH ve Web Başlatıcıları:**
  - Tespit edilen cihazların web arayüzlerine (`--web`, yalnızca `http://` ve `https://`, port `1-65535`, `xdg-open --`) veya SSH oturumlarına (`--ssh`, `ssh -e none -- <ip>`) doğrudan güvenli terminal/tarayıcı fallback zinciri (`xdg-terminal-exec`, `ghostty`, `foot`, `alacritty`, `kitty`) üzerinden bağlanma.
- **Klavye Odaklı Navigasyon:**
  - Ok tuşlarıyla seçim, `p` (ping), `w` (web arayüzü), `h` (ssh), `c` (ip kopyala), `t` (güven durumu), `r`/`s` (ağ tara) ve `a` (hakkında overlay) kısayolları.
- **Omarchy 4.6 / Qt 6.12 Dinamik Tema Desteği:**
  - Üst/yan bar widget'ında `Commons.Color.*` ve standart Omarchy 4.6 tema belirteçleri (sabit yüzey/metin hex rengi yok).
  - Bağımsız uygulamada `$XDG_STATE_HOME/omarchy/current/theme/colors.toml` üzerinden otomatik parlaklık (açık/koyu tema) algılama ve tekil `JetBrainsMono Nerd Font` tipografisi.
- **Çift Modlu Çalışma:**
  - **Quickshell Panel Widget'ı (`Panel.qml`)**: Yatay ve dikey bar uyumlu bildirim rozeti ve kompakt radar açılır menüsü.
  - **Bağımsız Masaüstü Uygulaması (`netradar`, `netradar-dashboard`, `qml/shell.qml`)**: `netradar-dashboard` öncelikle `omarchy-shell ozdil.netradar toggle` çağrısını dener; `--standalone` ve `--cli` seçeneklerini destekler.

---

## Kurulum ve Derleme

### Omarchy Eklentisini Ekleme
```bash
omarchy plugin add https://github.com/ozdil/omarchy-netradar.git
```

### Motoru Kaynaktan Derleme
```bash
cd ~/.config/omarchy/plugins/ozdil.netradar
cargo build --release --locked
install -m 755 target/release/netradar-engine ./netradar-engine
```

### Omarchy Shell Yapılandırması
`~/.config/omarchy/shell.json` dosyasında `bar.layout.right` altına ekleyin:
```json
{
  "id": "ozdil.netradar"
}
```

Kabuğu yeniden başlatın:
```bash
omarchy-restart-shell
```

---

## Güvenlik Standartları (Zero-Trust)

- Sadece RFC 1918, loopback ve link-local IPv4 blokları taranır; harici ağlara yönelik taramalar engellenir.
- SSH ve Web başlatıcıları önde `-` içeren argüman enjeksiyonlarını (örn. `-oProxyCommand`), boşluk/kontrol karakterlerini ve geçersiz portları reddeder.
- `$XDG_STATE_HOME/omarchy/netradar/devices.json` dosyası `0600` dosya ve `0700` dizin izinleriyle, `O_NOFOLLOW` + `fstat`, canlı/kırık symlink ve hardlink reddi uygulanarak atomik olarak depolanır.
- Tüm alt süreçler `PR_SET_NO_NEW_PRIVS`, izole süreç grubu, sınırlandırılmış tamponlar ve monotonik zaman aşımları ile çalıştırılır.

---

## Lisans

MIT Lisansı. Ayrıntılar için [LICENSE](LICENSE) dosyasına bakınız.
