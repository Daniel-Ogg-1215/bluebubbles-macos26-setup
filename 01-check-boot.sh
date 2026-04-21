#!/usr/bin/env bash
# 01-check-boot.sh
# Boot 前置条件全量校验（按出错率从高到低）：
#  1. Boot Mode 必须是 Normal（不是 Recovery）
#  2. SIP 必须 disabled
#  3. Secure Boot 策略必须 Reduced（或 Permissive）— Apple Silicon
#  4. boot-args 必须精确包含我们期望的四项（顺序无所谓）
#  5. /sys/kernel 是否真吃到了这些 boot-args（通过 sysctl 间接判）
# 只读，不动任何东西；但会给出下一步非常具体的建议。

set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$HERE/lib.sh"

errors=0
need_write_bootargs=0
need_recovery=0

hr
info "Step 1/5 — Boot Mode（不能在 Recovery 里跑本脚本后续验证）"
boot_mode=$(system_profiler SPSoftwareDataType 2>/dev/null | awk -F': ' '/Boot Mode/{print $2; exit}')
boot_mode="${boot_mode:-Unknown}"
echo "  Boot Mode: $boot_mode"
if [[ "$boot_mode" == "Recovery" ]]; then
  fail "当前是 Recovery。请先 reboot 回正常 macOS 再跑本脚本。"
  exit 2
fi
ok "booted macOS ✓"

hr
info "Step 2/5 — SIP 状态"
sip_line=$(csrutil status 2>&1 | head -1)
echo "  $sip_line"
if echo "$sip_line" | grep -qi "disabled"; then
  ok "SIP 已关闭 ✓"
else
  fail "SIP 还开着"
  need_recovery=1
  errors=$((errors+1))
fi

hr
info "Step 3/5 — Secure Boot 策略（Apple Silicon）"
is_arm=0
sysctl -n hw.optional.arm64 2>/dev/null | grep -q 1 && is_arm=1
if [[ $is_arm -eq 1 ]]; then
  if /usr/bin/sudo -n true 2>/dev/null || sudo -v; then
    bp=$(sudo bputil -d 2>&1 || true)
    sec_line=$(echo "$bp" | grep -E "^Security Mode:" | head -1)
    baf_line=$(echo "$bp" | grep -E "Boot Args Filtering Status:" | head -1)
    [[ -n "$sec_line" ]] && echo "  $sec_line"
    [[ -n "$baf_line" ]] && echo "  $baf_line"
    if echo "$sec_line" | grep -qE "Security Mode:[[:space:]]+(Reduced|Permissive)"; then
      ok "Secure Boot: $(echo "$sec_line" | awk '{print $3}') ✓"
    elif [[ -z "$sec_line" ]]; then
      warn "bputil 无 'Security Mode' 输出行,跳过策略断言（宁可假阳性漏过，也不误拦）"
    else
      fail "Secure Boot 还是 Full Security — 必须降到 Reduced/Permissive"
      need_recovery=1
      errors=$((errors+1))
    fi
  else
    warn "跳过 bputil 检查（拿不到 sudo）"
  fi
else
  info "(Intel，跳过 bputil)"
fi

hr
info "Step 4/5 — NVRAM boot-args"
actual_ba=$(nvram boot-args 2>/dev/null | awk -F$'\t' '{print $2}' || true)
echo "  现值: ${actual_ba:-<空>}"
echo "  期望: $EXPECTED_BOOT_ARGS"

missing=()
for tok in amfi_get_out_of_my_way=1 amfi_allow_any_signature=1 -arm64e_preview_abi ipc_control_port_options=0; do
  if ! echo " ${actual_ba:-} " | grep -q " $tok "; then
    missing+=("$tok")
  fi
done

if [[ ${#missing[@]} -eq 0 ]]; then
  ok "NVRAM 里 boot-args 四项齐全 ✓"
else
  fail "NVRAM 里 boot-args 缺: ${missing[*]}"
  need_write_bootargs=1
  errors=$((errors+1))
fi

hr
info "Step 5/5 — kernel 是否真的采用了 boot-args"
# 间接判：AMFI 打开时，Messages.app 等 Apple 平台二进制无法注入第三方 dylib；
# 这里我们看两个弱信号：
#   a) `sysctl -a kern.bootargs` （有的 build 能读）
#   b) 存在 /var/db/.AMFI_disabled 之类（无标准，所以只记录给运维）
kb=$(sysctl -n kern.bootargs 2>/dev/null || true)
if [[ -n "$kb" ]]; then
  echo "  kern.bootargs = $kb"
  live_missing=()
  for tok in amfi_get_out_of_my_way=1 amfi_allow_any_signature=1 -arm64e_preview_abi; do
    if ! echo " $kb " | grep -q " $tok "; then
      live_missing+=("$tok")
    fi
  done
  if [[ ${#live_missing[@]} -eq 0 ]]; then
    ok "kernel 确认已吃到关键 boot-args ✓"
  else
    fail "NVRAM 写了但 kernel 运行时没吃到: ${live_missing[*]}"
    warn "这通常意味着最近写完 boot-args 还没 reboot，或者 Secure Boot 策略在重启时把它清了"
    errors=$((errors+1))
  fi
else
  warn "拿不到 kern.bootargs（macOS 这一版限制），只能信 NVRAM 侧结果"
fi

# ===== 汇总 & 精准下一步 =====
hr
if [[ $errors -eq 0 ]]; then
  ok "Boot 前置条件全部通过 ✓"
  info "下一步：$HERE/02-install-helper.sh"
  exit 0
fi

fail "有 $errors 项不通过"
echo
info "精准下一步（按优先级）："

if [[ $need_recovery -eq 1 ]]; then
  cat <<EOF

  [需要进 Recovery] 长按电源键关机后再长按电源键进入启动选项 → 选项 → 继续：
    1) Utilities → Startup Security Utility → 当前启动卷 → 解锁 → Reduced Security
       + 勾 "允许用户管理来自已认证开发者的内核扩展" → 应用
    2) Utilities → Terminal：
         csrutil disable
       (y + 密码，看到 "Successfully disabled System Integrity Protection")
    3) 不要在 Recovery 里碰 nvram boot-args（Apple Silicon + macOS 26 上不稳）
    4) reboot

EOF
fi

if [[ $need_write_bootargs -eq 1 ]]; then
  cat <<EOF
  [在 booted macOS 里写 boot-args] 回到正常 macOS 后跑：
    $HERE/01a-write-boot-args.sh
  然后 sudo reboot，再回来重跑本脚本。

EOF
fi

exit 1
