# Build & Release Signing Guide

This project builds **Android-only** APKs (`com.bulksms.app`, `minSdk 23`, `targetSdk 35`, `compileSdk 35`) using Flutter **3.32.8** (pinned via FVM) and Java **17** in CI.

---

## 1. Generate an Android Release Keystore

Run `keytool` (included with JDK 17+) **outside** this repository (or in a gitignored path) and **never** commit `.jks` / `.keystore` / `key.properties` files to Git:

```bash
keytool -genkeypair -v \
  -keystore upload-keystore.jks \
  -storetype PKCS12 \
  -keyalg RSA \
  -keysize 2048 \
  -validity 10000 \
  -alias bulksms
```

Keep the keystore file and both passwords (`storepass` and `keypass`) backed up safely outside the repo.

---

## 2. Base64-Encode the Keystore

**Linux:**
```bash
base64 -w 0 upload-keystore.jks
```

**macOS:**
```bash
base64 -i upload-keystore.jks | tr -d '\n'
```

Copy the single-line Base64 output without extra spaces or newlines.

---

## 3. Add GitHub Actions Repository Secrets

In your GitHub repository:

1. Open **Settings → Secrets and variables → Actions**.
2. Click **New repository secret** and add all four secrets:

| Secret Name | Value |
| :--- | :--- |
| `KEYSTORE_BASE64` | Single-line Base64 output from step 2 |
| `KEYSTORE_PASSWORD` | Keystore password entered when running `keytool` |
| `KEY_ALIAS` | Key alias (e.g. `bulksms`) |
| `KEY_PASSWORD` | Key password for that alias (same as keystore password for PKCS12) |

> **Important:**
> - Pushes to `develop` or `main` (and `v*` release tags) **fail** if any of the four secrets is missing.
> - Feature/chore branches and PRs fall back to debug signing when no secrets are configured so CI checks still produce verifiable APKs.

---

## 4. Which APK Should You Install?

Each CI/Release run produces three APKs and a `SHA256SUMS.txt` file:

| APK Artifact | CPU Architecture | Which Phone Should Use It |
| :--- | :--- | :--- |
| `*-armeabi-v7a-*.apk` | **32-bit ARM** (`armeabi-v7a`) | Older or entry-level 32-bit Android phones (including older Android 6.0 devices) |
| `*-arm64-v8a-*.apk` | **64-bit ARM** (`arm64-v8a`) | Most modern Android phones (smaller download size) |
| `*-universal-*.apk` | **Both 32-bit & 64-bit ARM** | Works on any supported ARM phone if you are unsure of the device CPU |

To verify checksums before installing:

```bash
sha256sum -c SHA256SUMS.txt
```

---

## 5. Switching Between Universal and Split Builds (and Debug vs Release Signing)

- **Switching between `universal` and split (`armeabi-v7a` / `arm64-v8a`) APKs** may fail to install as an in-place update on Android and require **uninstalling the existing app first**.
- **Switching between a debug-signed CI APK and a release-signed APK** always requires **uninstalling the existing app first**, because Android rejects updates signed with a different certificate.
- Uninstalling clears the app's local SQLite database.

---

## 6. Local Build Commands

All local Flutter/Dart commands should use FVM:

```bash
fvm flutter pub get
fvm dart format --set-exit-if-changed .
fvm flutter analyze
fvm flutter test
```

For local release-signed builds, create `android/key.properties` (gitignored):

```properties
storePassword=YOUR_KEYSTORE_PASSWORD
keyPassword=YOUR_KEY_PASSWORD
keyAlias=bulksms
storeFile=/absolute/path/to/upload-keystore.jks
```

Then build split and universal APKs:

```bash
fvm flutter build apk --release --split-per-abi --target-platform android-arm,android-arm64
fvm flutter build apk --release --target-platform android-arm,android-arm64
```

---

## 7. Replacing and Regenerating App Launcher Icons

1. Replace `assets/icon/logo.png` with a **square PNG image (`>= 512x512`)**.
2. Adjust `flutter_launcher_icons` settings in `pubspec.yaml` if needed (Android-only, `min_sdk_android: 23`, `adaptive_icon_background: "#FFFFFF"`, and `adaptive_icon_foreground_inset: 23` to keep the logo inside the Android 8+ adaptive safe zone across circle/squircle masks).
3. Regenerate the legacy (`mipmap-*`) and adaptive (`mipmap-anydpi-v26` + `drawable-*`) icon resources:

```bash
fvm flutter pub get
fvm dart run flutter_launcher_icons
```

4. Keep `android/app/src/main/res/drawable/ic_stat_sms.xml` as the monochrome white-on-transparent foreground notification small icon (do **not** switch `SmsForegroundService` back to `@mipmap/ic_launcher`).
5. Commit `assets/icon/logo.png`, `pubspec.yaml`, `pubspec.lock`, and all generated files under `android/app/src/main/res/` so CI builds without an extra generation step.
