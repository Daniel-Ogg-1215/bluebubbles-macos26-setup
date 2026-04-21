#!/usr/bin/env bash
# 05-expose-tools.sh
# 把 BlueBubbles 富操作工具 (`message`) 暴露给 OpenClaw agent。
#
# 背景：OpenClaw 的 tool profile:
#   - coding  (默认): 含 read/write/edit/exec/web_search 等，**不含** message
#   - messaging      : 含 message，但不含 coding 工具
#   - full           : 全含
# 由于大部分用户想 "既能让 agent 写代码，又能让 agent 发 iMessage 富操作"，
# 最佳方案是保留 coding profile + 通过 `tools.alsoAllow` 追加 message 工具。
#
# 本脚本做的：
#   1. 确认 ~/.openclaw/openclaw.json 存在、合法
#   2. 确认 BlueBubbles helper 真的连上 (private_api=True, helper_connected=True)
#      —— 没连上加这工具也没用
#   3. 根据当前 tools.profile 分支处理：
#        - coding           : 补 message 到 alsoAllow（幂等，已加跳过）
#        - messaging / full : 已含 message，只打印提示
#        - minimal / 其他   : 警告 + 让用户确认
#   4. `openclaw config validate` 校验
#   5. `openclaw gateway restart` 让新策略生效
#   6. 打印验证步骤给用户（必须新开 session 才能看到新工具）

set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$HERE/lib.sh"

# --- 找 openclaw CLI（brew / pnpm global / 兜底） ---
if command -v openclaw >/dev/null 2>&1; then
  OPENCLAW="$(command -v openclaw)"
else
  die "找不到 openclaw CLI。确认 OpenClaw 已安装并在 PATH 里。"
fi

# --- 确认 config ---
[[ -f "$OPENCLAW_CFG" ]] || die "找不到配置文件: $OPENCLAW_CFG"

hr
info "Step 1/5 — 先确认 BlueBubbles helper 已连上（否则开工具也白开）"
info_json=$(bb_api_get "/api/v1/server/info" 2>/dev/null || echo '{}')
priv=$(echo "$info_json" | json_data_field "private_api" 2>/dev/null || echo "")
hc=$(echo "$info_json"   | json_data_field "helper_connected" 2>/dev/null || echo "")
if [[ "$priv" != "True" || "$hc" != "True" ]]; then
  warn "当前 private_api=$priv, helper_connected=$hc"
  die "Private API 还没连上。先跑 03-verify.sh 把 helper 连上再回来开工具。"
fi
ok "Private API + helper connected ✓"

hr
info "Step 2/5 — 分析当前 tools 策略"

# 用 python3 读 JSON 字段，避免引入 jq 依赖
current_profile=$(/usr/bin/python3 - "$OPENCLAW_CFG" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    cfg = json.load(f)
print((cfg.get("tools") or {}).get("profile", ""))
PY
)
current_also=$(/usr/bin/python3 - "$OPENCLAW_CFG" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    cfg = json.load(f)
allow = (cfg.get("tools") or {}).get("alsoAllow") or []
print(",".join(allow))
PY
)

echo "  tools.profile    : ${current_profile:-<未设置>}"
echo "  tools.alsoAllow  : ${current_also:-<空>}"

case "${current_profile:-}" in
  coding)
    need_add=1
    # 判断是否已经在 alsoAllow 里
    if echo ",$current_also," | grep -q ",message,"; then
      ok "alsoAllow 里已经有 'message'，无需改动"
      need_add=0
    fi
    ;;
  messaging|full)
    ok "当前 profile '$current_profile' 默认已含 'message' 工具，无需改动"
    need_add=0
    ;;
  minimal)
    warn "当前 profile 是 'minimal'，这是最小化集合。"
    warn "即便加 alsoAllow: ['message']，也能用；但建议你考虑是否需要先切到 'coding'。"
    read -r -p "  仍然在 minimal 之上追加 message? [y/N] " ans
    if [[ "${ans:-n}" =~ ^[Yy]$ ]]; then
      need_add=1
    else
      die "用户取消"
    fi
    ;;
  "")
    warn "tools 节点不存在或没有 profile，脚本会自动创建 profile=coding + alsoAllow=['message']"
    need_add=1
    ;;
  *)
    warn "未知 profile '$current_profile'，仅追加 'message' 到 alsoAllow"
    need_add=1
    ;;
esac

hr
info "Step 3/5 — 写入配置（原子覆盖 + 备份）"

if [[ ${need_add:-0} -eq 1 ]]; then
  backup="${OPENCLAW_CFG}.bak-$(date +%Y%m%d-%H%M%S)"
  cp -p "$OPENCLAW_CFG" "$backup"
  ok "已备份原配置到 $backup"

  /usr/bin/python3 - "$OPENCLAW_CFG" <<'PY'
import json, sys, os, tempfile
path = sys.argv[1]
with open(path) as f:
    cfg = json.load(f)

tools = cfg.get("tools")
if not isinstance(tools, dict):
    tools = {}
    cfg["tools"] = tools

# 没 profile 就默认 coding
if not tools.get("profile"):
    tools["profile"] = "coding"

also = tools.get("alsoAllow")
if not isinstance(also, list):
    also = []
if "message" not in also:
    also.append("message")
tools["alsoAllow"] = also

# 原子写：临时文件 + rename，避免写一半把配置弄坏
dir_ = os.path.dirname(path)
fd, tmp = tempfile.mkstemp(prefix=".openclaw.json.", dir=dir_)
try:
    with os.fdopen(fd, "w") as f:
        json.dump(cfg, f, indent=2, ensure_ascii=False)
        f.write("\n")
    os.replace(tmp, path)
except Exception:
    try:
        os.unlink(tmp)
    except OSError:
        pass
    raise
print("写入成功")
PY
  ok "openclaw.json 已更新: tools.alsoAllow 现包含 'message'"
else
  info "跳过写入（已就绪）"
fi

hr
info "Step 4/5 — 校验配置合法 + 让 OpenClaw 重新识别"
if ! "$OPENCLAW" config validate 2>&1 | tee /tmp/openclaw-config-validate.$$; then
  rm -f /tmp/openclaw-config-validate.$$
  die "config validate 失败，手动检查 $OPENCLAW_CFG"
fi
rm -f /tmp/openclaw-config-validate.$$
ok "config 校验通过"

info "重启 gateway 让 tool 策略生效..."
"$OPENCLAW" gateway restart 2>&1 | tail -3
sleep 3

# 等 gateway 起来
deadline=$((SECONDS + 20))
while [[ $SECONDS -lt $deadline ]]; do
  if "$OPENCLAW" gateway call health 2>&1 | grep -q '"ok": true'; then
    ok "gateway 已重启且健康"
    break
  fi
  sleep 1
done

hr
info "Step 5/5 — 验证指南"
cat <<'EOF'

  现在你必须**新开一条 session**，旧 session 的工具清单是冻结的。

  从 iMessage 发给你的 OpenClaw agent：
     "列出你现在能用的工具，特别是有没有 message 工具"

  模型应该回复里包含类似：
     - message (send / react / edit / unsend / reply / sendWithEffect / sendAttachment)

  然后测一把富操作：
     "给 +8615551234567 发一条带 fireworks 特效的消息 '测试成功'"

  模型这次就会主动调 message 工具的 sendWithEffect action。

  如果模型说"没看到 message 工具"：
     1) 确认你开的是**新对话**（旧 session 工具列表固化）
     2) 跑 openclaw models list 看默认模型是否正确
     3) 跑 openclaw gateway status 看 gateway 是否正常
     4) 跑本脚本最开头的 1/5 确认 helper 还连着

EOF

hr
ok "message 工具已暴露，BlueBubbles 富操作（tapback/reply/edit/unsend/特效/附件）现在对 agent 开放 🎉"
