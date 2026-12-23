# GW Browser VPN (`chrome-gw-client`)

A cross-browser (**Chrome MV3** & **Firefox MV3**) browser-only VPN extension backed by a local **`mihomo`** daemon.

- Routes **only browser traffic** (leaves macOS system proxy and other apps untouched)
- Supports **VLESS + XTLS-Reality (`xtls-rprx-vision`, `fp=chrome`, `X25519MLKEM768`)**, **VLESS TCP**, **VMess (Shadowrocket & V2RayN)**, and **ShadowsocksR (SSR)**
- Supports Shadowrocket `.module` split DoH DNS configs
- Zero Node/npm dependencies — pure Vanilla JS extension + Python 3 stdlib scripts
- All credentials, subscription URLs, and generated configs stay inside gitignored `local/`

---

## One-Command Setup (macOS)

```bash
./setup.sh
```

`setup.sh` will:
1. Install `mihomo` via Homebrew (if not already installed)
2. Prompt for your Shadowrocket subscription URL & optional `.module` URL and save them to gitignored `.env` (see [.env.example](.env.example))
3. Fetch & convert your subscription into `local/config.yaml` and generate an API secret in `local/secret.txt`
4. Build the extensions into `dist/chrome/` and `dist/firefox/`
5. Start the local `mihomo` daemon and print your API secret

To refresh your subscription nodes later, simply re-run `./setup.sh`.

---

## Load the Extension

### Chrome
1. Open `chrome://extensions`
2. Enable **Developer mode** (top right)
3. Click **Load unpacked** and select `dist/chrome`

### Firefox
1. Open `about:debugging#/runtime/this-firefox`
2. Click **Load Temporary Add-on...** and select `dist/firefox/manifest.json`
   *(For permanent installation in Firefox, sign it as an unlisted self-distributed add-on on AMO or use Firefox Developer Edition / Nightly with `xpinstall.signatures.required = false`.)*

### Connect
1. Click the **GW Browser VPN** toolbar icon.
2. Open **⚙️ Settings**, paste your **API Secret** from `local/secret.txt`, and click **Save & Connect**.
3. Pick a node (or `AUTO-FASTEST`), choose **Rule (CN Direct)** or **Global**, and flip **Browser Proxy ON**.

---

## Daemon Commands

```bash
./daemon/gw-daemon.sh status              # Check status & print API secret
./daemon/gw-daemon.sh stop                # Stop mihomo
./daemon/gw-daemon.sh restart             # Restart mihomo
./daemon/gw-daemon.sh logs                # Tail daemon logs
./daemon/gw-daemon.sh install-autostart   # Auto-start mihomo on macOS login
./daemon/gw-daemon.sh uninstall-autostart # Disable auto-start
```
