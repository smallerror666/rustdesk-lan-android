# GitHub Actions 构建自编译 Android 客户端（局域网发现卡片 → 直连）

不用本地装 WSL/NDK/vcpkg：把这 3 个文件放进你的一个 GitHub 仓库，Actions 在云端按 RustDesk 官方 CI 流程编译出 APK，并自动挂到 Release 上，手机直接下载安装。

## 仓库里需要放的文件

```
.github/workflows/build-lan-apk.yml   # 云端构建流程（只编 arm64-v8a）
lan-direct-connect.patch              # 3 处源码改动（见 android-build/README.md 第 1 节）
README.md                             # 本文件
```

## 触发与产物

- 推送到 `main` 会自动触发；也可以到仓库 **Actions → Build LAN-direct APK → Run workflow** 手动重跑。
- 首次全量约 **60–120 分钟**（大头是 vcpkg 从源码编译 ffmpeg / aom / opus / libvpx / libyuv），不需要任何 Secrets，用的是公开仓库免费额度。
- 成功后：
  - Release 页 `v1.5.5-lan-direct` 下有 `rustdesk-1.5.5-arm64-lan-direct.apk`（可直接用手机浏览器下载，GitHub 打不开时给链接前加 `https://gh-proxy.com/`）。
  - Actions 运行页底部 Artifacts 里也有同一个 APK（需登录下载）。
- APK 用 Android debug 签名（与官方 CI 一致）：**手机先卸载官方 RustDesk 再装**；每次云端重编签名都会变，重装前也要先卸载旧版。

## 手机安装后

1. 手机连自己的热点，电脑连手机热点。
2. 打开 RustDesk → 局域网发现页 → 点这台电脑的卡片 → 应直接弹出密码框（连接目标是 `10.21.106.x:21118`）。
3. 电脑端只需保持：`direct-server = 'Y'`、`allow-only-conn-window-open = 'N'`、防火墙放行 TCP 21118。不需要 hbbs/hbbr，也不需要旧方案的 Termux 和同步脚本。

## 常见失败点

| 失败步骤 | 处理 |
|---|---|
| `Clone RustDesk 1.5.5` | GitHub 托管 runner 访问 GitHub 正常，偶发失败重跑即可 |
| `Generate flutter-rust-bridge files` | 多为 `flutter pub get --enforce-lockfile` 或 FRB 版本漂移；确认 env 里版本没被改动 |
| `Build vcpkg dependencies` | ffmpeg 编译最慢；若 OOM 重跑，或把 `vcpkg` 的 `X_VCPKG_ASSET_SOURCES` 换镜像 |
| `Build APK` | 看 Gradle 报错；`local.properties` 由 flutter 自动生成，`ANDROID_HOME` 已在前面步骤写入 |
| Release 步骤 403 | 仓库 Settings → Actions → General → Workflow permissions 需为 Read and write（工作流已声明 `permissions: contents: write`） |

## 本地对照

源码改动说明、原理、电脑端配置与验证清单见 [`../android-build/README.md`](../android-build/README.md) 第 1、4、6、8 节；`android-build/build-android.sh` 是等价的本地 WSL 构建脚本（走 Actions 时不需要）。
