# 可选：改用固定 release keystore 签名

当前 APK 用 Android debug 证书签名：手机安装时会被标记为“调试签名/未知来源”，且**每次重编签名都不同，必须卸载旧版才能装新版**。改用自建 release keystore 可以：

- 去掉“debug 签名”这一项（ColorOS 对侧载应用的风险提示仍可能出现，无法保证消失）；
- 用同一把 key 重编后可以直接覆盖安装，保留手机上的设置和收藏；
- 避免公开的 AOSP debug 私钥（任何人都能用它签同名包）。

## 0. 背景：为什么官方版不明显报“高风险”，自编译版报（2026-12 实测对比）

对比对象：官方 `rustdesk-1.5.5-aarch64-signed.apk` 与本仓库 `out/rustdesk-1.5.5-arm64-lan-direct.apk`。

| 项目 | 官方 1.5.5 | 自编译 APK |
|---|---|---|
| 签名证书 DN | `CN=zhou huabing, OU=IT, O=carriez, L=singapore, ST=singapore, C=sg` | `C=US, O=Android, CN=Android Debug` |
| 证书 SHA-256 | `e92d44ba9b65003c7340683b0a9234f617c1b23a1dd90e89f7d04170b72bfc86` | `9b0e707e0d1f07f222c57b9e51662d3faa896e5a70e357cde8c8b1b3b659df3f`（每次 CI 重编都会变） |
| 签名方案 | v1 + v2 + v3 | v1 + v2（无 v3） |
| `AndroidManifest.xml` | 15040 字节，SHA-256 `0835fd60…` | **逐字节相同**（包名 `com.carriez.flutter_hbb`、versionCode 2073、targetSdk 36、权限/服务完全一致，无 `debuggable`） |
| `resources.arsc`、`libflutter.so` | — | **哈希完全相同** |
| `libapp.so` / `librustdesk.so` | 官方构建产物 | 大小接近/相同，内容因 LAN 补丁不同；均无 debug 段 |
| `libc++_shared.so` | 1,794,776 字节，已 strip（无 `.debug_*`） | 9,236,352 字节，**未 strip**（含 `.debug_abbrev/.debug_info/.debug_line/...`） |

结论：两个包的权限、组件、功能声明**没有任何差别**，ColorOS 能用来区分“官方 RustDesk”和“自编译版”的关键只有**签名身份 + 样本信誉**：

1. ColorOS 安装器/手机管家在安装侧载 APK 时会做云端校验（公开抓包：向 `classify-app-cn.allawntech.com` 查包名分类，向 `virusinfo-cloudscan-cn.heytapmobi.com` 上传 APK 特征做云查杀，`com.oplus.appdetail` / `com.coloros.phonemanager` 参与）。ColorOS 白皮书也说明默认拦截未经安全检测的第三方来源应用，并使用本地+云端病毒查杀引擎。
2. 官方包的包名 `com.carriez.flutter_hbb` 与证书 `e92d44…` 对应 RustDesk 官方已发布版本（官方 CI 用 `ANDROID_SIGNING_KEY` 等 Secrets 做 release 签名，并带 v1/v2/v3），云端有信誉/登记，所以不会按“重打包”处理。
3. 自编译版使用**与官方相同的包名**，却用**公开的 AOSP debug 证书**签名，且是新哈希、无任何云端记录——这正好命中“官方应用被二次打包/仿冒”的典型特征；再叠加 RustDesk 自带的无障碍、录屏、录音、悬浮窗等远程控制能力，容易被判定为“高风险”。
4. 注意：官方版并非在 ColorOS 上绝对无提示。侧载官方 GitHub 包仍可能遇到“未经 OPPO 安全审核 / 未备案风险”；F-Droid 分发的 RustDesk 1.4.4 也被 OPPO 手机管家报过 `FileRepPup [PUP]`（rustdesk#13810），部分 OPPO 用户还收到过反诈提示——远程控制类应用本身风险模型就偏高。

### 改成固定 release keystore 能解决什么、不能保证什么

- **会改变**：不再是 `CN=Android Debug`；改为自建证书 + v1/v2/v3；每次重编证书稳定；去掉“公开 debug 私钥签同名包”这一最显眼的特征。如果之前的“高风险”主要由 debug 证书/未知证书触发，很可能随之消失或降级。
- **不保证**：新证书不是 RustDesk 官方证书，包名仍是 `com.carriez.flutter_hbb`；云端仍可能按“包名与官方一致但签名不一致 + 新样本”深度扫描；无障碍/录屏等能力不变，“未经安全审核/未备案”等较轻提示仍可能存在。
- **可顺带做的最小改动**：在 `Assemble JNI libs` 后对 `libc++_shared.so` 执行 NDK 的 `llvm-strip --strip-unneeded`（去掉 7MB 调试段，使其与官方打包形态一致）；不改任何代码逻辑。
- **最小验证办法（不必先花 27 分钟重编）**：用新生成的 release keystore 对现有 APK 本地重签（`zipalign` + `apksigner sign --ks ... --v1-signing-enabled true --v2-signing-enabled true --v3-signing-enabled true`，重签前删掉旧 `META-INF/CERT.*`），卸载手机上的 debug 签名版后安装，观察“高风险”是否消失——这一步只改变签名，能把签名因素单独隔离出来。若仍报，说明云端还按“非官方证书 + 同名包名/能力”打分，此时继续重编也不会有本质变化。

## 1. 生成 keystore（只做一次，务必备份）

在任意装有 JDK 的机器（或 WSL Ubuntu 里 `openjdk-17-jdk-headless`）执行：

```bash
keytool -genkeypair -v \
  -keystore rustdesk-lan-release.jks -alias rustdesklan \
  -keyalg RSA -keysize 2048 -validity 10000 \
  -dname "CN=RustDesk LAN Direct Build, O=Personal, C=CN"
```

按提示设置 keystore 密码（≥ 6 位）和 key 密码（可相同）。**`rustdesk-lan-release.jks` 和密码要离线备份**：丢了以后新包无法覆盖安装，只能卸载重装。

## 2. 写入 GitHub Secrets

仓库 **Settings → Secrets and variables → Actions → New repository secret**，添加：

| Secret | 内容 |
|---|---|
| `ANDROID_KEYSTORE_BASE64` | `base64 -w0 rustdesk-lan-release.jks` 的输出（PowerShell：`[Convert]::ToBase64String([IO.File]::ReadAllBytes("rustdesk-lan-release.jks"))`） |
| `ANDROID_KEYSTORE_PASSWORD` | keystore 密码 |
| `ANDROID_KEY_ALIAS` | `rustdesklan` |
| `ANDROID_KEY_PASSWORD` | key 密码 |

## 3. 改工作流 `Build APK` 步骤

RustDesk 的 `flutter/android/app/build.gradle` 原生支持读取 `flutter/android/key.properties`（`rootProject.file('key.properties')`）。把工作流里的：

```yaml
      - name: Build APK (release build, debug signing)
        working-directory: rd/flutter
        env:
          JAVA_HOME: /usr/lib/jvm/java-17-openjdk-amd64
        run: |
          export PATH="$JAVA_HOME/bin:$PATH"
          sed -i "s/org.gradle.jvmargs=-Xmx1024M/org.gradle.jvmargs=-Xmx2g/g" android/gradle.properties
          sed -i "s/signingConfigs.release/signingConfigs.debug/g" android/app/build.gradle
          flutter build apk --release --target-platform android-arm64 --split-per-abi
```

替换成（用 Secrets 写 `key.properties`，不再把 `signingConfigs.release` 改成 debug）：

```yaml
      - name: Build APK (release build, release signing)
        working-directory: rd/flutter
        env:
          JAVA_HOME: /usr/lib/jvm/java-17-openjdk-amd64
          KEYSTORE_BASE64: ${{ secrets.ANDROID_KEYSTORE_BASE64 }}
          KEYSTORE_PASSWORD: ${{ secrets.ANDROID_KEYSTORE_PASSWORD }}
          KEY_ALIAS: ${{ secrets.ANDROID_KEY_ALIAS }}
          KEY_PASSWORD: ${{ secrets.ANDROID_KEY_PASSWORD }}
        run: |
          export PATH="$JAVA_HOME/bin:$PATH"
          test -n "$KEYSTORE_BASE64" || { echo "missing ANDROID_KEYSTORE_BASE64 secret"; exit 1; }
          echo "$KEYSTORE_BASE64" | base64 -d > "$RUNNER_TEMP/release.jks"
          cat > android/key.properties <<EOF
          storeFile=$RUNNER_TEMP/release.jks
          storePassword=$KEYSTORE_PASSWORD
          keyAlias=$KEY_ALIAS
          keyPassword=$KEY_PASSWORD
          EOF
          sed -i "s/org.gradle.jvmargs=-Xmx1024M/org.gradle.jvmargs=-Xmx2g/g" android/gradle.properties
          flutter build apk --release --target-platform android-arm64 --split-per-abi
```

同时把 Release 说明里的 “Signed with the Android debug key, so uninstall the official RustDesk first.” 改成 release 签名说明。

## 4. 安装与校验

- 首次从 debug 签名版切到 release 签名版，仍需先卸载旧版（签名不同）。
- 之后同一 keystore 重编的 APK 可直接覆盖安装。
- 校验签名：

```bash
keytool -printcert -jarfile rustdesk-1.5.5-arm64-lan-direct.apk
# 或用 Android build-tools：
apksigner verify --print-certs rustdesk-1.5.5-arm64-lan-direct.apk
```

- 本地 WSL 构建脚本 `docs/android-build/build-android.sh` 已默认生成并写入 `key.properties`，其 `KEY_PASS="rustdesklan"` 等默认值仅适合本地测试，不要直接用于公开仓库。
