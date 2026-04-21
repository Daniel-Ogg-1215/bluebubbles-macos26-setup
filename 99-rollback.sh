#!/usr/bin/env bash
# 99-rollback.sh
# 一键回到安装前的状态：
#  - 把官方 dylib 从备份还原
#  - 关闭 BlueBubbles 的 Private API（通过 REST）
#  - 重启 Messages
# 用于两种场景：
#  1. 装完不好用想回退
#  2. 装完好用但撞到 APNs 延迟 (#779)，想临时关掉
# 注意：不会动你的 SIP / boot-args（那要再进一次 Recovery），
#      只把 dylib 和开关回到初始状态。

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$HERE/lib.sh"

hr
warn "这会回滚 BlueBubbles Helper dylib 到官方版本 (v0.0.20 from BlueBubbles 1.9.9)"
warn "回滚后 Private API 在 Tahoe 上会不 work（helper 会崩），"
warn "但基础收发消息仍正常（走 AppleScript 主路径或 DB 同步）。"
read -r -p "确定继续？[y/N] " ans
[[ "${ans:-n}" =~ ^[Yy]$ ]] || { info "已取消"; exit 0; }

require_sudo

hr
info "尝试通过 REST API 关闭 Private API 开关..."
r=$(bb_api_post "/api/v1/server/config" '{"enable_private_api":false}' || echo '{}')
echo "$r" | head -5

hr
info "退出 BlueBubbles..."
if /usr/bin/pgrep -f "BlueBubbles" >/dev/null; then
  /usr/bin/pkill -f "BlueBubbles" || true
  sleep 2
fi

hr
info "还原官方 dylib..."
if [[ ! -f "$BB_DYLIB_BACKUP" ]]; then
  die "找不到备份: $BB_DYLIB_BACKUP —— 回滚不了！"
fi
sudo cp -p "$BB_DYLIB_BACKUP" "$BB_DYLIB"
sudo xattr -cr "$BB_DYLIB"
ok "已还原 $BB_DYLIB"
restored_sha=$(shasum -a 256 "$BB_DYLIB" | awk '{print $1}')
info "  SHA-256: $restored_sha"

# 同步 md5 metadata
new_md5=$(/sbin/md5 -q "$BB_DYLIB")
echo -n "$new_md5" | sudo tee "$BB_DYLIB.md5" >/dev/null

hr
info "重启 Messages.app..."
/usr/bin/osascript -e 'tell application "Messages" to quit' 2>/dev/null || true
sleep 2
/usr/bin/open -a Messages
ok "Messages 已重启"

hr
info "记录回滚..."
cat > "$STATE_DIR/rolled-back.txt" <<EOF
rolled_back_at: $(date -Iseconds)
restored_from: $BB_DYLIB_BACKUP
restored_sha256: $restored_sha
EOF
cat "$STATE_DIR/rolled-back.txt" | sed 's/^/  /'

hr
ok "回滚完成"
info "现在打开 BlueBubbles server app，确认 Settings → Private API 开关是关的"
info "想再装回来：重跑 $HERE/02-install-helper.sh（SIP 和 boot-args 还保留着）"
