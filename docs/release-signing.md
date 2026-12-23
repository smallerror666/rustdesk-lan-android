# 可选：改用固定 release keystore 签名

当前 APK 用 Android debug 证书签名：手机安装时会被标记为“调试签名/未知来源”，且**每次重编签名都不同，必须卸载旧版才能装新版**。改用自建 release keystore 可以：

- 去掉“debug 签名”这一项（ColorOS 对侧载应用的风险提示仍可能出现，无法保证消失）；
- 用同一把 key 重编后可以直接覆盖安装，保留手机上的设置和收藏；
- 避免公开的 AOSP debug 私钥（任何人都能用它签同名包）。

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
