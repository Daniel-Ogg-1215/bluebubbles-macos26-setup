#!/usr/bin/env bash
# 02-install-helper.sh
# 下载 willsigmon v0.0.22-tahoe 社区修复版 dylib → SHA256 校验 → 安装到
# BlueBubbles 的 private-api/macos11 目录 → 去 quarantine → ad-hoc 重签
# 前提：已跑过 01-check-boot.sh 通过。
# 幂等：再跑一次也不会重复下载（sha 一致就跳过）。

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$HERE/lib.sh"

DOWNLOAD_CACHE="$STATE_DIR/community-dylib-$COMMUNITY_DYLIB_VERSION.dylib"

hr
info "Step 1/6 — 前置再校验一次"
sip=$(csrutil status 2>&1 | head -1)
if ! echo "$sip" | grep -qi disabled; then
  die "SIP 还开着。先跑 01-check-boot.sh。"
fi
ok "SIP disabled"

hr
info "Step 2/6 — 下载社区修复版 dylib"
need_download=1
if [[ -f "$DOWNLOAD_CACHE" ]]; then
  sha_have=$(shasum -a 256 "$DOWNLOAD_CACHE" | awk '{print $1}')
  if [[ "$sha_have" == "$COMMUNITY_DYLIB_SHA256" ]]; then
    ok "本地已缓存且 SHA 匹配: $DOWNLOAD_CACHE"
    need_download=0
  else
    warn "缓存 SHA 不匹配，重新下载"
    rm -f "$DOWNLOAD_CACHE"
  fi
fi

if [[ $need_download -eq 1 ]]; then
  info "  URL: $COMMUNITY_DYLIB_URL"
  if ! /usr/bin/curl -fL --progress-bar -o "$DOWNLOAD_CACHE" "$COMMUNITY_DYLIB_URL"; then
    die "下载失败。请手动打开 $COMMUNITY_DYLIB_URL 下载后放到 $DOWNLOAD_CACHE 再重跑本脚本"
  fi
  sha_have=$(shasum -a 256 "$DOWNLOAD_CACHE" | awk '{print $1}')
  if [[ "$sha_have" != "$COMMUNITY_DYLIB_SHA256" ]]; then
    fail "SHA-256 不匹配！"
    fail "  实际: $sha_have"
    fail "  期望: $COMMUNITY_DYLIB_SHA256"
    rm -f "$DOWNLOAD_CACHE"
    die "可能是下载中断或被篡改。重跑脚本或手动下载。"
  fi
  ok "下载完成且 SHA-256 校验通过"
fi

hr
info "Step 3/6 — 架构检查（必须是 arm64/arm64e universal）"
arch_info=$(file "$DOWNLOAD_CACHE")
echo "  $arch_info"
if echo "$arch_info" | grep -q "arm64"; then
  ok "包含 arm64 架构"
else
  die "dylib 不包含 arm64，不适用于 Apple Silicon"
fi

hr
info "Step 4/6 — 备份官方 dylib（如未备份）"
require_sudo
if [[ -f "$BB_DYLIB_BACKUP" ]]; then
  ok "已存在备份: $BB_DYLIB_BACKUP"
else
  sudo cp -p "$BB_DYLIB" "$BB_DYLIB_BACKUP"
  ok "备份完成: $BB_DYLIB_BACKUP"
fi

hr
info "Step 5/6 — 安装新 dylib 到 BlueBubbles.app"

# 检查 BlueBubbles 是否在跑；如果在跑先提醒 user 退出
if /usr/bin/pgrep -f "BlueBubbles" >/dev/null; then
  warn "检测到 BlueBubbles 正在运行。建议先完全退出它再继续。"
  read -r -p "  要我现在帮你 kill BlueBubbles 吗？[y/N] " ans
  if [[ "${ans:-n}" =~ ^[Yy]$ ]]; then
    /usr/bin/pkill -f "BlueBubbles" || true
    sleep 2
    ok "BlueBubbles 已退出"
  else
    warn "你先手动退出 BlueBubbles (⌘Q) 再重跑本脚本"
    exit 1
  fi
fi

sudo cp "$DOWNLOAD_CACHE" "$BB_DYLIB"
sudo chown root:wheel "$BB_DYLIB" || true
sudo chmod 755 "$BB_DYLIB"
ok "新 dylib 已拷贝到 $BB_DYLIB"

info "  去 quarantine 属性..."
sudo xattr -cr "$BB_DYLIB"

info "  ad-hoc 重签..."
sudo /usr/bin/codesign --force --sign - "$BB_DYLIB"
sign_info=$(/usr/bin/codesign -dv "$BB_DYLIB" 2>&1 | head -5)
echo "$sign_info" | sed 's/^/    /'

# 更新 md5 元文件（否则 BlueBubbles 下次检查会报警告）
new_md5=$(/sbin/md5 -q "$BB_DYLIB")
echo -n "$new_md5" | sudo tee "$BB_DYLIB.md5" >/dev/null
ok "md5 metadata 已更新: $new_md5"

hr
info "Step 6/6 — 记录安装"
installed_sha=$(shasum -a 256 "$BB_DYLIB" | awk '{print $1}')
cat > "$STATE_DIR/installed.txt" <<EOF
installed_at: $(date -Iseconds)
version: $COMMUNITY_DYLIB_VERSION
source: $COMMUNITY_DYLIB_URL
installed_sha256: $installed_sha
expected_sha256: $COMMUNITY_DYLIB_SHA256
backup_at: $BB_DYLIB_BACKUP
EOF
cat "$STATE_DIR/installed.txt" | sed 's/^/  /'

hr
ok "dylib 已安装完成"
info "下一步（手动）："
info "  1. 打开 BlueBubbles server app"
info "  2. Settings → Private API → 点 'Install Helper'（如果有该按钮，作用是让 BlueBubbles 重新注册 hooks）"
info "  3. 勾选 'Enable Private API'"
info "  4. ⌘Q 完全退出 Messages.app，然后重新打开 Messages"
info "  5. 跑下一个脚本验证：$HERE/03-verify.sh"
