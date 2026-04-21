#!/usr/bin/env bash
# 04-smoke-test.sh
# 对着你**自己的 iMessage**跑端到端的 Private API 测试。
# 会要求你输一个目标号码或 email（用你自己另一台设备或伙伴，可以收得到）。
#
# 测试项（按 PR #53 修的路径 + 不碰崩溃路径的简单特性）：
#   A. 普通文本发送（baseline，不吃 Private API）
#   B. Typing indicator 开启再关闭
#   C. 标记最近一条收到的消息为"已读"
#   D. 发送带特效的消息 (fireworks)
#   E. 对刚才 A 发的消息加一个 tapback (love)
#
# 每一项失败不会 abort，最后打总报告。

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$HERE/lib.sh"

hr
info "检查 BlueBubbles Private API 状态..."
info_json=$(bb_api_get "/api/v1/server/info")
priv=$(echo "$info_json" | json_data_field "private_api")
hc=$(echo "$info_json" | json_data_field "helper_connected")
if [[ "$priv" != "True" || "$hc" != "True" ]]; then
  die "Private API 未连上 (private_api=$priv helper_connected=$hc)，先跑 03-verify.sh"
fi
ok "Private API 就绪"

hr
read -r -p "目标 iMessage 号码或 email（用你能收消息的另一台设备；格式 +861..., 也可以是 email）: " TARGET
if [[ -z "$TARGET" ]]; then
  die "没输目标"
fi

# 把输入包成 body；BlueBubbles 的 chat guid = "iMessage;-;<address>" 或 Tahoe 下 "any;-;<address>"
CHAT_GUID="iMessage;-;$TARGET"

# 不用关联数组（macOS 自带 /bin/bash 3.2 不支持 declare -A）
# 用独立变量跟踪每项结果
R_A="SKIP"; R_B="SKIP"; R_C="SKIP"; R_D="SKIP"; R_E="SKIP"
pass() {
  ok "$1"
  case "$2" in
    A) R_A="pass" ;; B) R_B="pass" ;; C) R_C="pass" ;;
    D) R_D="pass" ;; E) R_E="pass" ;;
  esac
}
xfail() {
  fail "$1"
  case "$2" in
    A) R_A="FAIL" ;; B) R_B="FAIL" ;; C) R_C="FAIL" ;;
    D) R_D="FAIL" ;; E) R_E="FAIL" ;;
  esac
}

hr
info "测 A — 普通文本发送（baseline）"
msg_a="[OpenClaw smoke-test A] hi from helper $(date +%H:%M:%S)"
a_resp=$(bb_api_post "/api/v1/message/text" "{\"chatGuid\":\"$CHAT_GUID\",\"message\":\"$msg_a\",\"method\":\"private-api\"}" || echo '{}')
a_status=$(echo "$a_resp" | json_field "status")
a_guid=$(echo "$a_resp" | /usr/bin/python3 -c 'import json,sys;o=json.loads(sys.stdin.read());d=o.get("data") or {};print(d.get("guid",""))')
if [[ "$a_status" == "200" && -n "$a_guid" ]]; then
  pass "文本发送 OK (guid=$a_guid)" A
else
  xfail "文本发送失败: $a_resp" A
fi

hr
info "测 B — Typing indicator（开 2 秒再关）"
b_start=$(bb_api_post "/api/v1/chat/$CHAT_GUID/typing" '{"active":true}' || echo '{}')
sleep 2
b_stop=$(bb_api_post "/api/v1/chat/$CHAT_GUID/typing" '{"active":false}' || echo '{}')
b_s1=$(echo "$b_start" | json_field "status")
b_s2=$(echo "$b_stop"  | json_field "status")
if [[ "$b_s1" == "200" && "$b_s2" == "200" ]]; then
  pass "Typing indicator 开/关 OK" B
else
  xfail "Typing indicator 失败: start=$b_start stop=$b_stop" B
fi

hr
info "测 C — 标记最近一条消息为已读"
c_resp=$(bb_api_post "/api/v1/chat/$CHAT_GUID/read" '{}' || echo '{}')
c_s=$(echo "$c_resp" | json_field "status")
if [[ "$c_s" == "200" ]]; then
  pass "已读回执 OK" C
else
  xfail "已读回执失败: $c_resp" C
fi

hr
info "测 D — 发送带特效的消息 (fireworks)"
msg_d="[OpenClaw smoke-test D] 🎆 with fireworks"
d_resp=$(bb_api_post "/api/v1/message/text" "{\"chatGuid\":\"$CHAT_GUID\",\"message\":\"$msg_d\",\"method\":\"private-api\",\"effectId\":\"com.apple.messages.effect.CKFireworksEffect\"}" || echo '{}')
d_s=$(echo "$d_resp" | json_field "status")
if [[ "$d_s" == "200" ]]; then
  pass "发送特效 fireworks OK" D
else
  xfail "发送特效失败: $d_resp" D
fi

hr
info "测 E — 对测 A 的消息加 tapback (love)"
if [[ -z "${a_guid:-}" ]]; then
  xfail "跳过：测 A 没成功，没有消息 guid 可 tapback" E
else
  e_resp=$(bb_api_post "/api/v1/message/react" "{\"chatGuid\":\"$CHAT_GUID\",\"selectedMessageGuid\":\"$a_guid\",\"reaction\":\"love\",\"partIndex\":0}" || echo '{}')
  e_s=$(echo "$e_resp" | json_field "status")
  if [[ "$e_s" == "200" ]]; then
    pass "Tapback love OK" E
  else
    xfail "Tapback 失败: $e_resp" E
  fi
fi

hr
info "结果汇总："
fail_count=0
for k in A B C D E; do
  case $k in
    A) name="普通文本发送";      status="$R_A" ;;
    B) name="Typing indicator";  status="$R_B" ;;
    C) name="已读回执";          status="$R_C" ;;
    D) name="发送特效 fireworks"; status="$R_D" ;;
    E) name="Tapback love";      status="$R_E" ;;
  esac
  if [[ "$status" == "pass" ]]; then
    ok "  $k. $name: pass"
  else
    fail "  $k. $name: $status"
    fail_count=$((fail_count+1))
  fi
done

hr
info "请打开你的 iPhone / 另一台设备检查："
echo "  ✓ 应该收到两条文本（A 和 D）"
echo "  ✓ D 应该有烟花特效"
echo "  ✓ 第一条 (A) 应该被加了个 ❤️ tapback"
echo "  ✓ 你发送的时候应该在屏幕上看过 'typing…'"
echo "  ✓ 返回这台 Mac 上 iMessage 里的本对话应该显示为已读"

hr
if [[ $fail_count -eq 0 ]]; then
  ok "全部 5 项 pass — BlueBubbles Private API 端到端链路正常 🎉"
  exit 0
else
  warn "$fail_count / 5 项失败，看上面每项的返回 JSON 定位问题"
  exit 1
fi
