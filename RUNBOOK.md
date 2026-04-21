# BlueBubbles Private API — 完整稳定部署手册（macOS 26 Tahoe / Apple Silicon）

> 适用：**Apple Silicon (M1/M2/M3/M4 全系) · macOS 26.x (Tahoe) · BlueBubbles 1.9.9**  
> 目标：让 **已读回执 + Typing indicator + Tapback + Reply 线程 + 发送特效 + 编辑/撤回** 稳定可用，并把 `message` 工具暴露给 OpenClaw agent  
> 预计总耗时：**20~30 分钟**（含两次重启）

---

## 原则与风险一览

- **完全可回滚**：每一步都有备份，`99-rollback.sh` 一键还原到执行本手册前的状态。
- **不用非官方 dylib 不可能**：官方 BlueBubbles 1.9.9 自带的 helper dylib (v0.0.20) 在 macOS 26 上注入 Messages.app 时必崩 — 已由社区 PR [#53](https://github.com/BlueBubblesApp/bluebubbles-helper/pull/53) 定位并修好。我们会用 PR 作者预编译的 **v0.0.22-tahoe** 并做 SHA-256 校验防篡改。
- **一个已知风险**：v0.0.22-tahoe 在 macOS **26.3.1** 上有一例入站 APNs 延迟回归 ([issue #779](https://github.com/BlueBubblesApp/bluebubbles-server/issues/779))，社区作者自测在 **26.4** 上无此问题；我们装完会观察 24h，撞到就一键回滚。
- **AppleScript fallback 在 Tahoe 上已坏** ([#777](https://github.com/BlueBubblesApp/bluebubbles-server/issues/777))，只要 Private API helper 连上了就**完全不走这条路径**，不影响我们。

---

## 各功能预期稳定度

| 功能 | 预期 | 依据 |
|---|---|---|
| 已读回执（sendReadReceipts） | 🟢 稳 | 不经过 PR #53 修复的崩溃路径 |
| Typing indicator | 🟢 稳 | 同上 |
| 发送特效 (slam/fireworks 等) | 🟢 稳 | 同上 |
| Tapback / 反应 | 🟢 稳 | PR #53 **主要目标**，作者自测通过 |
| Reply 线程 / 引用回复 | 🟢 稳 | PR #53 主要目标，作者自测通过 |
| 编辑消息 | 🟡 大概率 | 修复覆盖该路径但未专门测 |
| 撤回消息 | 🟡 大概率 | 同上 |
| 群管理（加/踢/改名/改图标） | ⚪ 未知 | 社区无 Tahoe 专项报告 |

---

## 脚本一览

全部位于 `~/.openclaw/scripts/bluebubbles-private-api/`：

| 脚本 | 何时跑 | 作用 |
|---|---|---|
| `00-preflight.sh` | **现在**（进 Recovery 前） | 快照当前状态 + 备份官方 dylib |
| `01a-write-boot-args.sh` | Recovery 出来第一次重启回到 macOS 后 | 在 booted macOS 里用 `sudo nvram boot-args=...` 写入（Apple Silicon + macOS 26 上这才是稳定路径，**不要在 Recovery Terminal 里写 nvram**） |
| `01-check-boot.sh` | `01a` + 再 reboot 之后 | 校验 SIP/Secure Boot/NVRAM/kernel 真的吃到了 boot-args |
| `02-install-helper.sh` | `01` 通过后 | 下载+校验+安装 v0.0.22-tahoe dylib |
| `03-verify.sh` | 在 BlueBubbles 里开 Private API 后 | 轮询直到 helper_connected=true |
| `04-smoke-test.sh` | 可选，想端到端验证时 | Shell 侧直接调 REST API，发文本/typing/已读/特效/tapback |
| `05-expose-tools.sh` | `03` 通过后 | 把 `message` 工具加进 OpenClaw 的 `tools.alsoAllow`，让 agent 能主动调 tapback/reply/edit/unsend/特效/附件 |
| `99-rollback.sh` | 任何时候想回退 | 还原官方 dylib + 关 Private API |
| `lib.sh` | 内部 | 共享库 |

---

# 操作步骤

## ▶ Step 0 — 本机预检 & 备份

```bash
~/.openclaw/scripts/bluebubbles-private-api/00-preflight.sh
```

这会：

- 把 macOS 版本、SIP 状态、boot-args、BlueBubbles TCC 权限、dylib SHA-256、OpenClaw 状态全部写到 `~/.openclaw/scripts/bluebubbles-private-api/state/preflight.txt`
- `sudo` 拷一份官方 dylib 到 `BlueBubblesHelper.dylib.official-v0.0.20.bak`（`99-rollback.sh` 用这个来还原）

输出末尾应该说 **"preflight 快照已写入"**。看完没问题再继续。

---

## ▶ Step 1 — 给 BlueBubbles server 授权（系统设置里，手动）

你现在的 TCC 状态（我扫了）：

- ✅ **Full Disk Access**：已允许
- ✅ **Contacts**：已允许
- ✅ **Automation (Apple Events)**：已允许
- ❌ **Accessibility**：**未允许** ← **必须手动开**
- ❓ **Screen Recording**：未设置，Tahoe 上建议开

操作：

1. 打开 **系统设置（System Settings）**
2. **隐私与安全 → 辅助功能（Accessibility）** → 找 **BlueBubbles**（没看到就点左下 `+` 从 `/Applications/BlueBubbles.app` 添加）→ 打开开关
3. **隐私与安全 → 屏幕录制（Screen Recording）** → 同样把 BlueBubbles 加上、打开
4. 如果弹"需要重启应用"，允许它重启

---

## ▶ Step 2 — 进 Recovery，改 SIP + NVRAM

### 2.1 进 Recovery

1. 菜单 → 关机（**完全关机，不是重启**）
2. 按住 **电源键不松**，直到屏幕出现 **"正在加载启动选项…"**，松手
3. 点 **"选项（Options）"** → **继续** → 输密码

### 2.2 降级启动安全策略

1. 顶部菜单 **实用工具 → 启动安全性实用工具（Startup Security Utility）**
2. 选你常用的那个启动卷 → **解锁** → 输密码
3. 选 **"降低安全性（Reduced Security）"**
4. 勾 **"允许用户管理来自已认证开发者的内核扩展"**
5. **应用** → 确认

### 2.3 关 SIP（Recovery Terminal 里**只做这一件事**）

> ⚠️ **重要变更（macOS 26 Tahoe + Apple Silicon）**：
> 以前的 runbook 让你在 Recovery Terminal 里同时跑 `csrutil disable` **和** `nvram boot-args=...`。
> 实测 M4 Max + macOS 26.4 上，Recovery 里的 `nvram boot-args=...` 要么直接拒绝（`(iokit/common) not privileged`），要么接受了但 reboot 时 Secure Boot 把它清空。
> **修正后的流程：Recovery 里只关 SIP，不碰 nvram。boot-args 回到 booted macOS 里用 `sudo nvram` 写（由 `01a-write-boot-args.sh` 做）。**

顶部菜单 **实用工具 → 终端**，粘贴：

```bash
csrutil disable
```

按提示输 `y` + 密码。看到 `Successfully disabled System Integrity Protection` 即可。

然后：

```bash
reboot
```

**不用**在这里跑 `nvram boot-args=...`。

---

## ▶ Step 3 — 回来后写 boot-args

机器启动回 macOS，**登录进来后开 Terminal**，跑：

```bash
~/.openclaw/scripts/bluebubbles-private-api/01a-write-boot-args.sh
```

这个脚本会：

1. 确认你不在 Recovery
2. 确认 SIP 已 disabled（刚才 Recovery 里做了）
3. 跑 `sudo bputil -d` 确认 Secure Boot 是 Reduced（降级安全性）
4. `sudo nvram boot-args="amfi_get_out_of_my_way=1 amfi_allow_any_signature=1 -arm64e_preview_abi ipc_control_port_options=0"`
5. 立刻读回来核对四项都有
6. 写入成功后提示 `sudo reboot`

**reboot 之后**，再跑：

```bash
~/.openclaw/scripts/bluebubbles-private-api/01-check-boot.sh
```

这次检查包含 `sysctl kern.bootargs`，确认 kernel 运行时真吃到了这四个参数。全绿（✓）才能继续下一步。

---

## ▶ Step 4 — 安装社区修复版 helper dylib

```bash
~/.openclaw/scripts/bluebubbles-private-api/02-install-helper.sh
```

脚本会：

1. 再校一次 SIP
2. 从 GitHub 下载 `BlueBubblesHelper.dylib` 到 `state/community-dylib-v0.0.22-tahoe.dylib`
3. **SHA-256 严格匹配** `b72486468c03b9e3d5ea9ccda72e71e72b4f08523ad57fa92fa7a7cb27c5d414` — 不对就拒绝安装
4. 架构检查（必须 arm64）
5. 检测 BlueBubbles 是否在跑；在跑就问你要不要 kill（选 y）
6. `sudo cp` 新 dylib 到位，去 quarantine，ad-hoc codesign，更新 `.md5` 元文件

看到最后绿字 **"dylib 已安装完成"** 就进下一步。

---

## ▶ Step 5 — 在 BlueBubbles 里启用 Private API（手动）

1. 打开 **BlueBubbles server app**
2. 左侧 **Settings → Private API**
3. 如果有 **"Install Helper"** / **"Reinstall Helper"** 按钮，点一下（它只是让 BlueBubbles 把当前 dylib 重新 hook 进 Messages；我们的新 dylib 已经在位）
4. 勾 **"Enable Private API"** 开关
5. **完全退出 Messages.app**：⌘Q，并**确认 Dock 上没有 Messages 图标**（Tahoe 有时候会残留），如有就右键 → 退出
6. 重新打开 Messages.app（⌘Space → `Messages` → 回车）

> ⚠️ Messages **不重启**，helper 不会挂进去。

---

## ▶ Step 6 — 验证 helper 连上

```bash
~/.openclaw/scripts/bluebubbles-private-api/03-verify.sh
```

脚本会轮询 60 秒。看到：

```
[✓] Private API 已启用且 Helper 已连接 🎉
```

就完美。没连上会打印可能原因清单 + BlueBubbles 最近的错误日志片段，你把整段贴给我我帮你看。

此脚本还会顺手重启 OpenClaw gateway 让配置生效，并检查 gateway 日志里之前那些 `Private API is not enabled` 是否消失。

---

## ▶ Step 7 — 端到端烟雾测试（推荐）

```bash
~/.openclaw/scripts/bluebubbles-private-api/04-smoke-test.sh
```

会让你输**一个目标号码/email**（**必须是你能收到消息的另一台设备**：你自己的 iPhone、另一个 Mac、或一个你随时能看的朋友账号）。

它会依次测：

| 项 | 发送内容 | 期望 |
|---|---|---|
| A | 普通文本 `hi from helper` | 目标设备收到文本 |
| B | Typing 开 2s 关 | 目标设备**看到气泡动画** |
| C | 标记已读 | 返回这台 Mac 的 iMessage 里对话是已读状态 |
| D | 带 fireworks 特效的消息 | 目标设备看到**烟花全屏特效** |
| E | 对 A 那条消息点 ❤️ tapback | 目标设备看到 A 下面有一个红心反应 |

每一项失败不 abort，最后打 pass/FAIL 汇总。

---

## ▶ Step 7.5 — 把 BlueBubbles 富操作暴露给 agent（**关键**）

`03-verify.sh` 通过只证明 **helper ↔ Messages.app** 通了，但 OpenClaw agent（模型那一侧）此时**依然看不到** `tapback/reply/edit/unsend/sendWithEffect/sendAttachment` 这些工具。

原因：OpenClaw 默认 `tools.profile = "coding"`，这个 profile **不含** `message` 工具（统一消息富操作入口）。`message` 只在 `messaging` 和 `full` profile 里。

**方案（推荐）**：保留 `coding` profile，通过 `tools.alsoAllow` 追加 `message`。这样 coding 工具（read/write/edit/exec/web_search 等）全保留，又拿到 BlueBubbles 富操作。

跑：

```bash
~/.openclaw/scripts/bluebubbles-private-api/05-expose-tools.sh
```

这个脚本会：

1. 再确认一次 `private_api=True, helper_connected=True`（没连上开工具也没用）
2. 读 `~/.openclaw/openclaw.json` 里现有的 `tools.profile` 和 `alsoAllow`
3. 根据当前 profile 决定：
   - `coding`（最常见） → 幂等追加 `"message"` 到 `alsoAllow`
   - `messaging` / `full` → 已含 message，只打印提示
   - `minimal` / 未设 → 询问确认
4. `openclaw config validate` 校验
5. `openclaw gateway restart` 重启 gateway 让策略生效
6. 打印验证指南

**跑完必须新开一条 agent session**（旧 session 的 tool 清单在对话起点就固化了）。然后对 agent 说：

> "列出你现在能用的工具，特别是有没有 `message` 工具"

应该看到 `message` 工具，支持 action: `send / react / edit / unsend / reply / sendWithEffect / sendAttachment`。再说一句：

> "给 `+8615551234567` 发一条带 fireworks 特效的消息 '测试成功'"

agent 会调 `{action: "sendWithEffect", effect: "fireworks"}`。

---

## ▶ Step 8 — 观察 24 小时

重点盯一条：

> 从 iPhone（或别人）给你发消息，Mac 这边 **超过 5 分钟还没收到**？

如果碰到了，**直接回退**：

```bash
~/.openclaw/scripts/bluebubbles-private-api/99-rollback.sh
```

它会：
1. 调 REST API 关掉 Private API 开关
2. 退出 BlueBubbles
3. 还原官方 dylib（用我们一开始备份的那份）
4. 重启 Messages

**SIP / boot-args 保持不动**（你不需要再进一次 Recovery）。这样将来官方出了 v0.0.22 正式版，你只要再跑 `02-install-helper.sh` 换个 SHA 就行。

---

## 问题自查表

| 症状 | 原因 | 处理 |
|---|---|---|
| `01-check-boot.sh` 报 SIP still enabled | Recovery 里 `csrutil disable` 没跑 / 没 reboot | 回 Recovery 重来 2.3 |
| `01-check-boot.sh` 报 boot-args 缺项 | 还没跑 `01a-write-boot-args.sh`，或跑完没 reboot | 跑 `01a-write-boot-args.sh` → `sudo reboot` → 重跑 `01-check-boot.sh` |
| `01a-write-boot-args.sh` 报 Secure Boot = Full Security | 你 Recovery 里没做 Reduced Security，或选的不是当前启动卷 | 回 Recovery → Startup Security Utility → 当前启动卷解锁 → Reduced → 应用 → reboot |
| `01a-write-boot-args.sh` nvram 命令 exit 非 0 | sudo 超时/取消、或 NVRAM 槽锁 | 重跑；连续 2 次还失败：反馈原始错误 |
| 在 Recovery Terminal 里跑 `nvram boot-args=` 报 `(iokit/common) not privileged` 或看似成功但重启后空 | **这是已知的 macOS 26 行为，不要在 Recovery 里写 nvram** | 出 Recovery → booted macOS 里跑 `01a-write-boot-args.sh` |
| `02-install-helper.sh` SHA-256 不匹配 | 下载中断或 GitHub 抽风 | 再跑一次；或手动 curl -L 下载后放到 `state/community-dylib-v0.0.22-tahoe.dylib` 再跑 |
| `03-verify.sh` 一直 helper_connected=False | ① Messages 没重启 ② Accessibility 没给 ③ boot-args 漏了 amfi_allow_any_signature=1 | 按清单排查；最后招：[bluebubbles-server #776](https://github.com/BlueBubblesApp/bluebubbles-server/issues/776) 里搜你的 log 关键字 |
| typing indicator 成功但目标没收到 | iOS 对方关了 iMessage 或你俩不是 iMessage 对话（SMS/RCS 没 typing） | 正常，仅 iMessage 间有 |
| 发送特效没效果 | 目标是 Android（无 iMessage） | 正常 |
| 装完 iPhone 发来的消息延迟 | 撞上 APNs 回归 #779 | 跑 `99-rollback.sh` |

---

## 有一个"最保守"替代路径（不推荐但留个选项）

如果你现在**不想**装社区未官方的 dylib，也可以：

- 现在就跑 Step 0~3（把 SIP 关了、boot-args 写了、Recovery 降级了）
- **不** 跑 Step 4（不换 dylib）
- 不开 BlueBubbles 的 Private API 开关

这样你相当于**把所有前置工作都做好了**，等将来 BlueBubbles 官方把 PR #53 合进去发 v0.0.22 正式版，你只需要更新 BlueBubbles server app（⌘+R 刷一下），Private API 自动就能用。

缺点：在此之前 Private API 是没的（现状），没 tapback/typing/已读 等花活。

---

准备好就从 Step 0 开始。每一步结束有疑问都可以直接把脚本输出贴给我。
