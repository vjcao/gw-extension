#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOCAL_DIR="$ROOT_DIR/local"
CONFIG_FILE="$LOCAL_DIR/config.yaml"
SECRET_FILE="$LOCAL_DIR/secret.txt"
PID_FILE="$LOCAL_DIR/mihomo.pid"
LOG_FILE="$LOCAL_DIR/mihomo.log"
PLIST_PATH="$HOME/Library/LaunchAgents/io.gwclient.mihomo.plist"

mkdir -p "$LOCAL_DIR"

find_mihomo() {
  if [[ -x "$LOCAL_DIR/bin/mihomo" ]]; then
    echo "$LOCAL_DIR/bin/mihomo"
  elif command -v mihomo >/dev/null 2>&1; then
    command -v mihomo
  elif [[ -x /opt/homebrew/bin/mihomo ]]; then
    echo /opt/homebrew/bin/mihomo
  elif [[ -x /usr/local/bin/mihomo ]]; then
    echo /usr/local/bin/mihomo
  else
    return 1
  fi
}

cmd_install() {
  if find_mihomo >/dev/null 2>&1; then
    echo "mihomo is already installed at: $(find_mihomo)"
    return 0
  fi
  if [[ "$(uname -s)" == "Darwin" ]] && command -v brew >/dev/null 2>&1; then
    echo "Installing mihomo via Homebrew..."
    brew install mihomo
    return 0
  fi

  # Linux / WSL fallback: download latest official binary into local/bin/mihomo
  local os_name arch_name target
  os_name="$(uname -s | tr '[:upper:]' '[:lower:]')"
  arch_name="$(uname -m)"
  case "$arch_name" in
    x86_64|amd64) target="linux-amd64-compatible" ;;
    aarch64|arm64) target="linux-arm64" ;;
    *)
      echo "Unsupported architecture: $arch_name. Install mihomo manually from https://github.com/MetaCubeX/mihomo/releases" >&2
      exit 1
      ;;
  esac

  if [[ "$os_name" != "linux" ]]; then
    echo "Homebrew not found. Install mihomo manually from https://github.com/MetaCubeX/mihomo/releases" >&2
    exit 1
  fi

  mkdir -p "$LOCAL_DIR/bin"
  echo "Downloading latest mihomo release for $target..."
  python3 - "$target" "$LOCAL_DIR/bin/mihomo" <<'PY'
import gzip, os, re, sys, urllib.error, urllib.request

target, out_path = sys.argv[1], sys.argv[2]
req = urllib.request.Request(
    "https://github.com/MetaCubeX/mihomo/releases/latest",
    method="HEAD",
    headers={"User-Agent": "chrome-gw-client"},
)
with urllib.request.urlopen(req, timeout=20) as resp:
    final_url = resp.geturl()

m = re.search(r"/releases/tag/([^/?#]+)", final_url)
if not m:
    raise SystemExit(f"Could not resolve latest mihomo tag from {final_url}")
tag = m.group(1)

candidates = [target, "linux-amd64"] if target == "linux-amd64-compatible" else [target]
data = None
for cand in candidates:
    asset = f"mihomo-{cand}-{tag}.gz"
    url = f"https://github.com/MetaCubeX/mihomo/releases/download/{tag}/{asset}"
    print(f"Downloading {asset}...")
    try:
        req2 = urllib.request.Request(url, headers={"User-Agent": "chrome-gw-client"})
        with urllib.request.urlopen(req2, timeout=60) as resp:
            data = gzip.decompress(resp.read())
        break
    except urllib.error.HTTPError:
        continue

if data is None:
    raise SystemExit(f"Could not download mihomo {tag} for {target}")

with open(out_path, "wb") as f:
    f.write(data)
os.chmod(out_path, 0o755)
print(f"Installed mihomo -> {out_path}")
PY
}

cmd_import() {
  local mode="${1:-}"
  shift || true
  if [[ "$mode" == "--file" ]]; then
    local sub_file="${1:?Missing subscription file path}"
    local mod_arg=()
    if [[ -n "${2:-}" ]]; then
      mod_arg=(--module "$2")
    fi
    python3 "$ROOT_DIR/daemon/convert_sub.py" \
      --input "$sub_file" \
      "${mod_arg[@]}" \
      --output "$CONFIG_FILE" \
      --secret-file "$SECRET_FILE"
  elif [[ "$mode" == "--url" ]]; then
    local sub_url="${1:?Missing subscription URL}"
    local mod_arg=()
    if [[ -n "${2:-}" ]]; then
      mod_arg=(--module "$2")
    fi
    python3 "$ROOT_DIR/daemon/convert_sub.py" \
      --url "$sub_url" \
      "${mod_arg[@]}" \
      --output "$CONFIG_FILE" \
      --secret-file "$SECRET_FILE"
  else
    echo "Usage:"
    echo "  $0 import --file <subscription.txt> [gw.module]"
    echo "  $0 import --url <https://...> [gw.module]"
    exit 1
  fi
}

cmd_start() {
  local bin
  bin="$(find_mihomo)" || {
    echo "mihomo is not installed. Run: $0 install" >&2
    exit 1
  }
  if [[ ! -f "$CONFIG_FILE" ]]; then
    echo "No config found at $CONFIG_FILE. Run: $0 import --file <sub.txt> [gw.module]" >&2
    exit 1
  fi
  if [[ -f "$PID_FILE" ]] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
    echo "mihomo is already running (PID $(cat "$PID_FILE"))."
    return 0
  fi
  nohup "$bin" -d "$LOCAL_DIR" -f "$CONFIG_FILE" >"$LOG_FILE" 2>&1 &
  echo $! >"$PID_FILE"
  sleep 0.5
  if kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
    echo "mihomo started (PID $(cat "$PID_FILE"))."
    echo "  Proxy:      127.0.0.1:7890"
    echo "  Controller: http://127.0.0.1:9090"
    [[ -f "$SECRET_FILE" ]] && echo "  Secret:     $(cat "$SECRET_FILE")"
  else
    echo "mihomo failed to start. Check logs: $LOG_FILE" >&2
    tail -n 20 "$LOG_FILE" >&2 || true
    exit 1
  fi
}

cmd_stop() {
  if [[ -f "$PID_FILE" ]]; then
    local pid
    pid="$(cat "$PID_FILE")"
    if kill -0 "$pid" 2>/dev/null; then
      kill "$pid"
      echo "Stopped mihomo (PID $pid)."
    fi
    rm -f "$PID_FILE"
  else
    echo "mihomo is not running."
  fi
}

cmd_restart() {
  cmd_stop
  cmd_start
}

cmd_status() {
  if [[ -f "$PID_FILE" ]] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
    echo "Status: RUNNING (PID $(cat "$PID_FILE"))"
    echo "Proxy:  127.0.0.1:7890"
    echo "API:    http://127.0.0.1:9090"
    [[ -f "$SECRET_FILE" ]] && echo "Secret: $(cat "$SECRET_FILE")"
  else
    echo "Status: STOPPED"
  fi
}

cmd_install_launchd() {
  local bin
  bin="$(find_mihomo)" || {
    echo "mihomo is not installed. Run: $0 install" >&2
    exit 1
  }
  mkdir -p "$(dirname "$PLIST_PATH")"
  cat >"$PLIST_PATH" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>io.gwclient.mihomo</string>
  <key>ProgramArguments</key>
  <array>
    <string>$bin</string>
    <string>-d</string>
    <string>$LOCAL_DIR</string>
    <string>-f</string>
    <string>$CONFIG_FILE</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>StandardOutPath</key>
  <string>$LOG_FILE</string>
  <key>StandardErrorPath</key>
  <string>$LOG_FILE</string>
</dict>
</plist>
EOF
  launchctl unload "$PLIST_PATH" 2>/dev/null || true
  launchctl load "$PLIST_PATH"
  echo "Installed and loaded LaunchAgent: $PLIST_PATH"
}

cmd_uninstall_launchd() {
  launchctl unload "$PLIST_PATH" 2>/dev/null || true
  rm -f "$PLIST_PATH"
  echo "Removed LaunchAgent: $PLIST_PATH"
}

case "${1:-help}" in
  install) shift; cmd_install "$@" ;;
  import) shift; cmd_import "$@" ;;
  start) shift; cmd_start "$@" ;;
  stop) shift; cmd_stop "$@" ;;
  restart) shift; cmd_restart "$@" ;;
  status) shift; cmd_status "$@" ;;
  logs) tail -f "$LOG_FILE" ;;
  install-autostart) shift; cmd_install_launchd "$@" ;;
  uninstall-autostart) shift; cmd_uninstall_launchd "$@" ;;
  *)
    cat <<USAGE
GW Browser VPN Daemon Helper (mihomo)

Commands:
  install                                   Install mihomo via Homebrew
  import --file <sub.txt> [gw.module]       Convert local subscription file to local/config.yaml
  import --url <sub_url> [gw.module]        Fetch & convert subscription URL to local/config.yaml
  start | stop | restart | status | logs    Manage local mihomo daemon
  install-autostart | uninstall-autostart   Enable/disable macOS LaunchAgent on login
USAGE
    ;;
esac
