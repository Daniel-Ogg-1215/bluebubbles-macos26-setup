#!/usr/bin/env bash
# 01a-write-boot-args.sh
# 在「正常 booted macOS」里写 NVRAM boot-args。
#
# 背景：Apple Silicon + macOS 26（Tahoe）上，在 Recovery Terminal 里直接
#   nvram boot-args="..."
# 经常出现两种失败：
#   (a) 直接拒绝 "Error setting variable - 'boot-args': (iokit/common) not privileged"
#   (b) 接受了但 reboot 后被 Secure Boot 策略清空（boot-args 变空）
#
# 正确做法（defang gist / 社区验证过的）：
#   - Recovery 里只做两件事：Startup Security Utility → Reduced Security
#     + csrutil disable
#   - 回到正常 macOS，用 `sudo nvram boot-args="..."` 来写，SIP disabled 后
#     这条从 booted OS 写是允许且稳定的。
#
# 本脚本做的：
#   1. 确认当前真是 booted macOS（不是 Recovery）
#   2. 确认 SIP disabled（否则先让用户进 Recovery）
#   3. 确认 Reduced Security（Apple Silicon），否则写了也会被清
#   4. sudo nvram 写 boot-args
#   5. 立刻读回来比对（nvram -p）
#   6. 可选：写一个 LaunchDaemon 自检标志，重启后 02-check-boot.sh 能验证是否真的生效

set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$HERE/lib.sh"

hr
info "Step 1/5 — 环境确认（不能在 Recovery 里跑这个脚本）"
boot_mode=$(system_profiler SPSoftwareDataType 2>/dev/null | awk -F': ' '/Boot Mode/{print $2; exit}')
if [[ -z "${boot_mode:-}" ]]; then
  boot_mode="Unknown"
fi
echo "  Boot Mode: $boot_mode"
if [[ "$boot_mode" == "Recovery" ]]; then
  die "当前是 Recovery。本脚本必须在 **正常启动后的 macOS** 里跑。先 reboot。"
fi
if [[ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" != "1" ]]; then
  warn "非 Apple Silicon，本脚本也能用但你大概率不需要走这一整套流程"
fi
ok "booted macOS 已确认"

hr
info "Step 2/5 — 检查 SIP 是否 disabled"
sip_line=$(csrutil status 2>&1 | head -1)
echo "  $sip_line"
if echo "$sip_line" | grep -qi disabled; then
  ok "SIP disabled"
else
  fail "SIP 还开着。必须先进 Recovery（长按电源键关机后再长按）→ Terminal → csrutil disable → reboot"
  die "SIP 未关；本脚本不能写 boot-args（写了也被拒）"
fi

hr
info "Step 3/5 — 检查 Secure Boot 策略（Apple Silicon 必须 Reduced/Permissive）"
require_sudo
bp_raw=$(sudo bputil -d 2>&1 || true)

# 取人类可读那行: `Security Mode:    Permissive (smb0 && smb1): 1`
sec_line=$(echo "$bp_raw" | grep -E "^Security Mode:" | head -1)
baf_line=$(echo "$bp_raw" | grep -E "Boot Args Filtering Status:" | head -1)
kext_line=$(echo "$bp_raw" | grep -E "3rd Party Kexts Status:" | head -1)
sip_line=$(echo "$bp_raw" | grep -E "^SIP Status:" | head -1)
[[ -n "$sec_line" ]]  && echo "  $sec_line"
[[ -n "$baf_line" ]]  && echo "  $baf_line"
[[ -n "$kext_line" ]] && echo "  $kext_line"
[[ -n "$sip_line" ]]  && echo "  $sip_line"

# 以 bputil 的人类可读判定为准（Reduced / Permissive 都允许写 boot-args）
if echo "$sec_line" | grep -qE "Security Mode:[[:space:]]+(Reduced|Permissive)"; then
  ok "Secure Boot 策略: $(echo "$sec_line" | awk '{print $3}') ✓"
  # 再核一下 boot-args 过滤
  if echo "$baf_line" | grep -q "Disabled"; then
    ok "Boot Args Filtering: Disabled ✓（重启不会清空 boot-args）"
  elif [[ -n "$baf_line" ]]; then
    warn "Boot Args Filtering 显示为非 Disabled：$baf_line"
    warn "  写了 boot-args 重启可能被清。建议先到 Recovery 调到 Permissive 再回来。"
  fi
elif [[ -z "$sec_line" ]]; then
  warn "bputil 没有返回 'Security Mode' 行（macOS 版本差异）。原始输出最后 15 行："
  echo "$bp_raw" | tail -15 | sed 's/^/    /'
  warn "无法确定策略，继续尝试写入，失败就按提示回 Recovery 调 Reduced/Permissive"
else
  fail "当前策略是 Full Security：$sec_line"
  warn "请进 Recovery → Utilities → Startup Security Utility →"
  warn "  选当前启动卷(Macintosh HD) → 解锁 → [安全策略...] 按钮 →"
  warn "  切到 '降低安全性 / Reduced Security' → 勾 '允许用户管理...内核扩展' → 好 → reboot"
  warn "然后回来重跑本脚本"
  die "Secure Boot 策略不满足"
fi

hr
info "Step 4/5 — 写入 boot-args"
echo "  目标: $EXPECTED_BOOT_ARGS"

# 当前值 & 差异
current_ba=$(nvram boot-args 2>/dev/null | awk -F$'\t' '{print $2}' || true)
echo "  现值: ${current_ba:-<空>}"

# 精确匹配（去掉前后空白后比较）
want_trimmed=$(echo "$EXPECTED_BOOT_ARGS" | awk '{$1=$1; print}')
have_trimmed=$(echo "${current_ba:-}" | awk '{$1=$1; print}')

if [[ "$have_trimmed" == "$want_trimmed" ]]; then
  ok "boot-args 已经是目标值，无需重写"
else
  info "写入中..."
  if ! sudo nvram boot-args="$EXPECTED_BOOT_ARGS" 2>&1; then
    fail "nvram 写入失败"
    warn "可能原因："
    warn "  - Secure Boot 策略没真正变到 Reduced（重启过一次才算生效）"
    warn "  - 你当前登录用户不是 Secure Token 持有者"
    warn "  - NVRAM 槽被锁（极少见，Apple 部分 build）"
    die "写入 boot-args 失败；看上面错误并反馈"
  fi
  ok "nvram 命令执行成功（exit 0）"
fi

hr
info "Step 5/5 — 读回验证（写入 ≠ 持久化，以 nvram 回显为准）"
sleep 1
after_ba=$(nvram boot-args 2>/dev/null | awk -F$'\t' '{print $2}' || true)
echo "  nvram boot-args 现值: ${after_ba:-<空>}"

missing=()
for tok in amfi_get_out_of_my_way=1 amfi_allow_any_signature=1 -arm64e_preview_abi ipc_control_port_options=0; do
  if ! echo " $after_ba " | grep -q " $tok "; then
    missing+=("$tok")
  fi
done

if [[ ${#missing[@]} -eq 0 ]]; then
  ok "boot-args 全部四项写入 NVRAM ✓"
else
  fail "写回检查失败，缺: ${missing[*]}"
  die "写入不完整；这是 NVRAM 槽的 bug，重跑脚本一次；连续两次失败再反馈"
fi

# 记录到 state 方便 02-check-boot.sh 重启后核对
cat > "$STATE_DIR/boot-args-written.txt" <<EOF
written_at: $(date -Iseconds)
written_value: $EXPECTED_BOOT_ARGS
nvram_readback: $after_ba
boot_policy_snapshot: |
$(echo "$bp_raw" | sed 's/^/  /')
EOF

hr
ok "boot-args 已就位，但 **必须重启一次** 才会被 kernel 采用"
warn "现在请：  sudo reboot"
warn "或者从 Apple 菜单里重启。"
info "重启回来后跑：$HERE/01-check-boot.sh 验证 kernel 真的吃到了 boot-args"
