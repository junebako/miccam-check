#!/bin/sh
#
# SwitchBot API v1.1 でデバイスを ON/OFF する
#
# 使い方:
#   ./scripts/switchbot.sh on
#   ./scripts/switchbot.sh off
#
# 環境変数（.env ファイルまたはシェルで設定）:
#   SWITCHBOT_TOKEN     - SwitchBot API トークン
#   SWITCHBOT_SECRET    - SwitchBot API シークレット
#   SWITCHBOT_DEVICE_ID - 制御対象デバイスの ID

set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# .env ファイルがあれば読み込む
if [ -f "$SCRIPT_DIR/../.env" ]; then
    set -a
    . "$SCRIPT_DIR/../.env"
    set +a
fi

# 引数チェック
ACTION="${1:-}"
if [ "$ACTION" != "on" ] && [ "$ACTION" != "off" ]; then
    echo "Usage: $0 <on|off>" >&2
    exit 1
fi

# 環境変数チェック
if [ -z "${SWITCHBOT_TOKEN:-}" ] || [ -z "${SWITCHBOT_SECRET:-}" ] || [ -z "${SWITCHBOT_DEVICE_ID:-}" ]; then
    echo "Error: SWITCHBOT_TOKEN, SWITCHBOT_SECRET, SWITCHBOT_DEVICE_ID must be set" >&2
    exit 1
fi

# SwitchBot API v1.1 認証ヘッダーを生成
T=$(python3 -c 'import time; print(int(time.time() * 1000))')
NONCE=$(uuidgen | tr '[:upper:]' '[:lower:]')
SIGN=$(printf '%s%s%s' "$SWITCHBOT_TOKEN" "$T" "$NONCE" | openssl dgst -sha256 -hmac "$SWITCHBOT_SECRET" -binary | base64)

# コマンド決定
if [ "$ACTION" = "on" ]; then
    COMMAND="turnOn"
else
    COMMAND="turnOff"
fi

# API 呼び出し
curl -s -X POST \
    "https://api.switch-bot.com/v1.1/devices/${SWITCHBOT_DEVICE_ID}/commands" \
    -H "Authorization: ${SWITCHBOT_TOKEN}" \
    -H "sign: ${SIGN}" \
    -H "t: ${T}" \
    -H "nonce: ${NONCE}" \
    -H "Content-Type: application/json" \
    -d "{\"command\":\"${COMMAND}\",\"parameter\":\"default\",\"commandType\":\"command\"}" \
    > /dev/null 2>&1

echo "SwitchBot: ${ACTION}" >&2
