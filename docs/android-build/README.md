# 本地构建自编译 RustDesk Android 客户端（局域网发现卡片 → 直连）

目标：手机点「发现列表里的这台电脑」卡片，**直接用发现到的 IP:21118 直连**，弹出密码框，全程不经过公网、不查 IP、不手动输入。

- 改动 3 个文件，见 [`lan-direct-connect.patch`](./lan-direct-connect.patch)（已在 RustDesk 1.5.5 原始文件上通过 `git apply --check` 验证）。
- 构建流程照抄官方 CI（`.github/workflows/flutter-build.yml` 的 `build-rustdesk-android` 与 `bridge.yml`），目标只编 `arm64-v8a`（OPPO Find X7 Ultra 是骁龙 8 Gen 3，arm64）。
- 构建环境：**WSL2 + Ubuntu 24.04**，所有东西放 D 盘。
- 构建脚本：[`build-android.sh`](./build-android.sh)（`deps` / `bridge` / `apk` / `all`），也可按下面步骤手动敲。

---

## 0. 你本地需要什么（按这台机器的实际情况）

| 项目 | 现状 | 要求 / 动作 |
|---|---|---|
| WSL2 | `wsl.exe` 存在，但**没有任何发行版**；`HypervisorPresent=True` | 装 Ubuntu 24.04，**放到 D 盘**（C 盘只剩 21.8 GB，不够） |
| 磁盘 | C: 21.8 GB 空闲，D: 65.5 GB 空闲 | 建议 **≥ 60 GB 空闲**（源码 + 两套 Flutter + Android SDK/NDK + Rust + vcpkg 编译树 + Gradle 缓存约 45–55 GB）。D 盘刚好够，最好再清 10 GB |
| 内存 / CPU | 31.7 GB / 32 线程 | 够用，无需调整 |
| Windows 侧工具 | 没有 git / flutter / cargo / adb；只有 Oracle Java | **不需要在 Windows 上装**，全部在 WSL 里装（JDK 17 用 Ubuntu 的 openjdk-17） |
| 网络 | 之前实测 `github.com:443` 直连不稳，`gh-proxy.com` 可用；系统里已有 `HTTPS_PROXY`/`https_proxy` | WSL 里要显式 `export HTTPS_PROXY=http://<Windows 可达地址>:<端口>`，或开 WSL 镜像网络后用 `127.0.0.1`；crates/pub 可用国内镜像（见 5.1） |
| 手机 | 已装官方 RustDesk | 自编译 APK 签名不同，**必须先卸载官方版**（设置会丢，但你的配置在电脑侧，无影响） |
| 电脑 | RustDesk 1.5.5，`direct-server='Y'`、`allow-only-conn-window-open='N'` 已在用户态配置里 | 只需确认服务配置也是这两项（步骤 10）；**不需要 hbbs/hbbr，也不需要旧方案的 Termux 和同步脚本** |
| 时间 | 首次全量 | 约 1.5–2.5 小时（大头是 vcpkg 编译 aom/opus/libvpx/libyuv 等和 Rust 编译），第二次起增量 10–20 分钟 |

> 说明：本机没有可用的 WSL 发行版，构建脚本与步骤我**没有在本机端到端跑过**（补丁应用是实测通过的）。第一次跑如果某步报错，按第 5 节处理，或把报错贴回来。

---

## 1. 改了哪 3 处，为什么这样改

RustDesk 原版的路径是：发现列表卡片 → `connectInPeerTab(context, peer, PeerTabIndex.lan)` → `connect(context, peer.id)` → `Client::_start()` 里 9 位 ID 不是 IP，于是走 `get_rendezvous_server()` 信令（`127.0.0.1:21116`）→ 本机没有 hbbs，失败。

而「在 ID 框手动输入 `10.x.x.x:21118`」本来就能直连（`Client::_start()` 的 `is_ip_str(peer)` 分支 → `connect_tcp_local(check_port(peer, 21118))`）。所以只要让发现卡片把 `IP:21118` 传给 `connect()`，后面整条链路和手动输 IP 完全一致，风险最小。

| 文件 | 改动 |
|---|---|
| `src/ui_interface.rs` `get_lan_peers()` | 返回的 JSON 每条多一个 `"ip"` 字段：从 `peer.ip_mac` 的键里取第一个合法、非回环、非 169.254 的 IPv4 |
| `flutter/lib/models/peer_model.dart` `Peer` | 新增 `String lanIp`（`fromJson` 读 `json['ip']`，`toJson` 写回，构造参数默认 `''`，`copy`/`equal` 带上） |
| `flutter/lib/common/widgets/peer_card.dart` `connectInPeerTab()` | 当 `tab == PeerTabIndex.lan` 且 `peer.lanIp` 非空时，传给 `connect()` 的 id 改为 `'${peer.lanIp}:21118'`，否则仍用 `peer.id` |

覆盖范围：发现卡片单击、卡片右键/长按菜单里的连接、传输文件、摄像头、终端，全都走 `connectInPeerTab`，所以一起生效。桌面端不受影响（发现页只出现在移动端/局域网场景，逻辑上 `lanIp` 为空时行为不变）。

副作用（可接受）：直连后首页隐藏的 ID 输入框会显示 `10.x.x.x:21118`（因为 `connect()` 会把 id 填进输入框），返回后手动点连接也能用。

---

## 2. 工具链版本（与 1.5.5 CI 对齐，别随意升级）

| 组件 | 版本 |
|---|---|
| RustDesk 源码 | tag `1.5.5`（含子模块 `libs/hbb_common`） |
| Flutter（打 APK） | 3.24.5 + `.github/patches/flutter_3.24.4_dropdown_menu_enableFilter.diff` |
| Flutter（仅生成 bridge） | 3.22.3 |
| Rust | 1.75.0，targets：`aarch64-linux-android`、`armv7-linux-androideabi` |
| cargo-ndk | 3.1.2 |
| cargo-expand / flutter_rust_bridge_codegen | 1.0.95 / 1.80.1（`--features uuid`） |
| Android SDK | platform-tools、`platforms;android-36`、`build-tools;36.0.0`（`compileSdk 36`，AGP 8.10.1，Gradle 8.11.1） |
| NDK | r28c（`android-ndk-r28c-linux.zip`） |
| JDK | 17（`/usr/lib/jvm/java-17-openjdk-amd64`） |
| vcpkg | commit `9e593bb18ea69cc5095e012465dcd675a822ed0d` |

注意：`libs/hbb_common` 是 git 子模块，之前下载的 tarball 里是空的，本地构建必须用 `git clone --recurse-submodules` 拿到。

---

## 3. 步骤

### 步骤 0：Windows 侧装 WSL2（管理员 PowerShell，一次）

```powershell
wsl --install -d Ubuntu-24.04 --location D:\WSL\Ubuntu2404
```

- 如果 `--location` 不被支持，先 `wsl --install -d Ubuntu-24.04`，装完再 `wsl --shutdown` 并 `wsl --manage Ubuntu-24.04 --move D:\WSL\Ubuntu2404`（新版 WSL 支持），或 `wsl --export` / `--import` 迁到 D 盘。
- 装完进 Ubuntu 设用户名密码；之后所有命令都在 WSL 里执行。
- 确认 WSL 能上网：`curl -I https://dl.google.com`。不行就配代理（5.1）。
- 建议在 Windows 的 `%USERPROFILE%\.wslconfig` 里加（如果内存吃紧时用）：

```ini
[wsl2]
memory=20GB
processors=16
swap=8GB
```

### 步骤 1：拿源码 + 放补丁（WSL 内）

```bash
sudo apt-get update && sudo apt-get install -y git curl unzip zip file python3
mkdir -p ~/rd-build && cd ~/rd-build
git clone --depth 1 --branch 1.5.5 --recurse-submodules https://github.com/rustdesk/rustdesk.git
# 确认子模块到位（应该能看到 Cargo.toml）
ls rustdesk/libs/hbb_common/Cargo.toml
```

把本目录的 `lan-direct-connect.patch` 和 `build-android.sh` 拷到 WSL 的 `~/rd-build/`（例如从 Windows 资源管理器 `\\wsl$\Ubuntu-24.04\home\<你>\rd-build` 拷进去，或 `cp /mnt/d/...`）。然后：

```bash
chmod +x ~/rd-build/build-android.sh
~/rd-build/build-android.sh info
```

后面用脚本一条龙：

```bash
cd ~/rd-build
BUILD_ROOT=$HOME/rd-build ./build-android.sh all
```

也可以分步跑（推荐，出错好定位）：`./build-android.sh deps` → `bridge` → `apk`。下面是每一步脚本实际做的事，方便手动执行或排错。

### 步骤 2：`deps` —— 系统依赖、Android SDK/NDK、Flutter、Rust、vcpkg

```bash
# 2.1 apt（照抄 CI 的包列表）
sudo apt-get install -y clang cmake curl gcc g++ git libclang-dev llvm-dev \
  libc6-dev libunwind-dev libgtk-3-dev libayatana-appindicator3-dev \
  libasound2-dev libpulse-dev libva-dev libxcb-randr0-dev libxcb-shape0-dev \
  libxcb-xfixes0-dev libxfixes-dev libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev \
  nasm ninja-build pkg-config tree wget unzip zip file python3 openjdk-17-jdk-headless

# 2.2 Android SDK
export ANDROID_HOME=$HOME/rd-build/android-sdk
mkdir -p $ANDROID_HOME/cmdline-tools
curl -fL -o ~/rd-build/cmdline-tools.zip https://dl.google.com/android/repository/commandlinetools-linux-11076708_latest.zip
unzip -q ~/rd-build/cmdline-tools.zip -d ~/rd-build/ct && mv ~/rd-build/ct/cmdline-tools $ANDROID_HOME/cmdline-tools/latest
yes | $ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager --sdk_root=$ANDROID_HOME --licenses
$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager --sdk_root=$ANDROID_HOME \
  "platform-tools" "platforms;android-36" "build-tools;36.0.0"

# 2.3 NDK r28c
curl -fL -o ~/rd-build/ndk.zip https://dl.google.com/android/repository/android-ndk-r28c-linux.zip
unzip -q ~/rd-build/ndk.zip -d ~/rd-build    # 得到 ~/rd-build/android-ndk-r28c
export ANDROID_NDK_HOME=$HOME/rd-build/android-ndk-r28c

# 2.4 Rust 1.75 + targets + cargo-ndk
curl -fL https://static.rust-lang.org/rustup/dist/x86_64-unknown-linux-gnu/rustup-init -o ~/rd-build/rustup-init
chmod +x ~/rd-build/rustup-init && ~/rd-build/rustup-init -y --profile minimal --default-toolchain 1.75.0
rustup target add aarch64-linux-android armv7-linux-androideabi
cargo install cargo-ndk --version 3.1.2 --locked

# 2.5 Flutter 3.24.5 + 补丁
git clone --depth 1 --branch 3.24.5 https://github.com/flutter/flutter.git ~/rd-build/flutter-3.24.5
cd ~/rd-build/flutter-3.24.5
git apply ~/rd-build/rustdesk/.github/patches/flutter_3.24.4_dropdown_menu_enableFilter.diff
export PATH=$HOME/rd-build/flutter-3.24.5/bin:$PATH
flutter --version && flutter precache --android

# 2.6 vcpkg
git clone https://github.com/microsoft/vcpkg.git ~/rd-build/vcpkg
cd ~/rd-build/vcpkg && git checkout 9e593bb18ea69cc5095e012465dcd675a822ed0d && ./bootstrap-vcpkg.sh -disableMetrics
export VCPKG_ROOT=$HOME/rd-build/vcpkg
```

### 步骤 3：`bridge` —— 生成 flutter-rust-bridge 文件（只需一次）

仓库里不带 `src/bridge_generated.rs`、`flutter/lib/generated_bridge*.dart`，必须用 **Flutter 3.22.3 + FRB 1.80.1** 生成（CI 是单独 job，用独立 checkout；本地在同一目录做，生成后要把 pubspec 还原）。

```bash
git clone --depth 1 --branch 3.22.3 https://github.com/flutter/flutter.git ~/rd-build/flutter-3.22.3
cargo install cargo-expand --version 1.0.95 --locked
cargo install flutter_rust_bridge_codegen --version 1.80.1 --features uuid --locked

cd ~/rd-build/rustdesk
sed -i -e 's/extended_text: 14.0.0/extended_text: 13.0.0/g' flutter/pubspec.yaml
git apply .github/patches/flutter_3.22_bridge_pubspec.lock.diff
(cd flutter && PATH=$HOME/rd-build/flutter-3.22.3/bin:$PATH flutter pub get --enforce-lockfile)
~/.cargo/bin/flutter_rust_bridge_codegen \
  --rust-input ./src/flutter_ffi.rs \
  --dart-output ./flutter/lib/generated_bridge.dart \
  --c-output ./flutter/macos/Runner/bridge_generated.h
cp ./flutter/macos/Runner/bridge_generated.h ./flutter/ios/Runner/bridge_generated.h
git checkout -- flutter/pubspec.yaml flutter/pubspec.lock
ls -l src/bridge_generated.rs flutter/lib/generated_bridge.dart flutter/lib/generated_bridge.freezed.dart
```

### 步骤 4：`apk` —— 打补丁、vcpkg 依赖、编译 .so、打包签名

```bash
export ANDROID_HOME=$HOME/rd-build/android-sdk
export ANDROID_NDK_HOME=$HOME/rd-build/android-ndk-r28c
export ANDROID_NDK_ROOT=$ANDROID_NDK_HOME
export VCPKG_ROOT=$HOME/rd-build/vcpkg
export JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64
export PATH=$HOME/rd-build/flutter-3.24.5/bin:$JAVA_HOME/bin:$ANDROID_HOME/platform-tools:$HOME/.cargo/bin:$PATH

cd ~/rd-build/rustdesk
# 4.1 应用补丁（脚本里是幂等的）
git apply --check ~/rd-build/lan-direct-connect.patch && git apply ~/rd-build/lan-direct-connect.patch
git diff --stat

# 4.2 Flutter 依赖（严格按 lockfile）
(cd flutter && flutter pub get --enforce-lockfile)

# 4.3 vcpkg 依赖（最慢的一步，编译 aom/opus/libvpx/libyuv 等）
./flutter/build_android_deps.sh arm64-v8a

# 4.4 编译 Rust 库（等价于 cargo ndk --platform 21 --target aarch64-linux-android build --locked --release --features flutter,hwcodec）
./flutter/ndk_arm64.sh
mkdir -p flutter/android/app/src/main/jniLibs/arm64-v8a
cp target/aarch64-linux-android/release/liblibrustdesk.so flutter/android/app/src/main/jniLibs/arm64-v8a/librustdesk.so
cp $ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/sysroot/usr/lib/aarch64-linux-android/libc++_shared.so \
   flutter/android/app/src/main/jniLibs/arm64-v8a/

# 4.5 签名（自建 keystore，以后重编可覆盖安装；脚本会自动生成并写 key.properties）
$JAVA_HOME/bin/keytool -genkeypair -v -keystore ~/rd-build/rd-lan.keystore -alias rdl \
  -keyalg RSA -keysize 2048 -validity 10000 -storepass rustdesklan -keypass rustdesklan \
  -dname "CN=RustDesk LAN Direct Build, O=Local, C=CN"
cat > flutter/android/key.properties <<EOF
storePassword=rustdesklan
keyPassword=rustdesklan
keyAlias=rdl
storeFile=$HOME/rd-build/rd-lan.keystore
EOF
# 与 CI 相同的 Gradle 内存调整
sed -i "s/org.gradle.jvmargs=-Xmx1024M/org.gradle.jvmargs=-Xmx2g/g" flutter/android/gradle.properties

# 4.6 打 APK
cd flutter
flutter build apk --release --target-platform android-arm64 --split-per-abi
cp build/app/outputs/flutter-apk/app-arm64-v8a-release.apk ~/rd-build/out/rustdesk-1.5.5-arm64-lan-direct.apk
```

产物：`~/rd-build/out/rustdesk-1.5.5-arm64-lan-direct.apk`（约 60–90 MB）。

### 步骤 5：安装到手机

1. 手机上先**卸载官方 RustDesk**（签名不同，不能覆盖安装）。
2. 把 APK 拷到手机安装；或 WSL 里 `adb install -r ~/rd-build/out/rustdesk-1.5.5-arm64-lan-direct.apk`（需要手机开 USB 调试并 `adb connect <手机IP>:5555`，或者用 Windows 侧 `adb`）。
3. 手机连着自己的热点，电脑连手机热点。

### 步骤 6：电脑端确认（只需确认，不改代码）

用户态配置 `%APPDATA%\RustDesk\config\RustDesk2.toml` 里已有：

```toml
direct-server = 'Y'
allow-only-conn-window-open = 'N'
verification-method = 'use-permanent-password'
custom-rendezvous-server = '127.0.0.1'
relay-server = '127.0.0.1'
api-server = 'http://127.0.0.1'
```

需要额外确认的是**服务态**（SYSTEM 跑的那份，普通权限读不到）：管理员 PowerShell 执行

```powershell
& 'D:\RustDesk\rustdesk.exe' --option direct-server 'Y'
& 'D:\RustDesk\rustdesk.exe' --option allow-only-conn-window-open 'N'
& 'D:\RustDesk\rustdesk.exe' --option direct-access-port '21118'
```

再确认防火墙放行 TCP 21118（已有 `RustDesk Service` 入站规则 Allow Any，通常不用动）：

```powershell
Get-NetFirewallRule -DisplayName 'RustDesk Service*' | Select-Object DisplayName, Direction, Action, Enabled
```

`127.0.0.1` 的 `custom-rendezvous-server` 保持不动即可（保证永远不会走公网）。旧方案的 `Sync-RustDeskLan.ps1`、计划任务、Termux 代理都**不需要**，可留可删。

---

## 4. 验证清单

1. 电脑开 RustDesk 窗口（或至少服务在跑，`Get-Service RustDesk`）。
2. 手机开 RustDesk → 进入局域网/发现页 → 出现这台电脑的卡片。
3. 点卡片 → 不再卡在「正在连接 127.0.0.1」→ 直接出现密码输入框。
4. 输入电脑的永久密码 → 进入桌面。
5. 电脑端 `netstat -ano | findstr 21118` 能看到来自手机 IP（`10.21.106.x`）的已建立连接，且手机流量开关关闭时依然可用。
6. 退出再点一次卡片，仍是一步直连（发现列表刷新后 `ip` 字段仍在）。

如果第 3 步失败，先看手机端日志（设置 → 关于/日志，或 `adb logcat | grep -i rustdesk`）里连接目标是不是 `10.x.x.x:21118`：是 → 查电脑端 21118 监听与防火墙；不是 → 补丁没编进去，检查 `git diff --stat` 和是否真的装了新 APK。

---

## 5. 排错

### 5.1 网络/下载

- **WSL 走 Windows 代理**：Windows 里查代理端口（`netsh winhttp show proxy` 或环境变量），WSL 里 `export HTTPS_PROXY=http://<Windows IP>:<端口> HTTP_PROXY=...`（WSL2 默认 NAT 下 Windows IP 是 `/etc/resolv.conf` 的 nameserver；或在 `%USERPROFILE%\.wslconfig` 写 `[wsl2] networkingMode=mirrored` 后直接用 `http://127.0.0.1:<端口>`）。
- **GitHub 克隆不稳**：`git config --global url."https://gh-proxy.com/https://github.com/".insteadOf "https://github.com/"`（之前实测 `gh-proxy.com` 可用；子模块 URL 也会被重写）。
- **crates.io 慢**：`~/.cargo/config.toml` 配 `[source.crates-io] replace-with = 'rsproxy-sparse'` + `[source.rsproxy-sparse] registry = "sparse+https://rsproxy.cn/index/"`。
- **pub.dev 慢**：`export PUB_HOSTED_URL=https://pub.flutter-io.cn FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn`。
- **vcpkg 下载失败**：vcpkg 从 GitHub releases 拉源码包，必须能出网；断了重跑 `./build-android-deps.sh` 即可续。

### 5.2 构建报错

| 现象 | 原因 / 处理 |
|---|---|
| `libs/hbb_common/Cargo.toml` 不存在 / `cargo metadata` 失败 | 子模块没拉：`cd ~/rd-build/rustdesk && git submodule update --init --recursive` |
| `flutter build apk` 报 `generated_bridge.dart` 找不到 | 没跑 `bridge` 步骤，或生成后误删 |
| bridge 生成后 `flutter pub get --enforce-lockfile` 失败 | 生成 bridge 时改过 `pubspec.yaml/lock` 没还原：`git checkout -- flutter/pubspec.yaml flutter/pubspec.lock` |
| `build_android_deps.sh` 报 `ANDROID_NDK_HOME` / `VCPKG_ROOT` 未设置 | 按步骤 4 的 `export` 全部导出（脚本里已处理） |
| `cargo ndk` 找不到 NDK | `ANDROID_NDK_HOME` 要指向 `~/rd-build/android-ndk-r28c`（里面有 `toolchains/`） |
| Gradle 报 `SDK location not found` | 没设 `ANDROID_HOME`，或 `flutter/android/local.properties` 没有 `sdk.dir`（`flutter build` 一般会自动写；也可手动 `echo "sdk.dir=$ANDROID_HOME" > flutter/android/local.properties`） |
| 安装 APK 报 `INSTALL_FAILED_UPDATE_INCOMPATIBLE` / 签名不一致 | 手机还留着官方版：先卸载官方 RustDesk |
| 装完打开闪退 | 多半是 `liblibrustdesk.so` 或 `libc++_shared.so` 没拷进 `jniLibs/arm64-v8a/`，或编的不是 arm64 |
| 卡片点击后还是连 `127.0.0.1` | 装的是旧 APK，或补丁未应用（`git diff --stat` 应显示 3 个文件）；也可能是发现结果里 `ip` 为空（电脑返回的发现包源地址异常，重进发现页刷新） |
| 卡片不出现 | 电脑/手机不在同一网段（手机热点下电脑应拿到 `10.21.106.x`），或电脑防火墙挡了 UDP 21119；RustDesk 窗口开一下再刷新发现页 |

---

## 6. 回滚

- 手机：卸载自编译版，重装官方 RustDesk（或应用商店版）。
- 电脑：本方案没有改电脑端任何文件；如之前装过旧方案的 `RustDesk-LAN-Sync` 计划任务，管理员 PowerShell 执行 `Unregister-ScheduledTask -TaskName 'RustDesk-LAN-Sync' -Confirm:$false` 即可。
- 源码：`cd ~/rd-build/rustdesk && git checkout -- src/ui_interface.rs flutter/lib/models/peer_model.dart flutter/lib/common/widgets/peer_card.dart`。

---

## 7. 和之前交付物的关系

`deliverables/RustDesk-LAN/` 下的 `README.md`、`Sync-RustDeskLan.ps1`、`Install-RustDeskLanTask.ps1`、`phone/` 是「手机 Termux 跑本地转发」方案，已被本方案取代：**现在不需要 Termux、不需要额外 App、不需要 PC 端同步脚本**。保留它们只为回退。

---

## 8. 源码依据（RustDesk 1.5.5）

- `src/ui_interface.rs:867` `get_lan_peers()`：原来只输出 `id/username/hostname/platform`，不含 IP；`src/flutter_ffi.rs:1622` `main_load_lan_peers()` 直接 `serde_json::to_string(&get_lan_peers())`，所以 Rust 侧加字段后 Flutter 的 `Peer.fromJson` 立刻能读到。
- `flutter/lib/models/peer_model.dart:8` `Peer` 字段、`:33` `fromJson`、`:278` `_decodePeers` 用 `Peer.fromJson` 解析 `load_lan_peers` 事件。
- `flutter/lib/common/widgets/peer_card.dart:1575` `connectInPeerTab()` 是所有连接/文件/终端/摄像头菜单的唯一出口；`:70/:76` 卡片点击和 `:555` `BasePeerCard` 最终都调它。
- `src/client.rs:440` `if hbb_common::is_ip_str(peer) { connect_tcp_local(check_port(peer, RELAY_PORT + 1), ...) }`，`RELAY_PORT + 1 = 21118`；`src/ui_interface.rs:1680` `handle_relay_id()` 对不含 `\r`/`/r` 的字符串原样返回，所以 `IP:21118` 会原样进入直连分支。
- `flutter/lib/common.dart:2602` `connect()` 对移动端只是把 id 交给 `RemotePage`，和手动输入 IP 完全同路。
- CI：`.github/workflows/flutter-build.yml:1513` `build-rustdesk-android`、`.github/workflows/bridge.yml:120` bridge 生成命令。
