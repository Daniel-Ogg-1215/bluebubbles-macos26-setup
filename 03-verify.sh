#!/usr/bin/env bash
# 03-verify.sh
# 等 Private API 连上（轮询 helper_connected 最多 60 秒）。
# 连上后查 OpenClaw gateway 日志，确认之前那些 "Private API is not enabled" 已不再出现。
# 再打印一个 feature readiness 总表。

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$HERE/lib.sh"

hr
info "轮询 BlueBubbles server 直到 helper_connected=true（最多 60 秒）..."
deadline=$((SECONDS+60))
last_info=""
while [[ $SECONDS -lt $deadline ]]; do
  last_info=$(bb_api_get "/api/v1/server/info" 2>/dev/null || echo '{}')
  priv=$(echo "$last_info" | json_data_field "private_api")
  hc=$(echo "$last_info" | json_data_field "helper_connected")
  printf "  %b%3ds%b  private_api=%s  helper_connected=%s\n" "$C_DIM" "$SECONDS" "$C_RESET" "$priv" "$hc"
  if [[ "$priv" == "True" && "$hc" == "True" ]]; then
    break
  fi
  sleep 3
done

hr
priv=$(echo "$last_info" | json_data_field "private_api")
hc=$(echo "$last_info" | json_data_field "helper_connected")

if [[ "$priv" == "True" && "$hc" == "True" ]]; then
  ok "Private API 已启用且 Helper 已连接 🎉"
else
  fail "Helper 仍未连上"
  echo "  private_api=$priv  helper_connected=$hc"
  echo
  warn "排查清单（按出错率从高到低）："
  echo "  1. Messages.app 没有完全退出重开 → ⌘Q 确认 Dock 上没图标，再重开"
  echo "  2. BlueBubbles server 里没勾 'Enable Private API' 开关"
  echo "  3. boot-args 里少 amfi_allow_any_signature=1 → 回 Recovery 补上"
  echo "  4. 系统设置 → 隐私与安全 → 辅助功能 没加 BlueBubbles"
  echo
  info "BlueBubbles server 最近的错误日志："
  latest_log=$(ls -t "$BB_LOG_DIR"/*.log 2>/dev/null | head -1)
  if [[ -n "${latest_log:-}" ]]; then
    tail -50 "$latest_log" | grep -iE "dylib|helper|messages|error|crash|inject" | tail -20 | sed 's/^/    /'
  else
    echo "    (未找到 $BB_LOG_DIR 下的日志)"
  fi
  exit 1
fi

hr
info "检查 OpenClaw gateway 的 BlueBubbles 错误..."
# 重启 gateway 让它以新的 Private API 状态跑；不让这步失败拖挂整个脚本
( openclaw gateway restart 2>&1 | tail -3 ) || warn "gateway restart 退出非 0（忽略，继续）"
sleep 5
gw_log="/tmp/openclaw/openclaw-$(date +%Y-%m-%d).log"
if [[ -f "$gw_log" ]]; then
  # grep 没匹配会返回 1；不要让它触发 set -e
  recent_err=$(tail -200 "$gw_log" | grep -E "Private API is not enabled" | tail -3 || true)
  if [[ -n "$recent_err" ]]; then
    warn "gateway 日志里还有 Private API 错（可能是历史遗留，稍等观察）："
    echo "$recent_err" | sed 's/^/  /'
  else
    ok "gateway 最近 200 行里没有 Private API 错误"
  fi
else
  warn "$gw_log 不存在（gateway 可能还没写今日日志，或时间没到位），跳过"
fi

hr
info "Feature readiness 汇总（基于 PR #53 和社区报告）"
cat <<'EOF'

  ┌────────────────────────────────┬─────────┬─────────────────────────────┐
  │ 功能                           │ 预期    │ 说明                        │
  ├────────────────────────────────┼─────────┼─────────────────────────────┤
  │ 收发消息 + 附件                │ 稳      │ 不走 Private API            │
  │ 已读回执 (sendReadReceipts)    │ 稳      │ 不触碰崩溃路径              │
  │ Typing indicator               │ 稳      │ 同上                        │
  │ 发送特效 (slam/fireworks 等)   │ 稳      │ 同上                        │
  │ Tapback / 反应 (❤️👍😂)        │ 稳      │ PR #53 主要修复对象         │
  │ Reply 线程 / 引用回复          │ 稳      │ PR #53 主要修复对象         │
  │ 编辑已发送消息                 │ 大概率 │ 修复同一路径，未专门测试    │
  │ 撤回消息 (unsend)              │ 大概率 │ 修复同一路径，未专门测试    │
  │ 群：改名/改图标/加人/踢人      │ 未知    │ 无 Tahoe 专项报告           │
  │ APNs 入站延迟 (风险)           │ 监控   │ 24h 内注意有无 5-10 分钟延迟│
  └────────────────────────────────┴─────────┴─────────────────────────────┘

EOF

hr
info "真正的端到端测试：跑 $HERE/04-smoke-test.sh"
info "回滚（随时可用）：$HERE/99-rollback.sh"
