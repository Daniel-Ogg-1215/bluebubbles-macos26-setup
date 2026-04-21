#!/usr/bin/env bash
# 共享库：颜色、密码读取、公共路径、error handler
# 用法：source "$(dirname "$0")/lib.sh"

set -euo pipefail

# —— 颜色 ——
readonly C_RESET=$'\033[0m'
readonly C_RED=$'\033[1;31m'
readonly C_GRN=$'\033[1;32m'
readonly C_YLW=$'\033[1;33m'
readonly C_BLU=$'\033[1;34m'
readonly C_CYN=$'\033[1;36m'
readonly C_DIM=$'\033[2m'

info()  { printf "%b[i]%b %s\n" "$C_CYN" "$C_RESET" "$*"; }
ok()    { printf "%b[✓]%b %s\n" "$C_GRN" "$C_RESET" "$*"; }
warn()  { printf "%b[!]%b %s\n" "$C_YLW" "$C_RESET" "$*"; }
fail()  { printf "%b[✗]%b %s\n" "$C_RED" "$C_RESET" "$*" >&2; }
die()   { fail "$*"; exit 1; }
hr()    { printf "%b──────────────────────────────────────────────────────────%b\n" "$C_DIM" "$C_RESET"; }

# —— 路径 ——
readonly BB_APP="/Applications/BlueBubbles.app"
readonly BB_DYLIB_DIR="$BB_APP/Contents/Resources/appResources/private-api/macos11"
readonly BB_DYLIB="$BB_DYLIB_DIR/BlueBubblesHelper.dylib"
readonly BB_DYLIB_BACKUP="$BB_DYLIB_DIR/BlueBubblesHelper.dylib.official-v0.0.20.bak"
readonly BB_LOG_DIR="$HOME/Library/Logs/bluebubbles-server"
readonly OPENCLAW_CFG="$HOME/.openclaw/openclaw.json"
readonly SCRIPT_DIR_REAL="$HOME/.openclaw/scripts/bluebubbles-private-api"
readonly STATE_DIR="$SCRIPT_DIR_REAL/state"
mkdir -p "$STATE_DIR"

# —— 社区修复版 dylib 元数据 ——
readonly COMMUNITY_DYLIB_URL="https://github.com/willsigmon/bluebubbles-helper/releases/download/v0.0.22-tahoe/BlueBubblesHelper.dylib"
readonly COMMUNITY_DYLIB_SHA256="b72486468c03b9e3d5ea9ccda72e71e72b4f08523ad57fa92fa7a7cb27c5d414"
readonly COMMUNITY_DYLIB_VERSION="v0.0.22-tahoe"

# —— 期望的 boot-args ——
readonly EXPECTED_BOOT_ARGS="amfi_get_out_of_my_way=1 amfi_allow_any_signature=1 -arm64e_preview_abi ipc_control_port_options=0"

# —— 从 openclaw.json 读取 BlueBubbles 连接信息 ——
bb_server_url() {
  /usr/bin/plutil -convert json -o - "$OPENCLAW_CFG" 2>/dev/null \
    | /usr/bin/python3 -c 'import json,sys;print(json.load(sys.stdin)["channels"]["bluebubbles"]["serverUrl"])'
}
bb_password() {
  /usr/bin/plutil -convert json -o - "$OPENCLAW_CFG" 2>/dev/null \
    | /usr/bin/python3 -c 'import json,sys;print(json.load(sys.stdin)["channels"]["bluebubbles"]["password"])'
}

# —— URL-encode 密码（含 # 这类） ——
urlenc() {
  /usr/bin/python3 -c 'import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1], safe=""))' "$1"
}

# —— 调 BlueBubbles REST API（GET） ——
bb_api_get() {
  local path="$1"
  local url pw encpw
  url=$(bb_server_url)
  pw=$(bb_password)
  encpw=$(urlenc "$pw")
  /usr/bin/curl -sS --max-time 8 "${url}${path}?password=${encpw}"
}

# —— 调 BlueBubbles REST API（POST JSON） ——
bb_api_post() {
  local path="$1"; shift
  local body="$1"
  local url pw encpw
  url=$(bb_server_url)
  pw=$(bb_password)
  encpw=$(urlenc "$pw")
  /usr/bin/curl -sS --max-time 8 -H 'Content-Type: application/json' \
    -d "$body" "${url}${path}?password=${encpw}"
}

# —— 提取 JSON 字段（python 走，不信 jq 一定装了） ——
json_field() {
  /usr/bin/python3 -c 'import json,sys;print(json.loads(sys.stdin.read()).get("'"$1"'"))'
}
json_data_field() {
  /usr/bin/python3 -c '
import json,sys
obj=json.loads(sys.stdin.read())
d=obj.get("data") or {}
v=d.get("'"$1"'")
print(v if v is not None else "")'
}

# —— 要求 sudo 的前置确认 ——
require_sudo() {
  if ! /usr/bin/sudo -n true 2>/dev/null; then
    warn "下一步需要 sudo（会提示你输密码）"
    /usr/bin/sudo -v || die "无法获取 sudo"
  fi
}
