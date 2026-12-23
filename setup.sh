#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOCAL_DIR="$ROOT_DIR/local"
ENV_FILE="$ROOT_DIR/.env"
CONFIG_FILE="$LOCAL_DIR/config.yaml"
SECRET_FILE="$LOCAL_DIR/secret.txt"

mkdir -p "$LOCAL_DIR"

echo "==> [1/4] Checking mihomo installation..."
"$ROOT_DIR/daemon/gw-daemon.sh" install

echo "==> [2/4] Loading subscription config..."
if [[ -f "$ENV_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$ENV_FILE"
fi

if [[ -z "${SUB_URL:-}" ]]; then
  echo ""
  echo "No .env found. Enter your subscription details (saved locally in gitignored .env):"
  read -r -p "Subscription URL (Shadowrocket txt link): " SUB_URL
  read -r -p "Module URL (optional Shadowrocket .module link, press Enter to skip): " MODULE_URL
  read -r -p "Skip TLS cert verification if using an IP-based HTTPS URL? [y/N]: " INSECURE_ANS
  if [[ "$INSECURE_ANS" =~ ^[Yy]$ ]]; then
    INSECURE_TLS=1
  else
    INSECURE_TLS=0
  fi

  cat >"$ENV_FILE" <<EOF
# Local-only subscription config (gitignored; never commit this file)
SUB_URL="$SUB_URL"
MODULE_URL="${MODULE_URL:-}"
INSECURE_TLS="${INSECURE_TLS:-0}"
EOF
  chmod 600 "$ENV_FILE"
  echo "Saved to $ENV_FILE (gitignored)."
fi

CONV_ARGS=(
  --url "$SUB_URL"
  --output "$CONFIG_FILE"
  --secret-file "$SECRET_FILE"
)

if [[ -n "${MODULE_URL:-}" ]]; then
  CONV_ARGS+=(--module-url "$MODULE_URL")
elif [[ -n "${MODULE_FILE:-}" && -f "${MODULE_FILE:-}" ]]; then
  CONV_ARGS+=(--module "$MODULE_FILE")
fi

if [[ "${INSECURE_TLS:-0}" == "1" ]]; then
  CONV_ARGS+=(--insecure)
fi

echo "==> [3/4] Fetching subscription and generating local/config.yaml..."
python3 "$ROOT_DIR/daemon/convert_sub.py" "${CONV_ARGS[@]}"

echo "==> [4/4] Building Chrome & Firefox extensions and starting mihomo..."
python3 "$ROOT_DIR/scripts/build_extension.py"
"$ROOT_DIR/daemon/gw-daemon.sh" restart

echo ""
echo "============================================================"
echo " Setup Complete!"
echo "============================================================"
echo " Daemon Proxy:   127.0.0.1:7890 (SOCKS5/HTTP)"
echo " Controller URL: http://127.0.0.1:9090"
echo " API Secret:     $(cat "$SECRET_FILE")"
echo ""
echo " Next steps:"
echo "  1. Chrome:  chrome://extensions -> Developer mode -> Load unpacked -> $ROOT_DIR/dist/chrome"
echo "  2. Firefox: about:debugging#/runtime/this-firefox -> Load Temporary Add-on -> $ROOT_DIR/dist/firefox/manifest.json"
echo "  3. Click the extension icon -> ⚙️ Settings -> paste the API Secret above -> Save & Connect"
echo "============================================================"
