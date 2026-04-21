#!/usr/bin/env bash
# 00-preflight.sh
# 进 Recovery 之前跑。快照当前所有状态，存到 state/preflight.txt，
# 并把官方 dylib 备份一份。跑完后你就有一份可以随时回滚的"时间胶囊"。

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$HERE/lib.sh"

OUT="$STATE_DIR/preflight.txt"

{
  echo "=== BlueBubbles Private API preflight @ $(date -Iseconds) ==="
  echo
  echo "--- macOS ---"
  sw_vers
  echo
  echo "--- CPU ---"
  sysctl -n machdep.cpu.brand_string
  echo "arm64=$(sysctl -n hw.optional.arm64)"
  echo
  echo "--- SIP ---"
  csrutil status
  echo
  echo "--- NVRAM boot-args ---"
  nvram boot-args 2>&1 || true
  echo
  echo "--- BlueBubbles.app ---"
  defaults read "$BB_APP/Contents/Info.plist" CFBundleShortVersionString 2>&1 | sed 's/^/  version=/'
  echo "  dylib_sha256=$(shasum -a 256 "$BB_DYLIB" | awk '{print $1}')"
  echo "  dylib_version_file=$(cat "$BB_DYLIB_DIR/../version.txt" 2>/dev/null || echo missing)"
  echo
  echo "--- TCC 权限 (BlueBubbles server) ---"
  sqlite3 "/Library/Application Support/com.apple.TCC/TCC.db" \
    "SELECT service, auth_value FROM access WHERE client='com.BlueBubbles.BlueBubbles-Server';" 2>&1 | sed 's/^/  system:/' || true
  sqlite3 "$HOME/Library/Application Support/com.apple.TCC/TCC.db" \
    "SELECT service, auth_value FROM access WHERE client='com.BlueBubbles.BlueBubbles-Server';" 2>&1 | sed 's/^/  user:/' || true
  echo "  (auth_value: 0=denied, 2=allowed)"
  echo
  echo "--- BlueBubbles server ---"
  info_json=$(bb_api_get "/api/v1/server/info" 2>&1 || true)
  echo "$info_json"
  echo
  echo "--- OpenClaw ---"
  openclaw --version 2>&1 | head -1 || true
  openclaw gateway status 2>&1 | grep -E "Runtime|Listening|Dashboard" | sed 's/^/  /' || true
} > "$OUT"

cat "$OUT"
hr
ok "preflight 快照已写入: $OUT"

# 备份官方 dylib
if [[ -f "$BB_DYLIB_BACKUP" ]]; then
  info "官方 dylib 备份已存在，跳过：$BB_DYLIB_BACKUP"
else
  info "备份官方 dylib → $BB_DYLIB_BACKUP"
  require_sudo
  sudo cp -p "$BB_DYLIB" "$BB_DYLIB_BACKUP"
  ok "备份完成"
fi

hr
info "下一步（新流程，重要）："
info "  1) 按 Runbook Step 1 在系统设置里给 BlueBubbles 授权（Accessibility / Screen Recording）"
info "  2) 按 Runbook Step 2 进 Recovery，只做两件事：Reduced Security + csrutil disable"
info "     ⚠️ Recovery Terminal 里不要跑 'nvram boot-args=...'（M 系列 + macOS 26 上不稳）"
info "  3) 重启回 macOS 后跑: $HERE/01a-write-boot-args.sh"
info "     这里才用 sudo nvram 写 boot-args，写完再 sudo reboot 一次"
info "  4) 再回来跑: $HERE/01-check-boot.sh 验证"
