# 自编译 RustDesk 1.5.5 Android 客户端（局域网发现卡片 → 直连）

点局域网发现列表里的电脑卡片，直接用发现到的 `IP:21118` 直连（等价于手动在 ID 框输入 IP），绕过 9 位 ID 走 hbbs 信令/中继的路径。**PC 端不需要 hbbs/hbbr，全程局域网、不走公网。**

本仓库包含 GitHub Actions 云端构建工作流、3 处源码改动的补丁，以及完整的交接/排错文档。不用本地装 WSL/NDK/vcpkg，Actions 按 RustDesk 官方 CI 流程编译出 APK 并自动挂到 Release。

## 仓库内容

```
.github/workflows/build-lan-apk.yml   # 云端构建流程（只编 arm64-v8a，自动发 Release）
lan-direct-connect.patch              # 3 处源码改动（针对 RustDesk 1.5.5）
README.md                             # 本文件
docs/
├── HANDOFF.md                        # 2026-12-23 项目交接说明（方案、踩坑、目录）
├── release-signing.md                # 可选：改用固定 release keystore 签名（去掉 debug 签名）
├── android-build/
│   ├── README.md                     # 本地 WSL 构建路线：原理、工具链、步骤、验证、排错
│   ├── build-android.sh              # 本地 WSL 构建脚本（info/source/deps/bridge/patch/apk/all）
│   └── lan-direct-connect.patch      # 与根目录同一份补丁
└── legacy/                           # 【已废弃，仅回退参考】旧方案：Termux 本地转发 + PC 同步脚本
    ├── README.md
    ├── Sync-RustDeskLan.ps1
    ├── Install-RustDeskLanTask.ps1
    └── phone/
```

> `out/` 下的 APK 副本已在 `.gitignore` 中忽略，不进 Git；成品见 Release。

## 源码改动（`lan-direct-connect.patch`）

1. `src/ui_interface.rs::get_lan_peers()`：返回 JSON 增加 `"ip"`，取 `peer.ip_mac` 中首个非回环/非 link-local 的 IPv4。
2. `flutter/lib/models/peer_model.dart`：`Peer` 增加 `lanIp`（`fromJson` 读 `json['ip']`，`toJson`/构造/`==`/`copy` 同步）。
3. `flutter/lib/common/widgets/peer_card.dart::connectInPeerTab()`：`tab == PeerTabIndex.lan && peer.lanIp.isNotEmpty` 时 `targetId = '${peer.lanIp}:21118'`，否则仍用 `peer.id`；卡片单击和菜单里的连接/传文件/终端/摄像头都走此入口。

## 触发与产物

- 推送到 `main` 会自动触发；也可以到仓库 **Actions → Build LAN-direct APK → Run workflow** 手动重跑。
- 首次全量约 **60–120 分钟**（大头是 vcpkg 从源码编译 ffmpeg / aom / opus / libvpx / libyuv），不需要任何 Secrets，用的是公开仓库免费额度。
- 成功后：
  - Release 页 `v1.5.5-lan-direct` 下有 `rustdesk-1.5.5-arm64-lan-direct.apk`（可直接用手机浏览器下载，GitHub 打不开时给链接前加 `https://gh-proxy.com/`）。
  - Actions 运行页底部 Artifacts 里也有同一个 APK（需登录下载）。
- 当前已构建成功的仓库与产物（2026-12-15）：
  - 仓库：https://github.com/smallerror666/rustdesk-lan-android
  - Release：https://github.com/smallerror666/rustdesk-lan-android/releases/tag/v1.5.5-lan-direct
  - APK 直链：https://github.com/smallerror666/rustdesk-lan-android/releases/download/v1.5.5-lan-direct/rustdesk-1.5.5-arm64-lan-direct.apk
  - 大小 31,164,335 字节；sha256 `879657145d01e4ed21b416f7d492154cbf372631c48e086c69cc5d71021fd753`
  - 本地副本：`out/rustdesk-1.5.5-arm64-lan-direct.apk`（未提交）
  - 构建耗时 26 分 51 秒（run 49513763680，23 步全绿）；期间修复过一次：apt 需带 `gcc-multilib g++-multilib libxdo-dev`，且编译 Rust 库时要用 `BINDGEN_EXTRA_CLANG_ARGS` 指向 NDK sysroot（否则 hwcodec 的 bindgen 报 `bits/libc-header-start.h` 找不到）。

## 手机安装后

1. 手机连自己的热点，电脑连手机热点。
2. 打开 RustDesk → 局域网发现页 → 点这台电脑的卡片 → 应直接弹出密码框（连接目标是 `10.21.106.x:21118`）。
3. 电脑端只需保持：`direct-server = 'Y'`、`allow-only-conn-window-open = 'N'`、`verification-method = 'use-permanent-password'`，防火墙放行 TCP 21118。不需要 hbbs/hbbr，也不需要旧方案的 Termux 和同步脚本。

### 关于签名与手机上的“高风险”提示

- APK 是 **release 构建**（Flutter `--release`，不是可调试包），但用的是 Android **debug 签名证书**（与 RustDesk 官方 CI 一致）。因此不能覆盖安装官方 RustDesk：**先卸载官方版再装**；每次云端重编签名都会变，重装前也要先卸载旧版。
- 手机上出现的“高风险”是 ColorOS 对 **非应用商店来源（侧载）+ 自签名/调试证书** APK 的常规安全提示，不代表检测到病毒或改了功能；选“继续安装 / 了解风险并安装”即可，不影响使用。
- 想只去掉“debug 签名”这一项、并让后续重编能覆盖安装：改用固定 release keystore 签名，见 [`docs/release-signing.md`](./docs/release-signing.md)。侧载本身带来的提示仍可能保留（除非上架应用商店/进入厂商白名单），一般没必要为它重编。

## 常见失败点

| 失败步骤 | 处理 |
|---|---|
| `Clone RustDesk 1.5.5` | GitHub 托管 runner 访问 GitHub 正常，偶发失败重跑即可 |
| `Generate flutter-rust-bridge files` | 多为 `flutter pub get --enforce-lockfile` 或 FRB 版本漂移；确认 env 里版本没被改动 |
| `Build vcpkg dependencies` | ffmpeg 编译最慢；若 OOM 重跑，或把 `vcpkg` 的 `X_VCPKG_ASSET_SOURCES` 换镜像 |
| `Build APK` | 看 Gradle 报错；`local.properties` 由 flutter 自动生成，`ANDROID_HOME` 已在前面步骤写入 |
| Release 步骤 403 | 仓库 Settings → Actions → General → Workflow permissions 需为 Read and write（工作流已声明 `permissions: contents: write`） |

## 文档

- 交接说明与全部踩坑：[`docs/HANDOFF.md`](./docs/HANDOFF.md)
- 源码改动原理、工具链、本地 WSL 构建、验证清单、排错：[`docs/android-build/README.md`](./docs/android-build/README.md)
- 可选 release 签名：[`docs/release-signing.md`](./docs/release-signing.md)
- 已废弃的旧方案（Termux 转发）：[`docs/legacy/README.md`](./docs/legacy/README.md)
