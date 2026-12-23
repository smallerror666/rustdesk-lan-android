# 项目交接说明（HANDOFF）

> 仓库归档说明：本文中的绝对路径指旧工作区；对应内容已复制到本仓库 `docs/` 下（`android-build/` → `docs/android-build/`，旧方案 `README.md`/`*.ps1`/`phone/` → `docs/legacy/`）。

> 生成时间：2026-12-23。目标：手机（OPPO Find X7 Ultra / ColorOS）用 RustDesk 经手机热点远程控制本机 Windows 11，**全程局域网直连、不走公网、不耗移动数据**；一键入口 = **局域网发现列表里的电脑卡片**，点一下直接弹密码框。

## 一、最终方案（已落地并构建成功）

自编译 RustDesk 1.5.5 Android 客户端：把局域网发现拿到的 PC IP 传给 Flutter，卡片点击时用 `IP:21118` 直连（等价于手动在 ID 框输入 IP），绕开 9 位 ID 走 hbbs 信令的路径。PC 端不需要 hbbs/hbbr。

- 公开仓库：https://github.com/smallerror666/rustdesk-lan-android
- 成功运行：https://github.com/smallerror666/rustdesk-lan-android/actions/runs/49513763680 （26 分 51 秒，23 步全绿）
- Release：https://github.com/smallerror666/rustdesk-lan-android/releases/tag/v1.5.5-lan-direct
- APK：`rustdesk-1.5.5-arm64-lan-direct.apk`，31,164,335 字节，sha256 `879657145d01e4ed21b416f7d492154cbf372631c48e086c69cc5d71021fd753`
- 仅 arm64-v8a、Android debug 签名（与官方 CI 一致），安装前必须卸载官方 RustDesk；每次重编签名会变，覆盖安装前需卸载旧版。
- 手机上已安装并出现“高风险”提示（非官方签名 + 侧载的正常提示），体积 31 MB vs 官方 universal 75.5 MB（官方单 arm64 包 28 MB，量级一致）。
- **尚未确认**：手机点局域网卡片是否已实际直连成功（用户未反馈实测结果）。

## 二、源码改动（`lan-direct-connect.patch`，针对 RustDesk 1.5.5，3 个文件）

1. `src/ui_interface.rs::get_lan_peers()`：返回 JSON 增加 `"ip"`，取 `peer.ip_mac` 中首个非回环/非 link-local 的 IPv4。
2. `flutter/lib/models/peer_model.dart`：`Peer` 增加 `lanIp`（`fromJson` 读 `json['ip']`，`toJson`/构造/`==`/`copy` 同步）。
3. `flutter/lib/common/widgets/peer_card.dart::connectInPeerTab()`：`tab == PeerTabIndex.lan && peer.lanIp.isNotEmpty` 时 `targetId = '${peer.lanIp}:21118'`，否则仍用 `peer.id`；卡片单击和菜单里的连接/传文件/终端/摄像头都走此入口。

补丁已在 1.5.5 原始文件上 `git apply --check` 验证通过。PC 端无需改代码，只需保持 `direct-server='Y'`、`allow-only-conn-window-open='N'`、`verification-method='use-permanent-password'`，防火墙放行 TCP 21118。注意 `rustdesk.exe --option` 仅 SYSTEM 身份生效（普通管理员无效）。

## 三、关键结论与踩坑（别重复走）

- 此前连不上根因：`allow-only-conn-window-open='Y'`，`Connection::on_open()` 在未开主窗口时返回 `The main window is not open`。
- 手机端跑 hbbs/hbbr 并把 App 服务器设 `127.0.0.1` 不可行：`my_addr` 为回环，直连时 `bind(127.0.0.1)` 失败回退 Relay（源码已核实）。
- mDNS `.local` 实测手机热点 AP 模式下不发查询，不可行；RustDesk 原版发现列表 `get_lan_peers()` 没把 IP 传给 Flutter，点击仍按 ID 走 hbbs。
- LocalSend 能做到是因为发现与传输一体、直接用发现的源 IP。
- GitHub 需走本机代理 `http://127.0.0.1:10808`；`github.com` 直连不稳，可用 `gh-proxy.com`。
- Actions 首次失败原因与修复：apt 需带 `gcc-multilib g++-multilib libxdo-dev`，编译 Rust 库时需 `BINDGEN_EXTRA_CLANG_ARGS="--target=aarch64-linux-android --sysroot=<NDK r28c sysroot>"`，否则 hwcodec bindgen 报 `bits/libc-header-start.h` 找不到。
- 工作流工具链版本对齐官方 CI：Flutter 3.24.5（构建）+ 3.22.3（bridge 生成）、Rust 1.75 + cargo-ndk 3.1.2、NDK r28c、vcpkg baseline `9e593bb18ea69cc5095e012465dcd675a822ed0d`、JDK 17、platform 36 / build-tools 36.0.0，并应用 `.github/patches/flutter_3.24.4_dropdown_menu_enableFilter.diff`。

## 四、目录结构（工作区 `C:/Users/wu/WorkBuddy AI/2026-12-15-16-01-20/`）

```
deliverables/RustDesk-LAN/
├── README.md                          # 【已废弃/仅作回退】旧方案：手机 Termux 本地转发 127.0.0.1:21119 → PC:21118
├── Sync-RustDeskLan.ps1               # 旧方案：PC 端 SYSTEM 同步脚本（设选项 + 推 IP 到手机 21120）
├── Install-RustDeskLanTask.ps1        # 旧方案：注册 SYSTEM 计划任务
├── phone/                             # 旧方案：rustdesk-lan-proxy.py / start-rustdesk-lan.sh / 10-rustdesk-lan.sh
├── android-build/                     # 【本地 WSL 构建路线，当前未使用，作备份】
│   ├── README.md                      # 环境清单、3 处改动原理、工具链版本、步骤、验证清单、排错、回滚、源码依据
│   ├── build-android.sh               # info/source/deps/bridge/patch/apk/all 子命令（仅 bash -n 通过，未端到端跑过）
│   └── lan-direct-connect.patch       # 与 github-actions 内同一份补丁
└── github-actions/                    # 【当前生效】GitHub 仓库本地副本（git remote: smallerror666/rustdesk-lan-android）
    ├── .github/workflows/build-lan-apk.yml   # 云端构建工作流（22 步，只编 arm64，自动发 Release）
    ├── lan-direct-connect.patch
    ├── README.md                      # Actions 用法、产物链接、常见失败点（本地已加“已构建成功”段落，尚未 commit/push）
    └── out/
        ├── rustdesk-1.5.5-arm64-lan-direct.apk          # 已下载的成品
        └── rustdesk-1.5.5-arm64-lan-direct.apk.sha256
src-check/
├── rustdesk-1.5.5/                    # 未修改的 RustDesk 1.5.5 源码（读码用，含子模块）
├── lan-direct-connect.patch           # 补丁草稿（同交付物）
└── rd.tar.gz                          # 源码 tarball
tools/gh/                              # GitHub CLI v2.107.0（gh.exe）；已登录账户 smallerror666（repo/workflow，凭据在系统 keyring）
.workbuddy-ai/memory/2026-12-15.md     # 本次工作的完整日志
```

## 五、可选的后续工作

1. 用户实测若卡片未直连：先看 `adb logcat` / RustDesk 连接日志里目标是否为 `10.21.106.x:21118`，再查 PC 防火墙、PC 是否连着手机热点、`allow-only-conn-window-open` 服务侧配置。
2. 固定签名 keystore（存为 GitHub Secrets），避免每次重编都要卸载旧版；风险提示仍在。
3. 需要 universal 包时改工作流加 `--target-platform android-armv7,android-arm64,android-x64` 并去掉 `--split-per-abi`。
4. 若想让“收藏的 9 位 ID”也直连：需在 `connect()` 前查 LanPeers 缓存并替换为 `IP:21118`，并提高发现刷新频率（`mainDiscover` 目前只在发现页触发）。
5. 不再需要 gh 登录时执行 `tools/gh/gh.exe auth logout`，或在 GitHub Settings → Applications 撤销 GitHub CLI。
6. 旧方案脚本（`deliverables/RustDesk-LAN/*.ps1`、`phone/`）与 `src-check/`、`tools/` 如确认无用可清理，可省约 110 MB。
