# RustDesk 手机热点“一键直连”方案

> **已被取代（2026-12-15）**：你最终选择「本地构建自编译 Android 客户端，点发现列表里的电脑卡片直接走 IP:21118 直连」。请以 [`android-build/README.md`](./android-build/README.md) 为准；本目录的 Termux 转发 / PC 同步脚本仅作回退保留，新方案不需要它们。

> 目标：手机（OPPO Find X7 Ultra / ColorOS）用 RustDesk 远程控制这台 Windows 电脑；**全程局域网、不经过公网、不消耗移动数据、不查 IP、不手输 IP**，手机点一下收藏项就直接连上并进入登录。
>
> 结论：**手机 Termux 里跑一个本地 TCP 转发守护进程（监听 `127.0.0.1:21119`），PC 用 SYSTEM 计划任务在网关/IP 变化时把自己的当前 IP 推给手机；手机 RustDesk 收藏固定地址 `127.0.0.1:21119`。** 不用路由器、不改 RustDesk 源码、不用 hbbs/hbbr，而且连接是 RustDesk 的 **Direct IP 直连**（不是 Relay）。

---

## 1. 为什么选这个方案（以及为什么“手机跑 hbbs”原样不可行）

### 1.1 候选方向对比

| 方案 | 一键 | 依赖 IP 不变 | 走公网 | 真正直连 | 结论 |
|---|---|---|---|---|---|
| **手机本地转发 `127.0.0.1:21119` → PC `21118`，PC 自动推送 IP** | ✅ 收藏固定地址 | ❌ 自动更新 | ❌ | ✅ Direct IP | **推荐** |
| 手机 Termux 跑 hbbs + hbbr，App 服务器填 `127.0.0.1` | ✅ | ❌ | ❌ | ❌ 实际会回退 Relay | 见 1.2，不选 |
| 加路由器/网线固定网段 | ✅ 收藏固定 IP | ❌ 固定了 | ❌ | ✅ | 最稳但需硬件；兜底 |
| 自编译 RustDesk 扫描 /24 | ✅ | ❌ | ❌ | ✅ | 成本最高，维护 APK/EXE，可能连错设备；不选 |
| 局域网发现 / mDNS `.local` | ❌ | — | — | — | 已排除 |
| USB + `adb reverse` | ✅（有线） | ❌ | ❌ | ✅ | 插线兜底 |

### 1.2 候选 2（手机跑 hbbs，App 服务器填 127.0.0.1）的隐藏问题

这个思路很自然：手机 App 把信令服务器指向 `127.0.0.1:21126`，PC 指向 `<网关>:21126`，hbbs 都在手机本机，听起来完全本地。但按 RustDesk 1.5.5 的代码路径，它会**回退成 Relay，而不是直连**：

1. 手机 App 连接 `127.0.0.1:21126` 时，`Client::_start()` 里 `my_addr = socket.local_addr()`，得到的是 `127.0.0.1:<临时端口>`。
2. hbbs 把手机和 PC 视为同一 LAN 后（`--mask`），会让 PC 发 `FetchLocalAddr`，PC 回一个本地监听地址（`10.21.106.247:<临时端口>`），手机收到 `is_local=true` 的 `PunchHoleResponse`。
3. 手机进入 `Client::connect()` 的直连分支：`connect_tcp_local(peer, Some(local_addr), ...)`，其中 `local_addr` 就是第 1 步的 `127.0.0.1:<端口>`。
4. `FramedStream::new()` 会 `socket.bind(local_addr)` 后再 `connect(peer)`——把源地址绑在回环地址上，去连 `10.21.106.247`，在 Linux/Android 上必然失败。
5. 因为 hbbs 返回了 `relay_server`，RustDesk 随后走 hbbr 中继。数据仍不出局域网，但**不是 Direct 直连**，手机 UI 也会显示 Relay。

要让它变直连，只能让手机 App 的服务器地址变成非回环地址（网关 IP 每次热点重启都会变，App 私有配置 Termux 无 root 改不了），或者改客户端源码不再绑定回环 `local_addr`。前者破坏“一键”，后者就是自编译路线。因此不采用。

### 1.3 本地转发的思路

既然 RustDesk 的 **Direct IP 模式** 只要拿到一个 `IP:端口` 就完全不经过信令服务器，那就把“变化的 PC IP”藏在一个**永远不变的手机本地地址**后面：

- 手机收藏：`127.0.0.1:21119`（固定，永远不变）。
- 手机 Termux：TCP 转发 `127.0.0.1:21119` → `<PC 当前 IP>:21118`。
- PC：SYSTEM 计划任务检测当前热点网关和本机 IP，设置好 RustDesk 直连选项，并把 `<PC 当前 IP>` 通过 TCP/UDP 推给手机的控制端口 `21120`。

RustDesk 走的是 `is_ip_str("127.0.0.1:21119")` 的 Direct IP 分支，不查服务器、不心跳、不打洞、不中继；实际跨网线的只有手机热点接口 → PC:21118 这一条 TCP。PC 的 `allow-only-conn-window-open` 被关闭后，即使 RustDesk 主窗口没开也能连入——这也正是之前直连失败的根因。

---

## 2. 架构与端口

```
┌──────────────────────────── 手机（热点 AP，网关如 10.21.106.186）────────────────────────────┐
│                                                                                              │
│  RustDesk App ──TCP──▶ 127.0.0.1:21119 ──▶ rustdesk-lan-proxy.py ──TCP──▶ PC_IP:21118         │
│  （收藏项固定）           （本地转发守护进程）            ▲                    │              │
│                                                          │ 目标 IP 动态更新     │              │
│  控制端口 0.0.0.0:21120（TCP + UDP）◀── SET <PC_IP> ─────┘                    │              │
│                                                                              │              │
└──────────────────────────────────────────────────────────────────────────────┼──────────────┘
                                                                               │ 热点局域网
┌──────────────────────────── PC（Windows 11，RustDesk 服务）───────────────────▼──────────────┐
│  RustDesk 服务：direct-server=Y，direct-access-port=21118，allow-only-conn-window-open=N       │
│  SYSTEM 计划任务 RustDesk-LAN-Sync：检测网关/本机 IP → 设置选项 → 向 <网关>:21120 推送 IP      │
└──────────────────────────────────────────────────────────────────────────────────────────────┘
```

| 端口 | 位置 | 用途 |
|---|---|---|
| TCP 21118 | PC | RustDesk Direct IP 监听（`direct-server=Y`） |
| TCP 21119 | 手机 `127.0.0.1` | 本地转发入口，手机收藏这个地址 |
| TCP/UDP 21120 | 手机 `0.0.0.0` | 接收 PC 推送的当前 IP（TCP 优先，UDP 兜底） |
| 21116/21117 | 不使用 | 不跑 hbbs/hbbr，RustDesk 信令/中继配置保持 `127.0.0.1` 以阻止访问公网 |

---

## 3. 交付文件

把 `deliverables\RustDesk-LAN\` 整个目录复制到 PC 的 `D:\RustDesk-LAN\`：

```
D:\RustDesk-LAN\
├─ Sync-RustDeskLan.ps1          # SYSTEM 任务：设置 RustDesk 选项 + 推送本机 IP
├─ Install-RustDeskLanTask.ps1   # 管理员运行一次：注册 SYSTEM 任务并立即执行
├─ pc-sync.log                   # 运行日志（自动生成）
└─ phone\
   ├─ rustdesk-lan-proxy.py      # 手机 Termux 内的转发守护进程
   ├─ start-rustdesk-lan.sh      # 手机 Termux 启动/检查脚本
   └─ 10-rustdesk-lan.sh         # 放到 ~/.termux/boot/ 的开机自启脚本
```

手机侧目录为 `~/.rustdesk-lan/`，里面放 `rustdesk-lan-proxy.py`、`start-rustdesk-lan.sh`、`target.txt`（自动生成）。

---

## 4. 实施步骤

### 步骤 0：先关掉 `allow-only-conn-window-open`（硬前提）

在 PC 的 RustDesk 窗口：`设置 → 安全 → 安全`，取消勾选“仅当 RustDesk 窗口打开时允许连接”（Only allow connection if RustDesk window is open）。再到 `设置 → 安全 → 密码` 确认已设置**固定密码**（后面的 `verification-method = use-permanent-password` 用它）。

> 说明：用户态 GUI 的勾选不一定落到服务配置。PC 端脚本会以 SYSTEM 身份通过 IPC 把**服务态**设为 `N` 并回读验证；即使 GUI 已取消，也请以安装脚本打印的服务配置为准。该判断位于 `src/server/connection.rs` 的 `Connection::on_open()`：`allow-only-conn-window-open == "Y"` 时直接回 `The main window is not open`。

### 步骤 1：手机 Termux 准备转发守护进程

1. 安装 **Termux** 和 **Termux:Boot**（用 F-Droid 版本，不要用 Google Play 的老版本；两者签名要一致）：
   - <https://f-droid.org/packages/com.termux/>
   - <https://f-droid.org/packages/com.termux.boot/>
2. 打开一次 **Termux:Boot**（注册开机广播接收器），打开 Termux，执行：

```sh
pkg update -y
pkg install -y python
mkdir -p ~/.rustdesk-lan
```

3. 把交付包 `phone/` 下的 `rustdesk-lan-proxy.py` 和 `start-rustdesk-lan.sh` 放进 `~/.rustdesk-lan/`（可通过 USB/网盘/`adb push`，或在 Termux 里用 `cat > 文件 <<'EOF' ... EOF` 粘贴），然后：

```sh
chmod +x ~/.rustdesk-lan/start-rustdesk-lan.sh
~/.rustdesk-lan/start-rustdesk-lan.sh
```

预期输出：

```
proxy: running (pid 12345)
favorite: 127.0.0.1:21119
target: (waiting for the PC to push its IP)
```

> 如果显示 `python is not installed`，先 `pkg install -y python`。如果 `FAILED to start`，看 `~/.rustdesk-lan/proxy.log`（常见是 21119/21120 被占用）。

### 步骤 2：手机 RustDesk 配置（阻止它连公网）

打开手机 RustDesk：`设置 → ID/Relay Server`：

| 字段 | 值 |
|---|---|
| ID Server | `127.0.0.1` |
| Relay Server | `127.0.0.1` |
| API Server | 留空 |
| Key | 留空 |

点 OK。保存时 App 只做地址解析（`test_if_valid_server` 调 `to_socket_addrs`，不真的连端口），所以一定能保存成功。这样 App 不会再去连 RustDesk 公共服务器；它自己的“在线/离线”状态可能显示离线或一直重连 `127.0.0.1:21116`，**不用管**——Direct IP 收藏项不走信令服务器。

> 如果你暂时不想改服务器设置，也可以先保持原样测试直连；但为了“全程不经过公网”，最终建议按上表改成 `127.0.0.1`。

### 步骤 3：PC 安装 SYSTEM 自动任务

1. 把交付包复制到 `D:\RustDesk-LAN\`。
2. 右键“终端”/PowerShell → **以管理员身份运行**：

```powershell
cd D:\RustDesk-LAN
powershell -NoProfile -ExecutionPolicy Bypass -File .\Install-RustDeskLanTask.ps1
```

脚本会：

- 注册计划任务 `RustDesk-LAN-Sync`，运行账户为 **SYSTEM**（SID `S-1-5-18`），最高权限；
- 触发器：开机后 15 秒、网络连接事件（NetworkProfile 10000，延迟 5 秒）、每 1 分钟重复；
- 立即运行一次：设置 RustDesk 服务选项，并把本机 IP 推给手机 `网关:21120`；
- 打印 `pc-sync.log` 末尾和 RustDesk 服务配置里的关键项。

预期日志类似：

```
[... ] gateway=10.21.106.186 pc_ip=10.21.106.247 if=WLAN
[... ] rustdesk id=176924789
[... ] allow-only-conn-window-open: 'Y' -> 'N'          # 若原本已是 N 会显示 unchanged
[... ] direct-server = 'Y' (unchanged)
[... ] direct-access-port = '21118' (unchanged)
[... ] verification-method = 'use-permanent-password' (unchanged)
[... ] api-server = 'http://127.0.0.1' (unchanged)
[... ] relay-server = '127.0.0.1' (unchanged)
[... ] custom-rendezvous-server = '127.0.0.1' (unchanged)
[... ] push to phone: tcp=True udp=False (target 10.21.106.247:21118, favorite 127.0.0.1:21119)
[... ] --- sync ok ---
```

服务配置应显示 `allow-only-conn-window-open = N`、`direct-server = Y`、`direct-access-port = '21118'`。

> **为什么必须用 SYSTEM 任务**：RustDesk 的 `--option` CLI 在 `src/platform/windows.rs::is_root()` 里判断的是 `is_local_system()`（LocalSystem SID），不是“管理员提权”。在普通管理员 PowerShell 里手动执行 `rustdesk.exe --option ...` 仍会提示 `Installation and administrative privileges required!`。安装脚本注册的 SYSTEM 任务正好满足这个要求。

此时手机 Termux 里应看到：

```sh
cat ~/.rustdesk-lan/target.txt     # 输出 10.21.106.247
tail -n 5 ~/.rustdesk-lan/proxy.log
# target updated to 10.21.106.247:21118 via tcp ('10.21.106.247', ...)
```

### 步骤 4：手机连接并收藏

1. 打开手机 RustDesk，在主界面 ID 框输入 `127.0.0.1:21119`，点连接。
2. 应弹出 PC 的登录密码框；输入固定密码，进入桌面。
3. 返回后把它加入收藏（或从最近列表加星）。建议把收藏别名改成“电脑”之类，显示更干净。
4. 以后**点这个收藏项**即可：RustDesk 直接连 `127.0.0.1:21119`，本地转发到 PC:21118，不再查 IP、不再经过任何服务器。

> 如果 ID 框不接受带端口的地址（正常情况下 RustDesk 1.5.5 的 `is_ip_str` 支持 `IP:port`，见 `hbb_common/src/lib.rs::is_ipv4_str` 的正则），可改手机转发端口为 21118，收藏 `127.0.0.1`；但不建议，21118 可能与手机 RustDesk 自身监听冲突。先按 21119 测试。

### 步骤 5：手机开机自启与 ColorOS 保活

```sh
mkdir -p ~/.termux/boot
cp ~/.rustdesk-lan/10-rustdesk-lan.sh ~/.termux/boot/10-rustdesk-lan.sh
chmod +x ~/.termux/boot/10-rustdesk-lan.sh
```

（`10-rustdesk-lan.sh` 等 10 秒后调用 `start-rustdesk-lan.sh`；启动脚本内部已调用 `termux-wake-lock`。）

ColorOS 必须做的保活设置（不同版本菜单名略有差异）：

- 设置 → 应用 → 应用管理 → **Termux** → 耗电管理：允许**后台活动**、允许**自启动**；电池优化设为“不优化”。
- 同样设置 **Termux:Boot** 和 **RustDesk**：允许自启动/后台活动、不优化电池。
- 最近任务里给 Termux 和 RustDesk **加锁**，不要一键清理。
- 设置 → 电池 → 更多设置：关闭“睡眠待机优化”或把 Termux 加入白名单。
- 开发者选项 → 关闭“暂停执行已缓存的应用”（部分 ColorOS 叫“停用子进程限制”），避免 Android 12+ 的 PhantomProcessKiller 杀掉 Termux 子进程。
- 个人热点设置：关闭“无设备连接时自动关闭热点”（若有）；确认没有客户端隔离/黑名单。
- 保持 Termux 通知栏的“Wake lock held”通知存在。

### 步骤 6：验收

1. **直接点收藏项**：应直接弹出密码框并进入桌面。
2. **重开热点测试**：关闭再打开手机热点（网段/网关会变），等 PC 重新连上 Wi-Fi，等 5–60 秒，看 `pc-sync.log` 出现新的 `gateway=... pc_ip=...` 且 `push to phone: tcp=True`；看手机 `target.txt` 已变成新 IP。再点收藏项，应仍能直连。
3. **重启手机测试**：重启后不要手动打开 Termux，等 15–30 秒，直接点 RustDesk 收藏项；若失败，打开 Termux 执行 `~/.rustdesk-lan/start-rustdesk-lan.sh` 看输出，并检查 ColorOS 自启动/电池白名单。
4. **直连确认**：PC 的 RustDesk 服务日志（管理员可读 `C:\Windows\ServiceProfiles\LocalService\AppData\Roaming\RustDesk\log\RustDesk_rCURRENT.log`）里应看到 `direct access from ...`；手机连接界面不应显示 Relay。

---

## 5. 故障排查

| 现象 | 原因与处理 |
|---|---|
| 安装脚本日志 `push to phone: tcp=False udp=False` / `Cannot push PC IP` | 手机守护进程没启动，或 ColorOS 拦截了“热点客户端 → 手机本机端口”。Termux 里 `cat ~/.rustdesk-lan/proxy.log` 确认有 `ready: ... control tcp/udp 0.0.0.0:21120`；确认 Termux 保活；在 PC 上 `Test-NetConnection <网关> -Port 21120` 复测。若始终被拦，走第 8 节兜底。 |
| 点收藏后提示 `The main window is not open` | 服务态 `allow-only-conn-window-open` 仍为 `Y`。看安装脚本打印的服务配置；确认 `pc-sync.log` 里该项为 `N`。 |
| 点收藏后一直转圈/连接失败 | 看手机 `proxy.log` 是否有 `connect <ip>:21118 failed`。确认 `target.txt` 是 PC 当前 IP（不是旧 IP）；确认 PC `direct-server=Y`、`direct-access-port=21118`，且 PC 本机 `Test-NetConnection 127.0.0.1 -Port 21118` 可通；确认 Windows 防火墙允许 RustDesk。 |
| 点收藏后提示密码错误/没有密码框 | 确认 PC 已设置固定密码，且服务选项 `verification-method = use-permanent-password`；必要时在 RustDesk 窗口重新设置固定密码。 |
| 重开热点后第一次点失败，过一会又好了 | PC 任务还没跑（网络事件通常 5–10 秒，最慢 1 分钟）。看 `pc-sync.log` 最新一条和手机 `target.txt`。 |
| 手机 App 显示离线/一直重连 | 正常：服务器被故意设为 `127.0.0.1` 以阻止公网连接；Direct IP 收藏项不依赖它。 |
| 锁屏/过一会儿就断 | ColorOS 杀了 Termux 或限制后台网络。按步骤 5 设置白名单、加锁、保持 wake lock；开发者选项关闭子进程限制。 |
| PC 端 `--option` 提示需要管理员权限 | 正常：该 CLI 要 SYSTEM。不要手动在管理员 PowerShell 里跑，交给 `Install-RustDeskLanTask.ps1` 注册的 SYSTEM 任务。 |

---

## 6. 关于“全程不经过公网 / 不消耗移动数据”

- 本方案里 RustDesk 的控制流和媒体流：手机 App → 手机本地转发 → 热点局域网 → PC:21118，**不经过任何公网服务器或中继**。
- PC 和手机的 RustDesk 自定义服务器都设为 `127.0.0.1`，不会去连 RustDesk 公共 ID/中继服务器。
- RustDesk 客户端仍可能有可选的公网探测（如软件更新检查、启动时的 IPv6 STUN 探测）。要硬保证“一个公网包都不发”，最彻底的做法是：**开热点时关掉手机移动数据**（热点仍可作纯局域网 AP，PC 只是没有外网）。这样 PC 物理上无法访问公网，RustDesk 只能走局域网；需要给 PC 上网时再开移动数据。

---

## 7. 如果以后要改 RustDesk 源码（本方案不需要）

本方案不改源码。若走候选方向 3（自编译客户端 + 扫描 /24），需要动的位置：

- `src/lan.rs`：`wait_response()` 把发现的 IP 存在 `DiscoveryPeer.ip_mac`，`id` 仍是 9 位 ID；`handle_received_peers()` 落盘 `RustDesk_lan_peers.toml`。
- `flutter/lib/common/widgets/peer_card.dart`：`gestureDetector()` 的点击回调、`connectInPeerTab()` 最终把 `peer.id` 传给连接入口；要改成传 `IP:port` 才能绕开服务器解析。
- `src/client.rs`：`Client::_start()` 开头按 `is_ip_str(peer)` / `is_domain_port_str(peer)` 分流到直连，否则走 `get_rendezvous_server()` 信令；`Client::connect()` 里 `connect_tcp_local(peer, Some(local_addr), ...)` 就是 1.2 节回环绑定问题的位置（可在此处对 loopback `local_addr` 改为 `None`，但需要自编译 APK）。
- `src/common.rs`：`is_direct_ip_access()`、`get_rendezvous_server()`；`src/rendezvous_mediator.rs`：`direct_server()`、`get_relay_server()`。

代价：Android APK 与 Windows EXE 都要自签/自维护、GitHub Actions 构建链路、RustDesk 升级要重新合并；扫描 /24 还可能选错设备。不推荐。

---

## 8. 兜底方案

### 8.1 路由器 / 网线（最稳，需硬件）

- 用普通路由器（不必接外网）建立固定 LAN，例如 `192.168.50.0/24`；手机连路由器 Wi-Fi，PC 用网线接路由器 LAN 口。
- 给 PC 在路由器里做 DHCP 静态保留（如 `192.168.50.10`），或 PC 网卡设静态 IP。
- PC RustDesk 关闭 `custom-rendezvous-server`/`relay-server`/`api-server` 自定义项（或保持 127.0.0.1 也行），确保 `direct-server=Y`、`allow-only-conn-window-open=N`。
- 手机 RustDesk 清空自定义服务器/Key，收藏 `192.168.50.10`（或 `192.168.50.10:21118`）。之后永远一键直连，不依赖 Termux/PC 任务。
- 代价：路由器硬件；手机不再用热点，而是连路由器 Wi-Fi（仍完全局域网）。

### 8.2 USB + `adb reverse`（有线、零后台服务）

- 手机开 USB 调试并连 PC；PC 装 Android platform-tools。
- PC 执行：`adb reverse tcp:21119 tcp:21118`（手机 `127.0.0.1:21119` → PC `127.0.0.1:21118`）。
- 手机 RustDesk 收藏 `127.0.0.1:21119`（与无线方案同一个收藏项，可无缝切换）。
- 只要 USB 连着且 `adb reverse` 生效，点收藏即可直连；不需要 Termux 守护进程。缺点是必须插线，断开后需重跑 `adb reverse`。

---

## 9. 已验证/依据的源码位置（RustDesk 1.5.5）

- `rustdesk/src/server/connection.rs` `Connection::on_open()`：`allow-only-conn-window-open == "Y"` 时拒绝未开窗口的连接，返回 `The main window is not open`。
- `rustdesk/src/platform/windows.rs::is_root()` + `src/platform/windows.cc::is_local_system()`：CLI `--option` 的权限判断是 LocalSystem SID，不是普通管理员。
- `rustdesk/src/core_main.rs` `--option` 分支：通过 IPC 读写服务选项；`src/ipc.rs::CheckIfRestart` 在 `custom-rendezvous-server` 等变化时重启 `RendezvousMediator`。
- `rustdesk/src/rendezvous_mediator.rs::direct_server()`：`direct-server=Y` 时监听 `direct-access-port`（默认 21118）；`get_direct_port()` 读取 `direct-access-port`。
- `rustdesk/src/client.rs::_start()`：`is_ip_str(peer)` 直接 `connect_tcp_local(check_port(peer, 21118), None, ...)`，不走信令服务器；`is_domain_port_str` 类似。`Client::connect()` 的直连分支会用 `my_addr` 作为本地绑定地址（1.2 节问题来源）。
- `hbb_common/src/lib.rs::is_ipv4_str()`：IPv4 正则允许可选 `:端口`，所以 `127.0.0.1:21119` 被识别为 Direct IP。
- `hbb_common/src/tcp.rs::FramedStream::new()` / `socket_client.rs::connect_tcp_local()`：有 `local_addr` 时会 `bind(local_addr)` 再 `connect`。
- `rustdesk/flutter/lib/common/formatter/id_formatter.dart`：ID 输入框只对纯数字做三位分组，非数字（IP/域名/IP:端口）原样保留。
- `rustdesk/flutter/lib/common.dart::setServerConfig()`：手机保存 ID/Relay Server 前调用 `mainTestIfValidServer`，后者只做 `to_socket_addrs` 地址解析，不建立 TCP 连接。

---

## 10. 卸载 / 回滚

```powershell
# 管理员 PowerShell
Unregister-ScheduledTask -TaskName 'RustDesk-LAN-Sync' -Confirm:$false
```

手机 Termux：

```sh
kill "$(cat ~/.rustdesk-lan/proxy.pid)" 2>/dev/null
rm -f ~/.termux/boot/10-rustdesk-lan.sh
```

需要恢复 RustDesk 原设置时，在 GUI 里把 ID/Relay Server 改回默认/留空，并删除收藏项。PC 的 `allow-only-conn-window-open` 建议保持 `N`，否则窗口未开时仍无法被连接。
