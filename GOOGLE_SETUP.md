# Google Cloud & OAuth Setup Guide (`Flute`)

This guide configures Google Sign-In and Google Drive API (`drive.file` scope only) for **Flute** (`com.flute.app`) on Windows.

---

## 1. Prerequisites & Android SDK Setup
- Android package ID: `com.flute.app`
- Android SDK targets: `minSdk 24` (`google_sign_in_android`, `flutter_secure_storage`) and `compileSdk 35` (`just_audio`, `audio_service`).
- Required OAuth scope: **`https://www.googleapis.com/auth/drive.file`** (narrow per-app folder isolation—never request `drive` or `drive.readonly`).
- **Android Build Prerequisites (for physical devices / APKs)**:
  1. Ensure **Android SDK Command-line Tools (`cmdline-tools`)** and Android SDK Platform 35 are installed via Android Studio **SDK Manager → SDK Tools**.
  2. Accept Android SDK licenses before building:
     ```powershell
     flutter doctor --android-licenses
     flutter doctor
     ```
  3. Run `flutter build apk --debug` (requires Gradle & Android SDK licenses).

---

## 2. Get Your Android Debug SHA-1 Fingerprint (Windows)

Run **either** command below on Windows to print your debug keystore SHA-1:

### Option A — PowerShell (`keytool`)
```powershell
keytool -list -v -keystore "$env:USERPROFILE\.android\debug.keystore" -alias androiddebugkey -storepass android -keypass android | Select-String "SHA1"
```

### Option B — Command Prompt (`cmd.exe`)
```bat
keytool -list -v -keystore "%USERPROFILE%\.android\debug.keystore" -alias androiddebugkey -storepass android -keypass android
```

### Option C — Gradle Signing Report (inside `D:\Projects\Flute\android`)
```powershell
cd D:\Projects\Flute\android
.\gradlew.bat signingReport
```

> **Note:** If `debug.keystore` does not exist yet, run `flutter build apk --debug` once or open/run the Android project so Android SDK generates `~/.android/debug.keystore`.

Copy the `SHA1:` value (format: `AA:BB:CC:...`).

---

## 3. Enable Google Drive API
1. Open [Google Cloud Console](https://console.cloud.google.com/).
2. Create or select a project (e.g., **Flute**).
3. Go to **APIs & Services → Library**.
4. Search for **Google Drive API** and click **Enable**.

---

## 4. Configure OAuth Consent Screen (`drive.file` Only)
1. Go to **Google Auth Platform → Branding / Audience** (or **APIs & Services → OAuth consent screen**).
2. Choose **External** (for personal/testing Gmail accounts) and fill in:
   - App name: `Flute`
   - User support email & developer contact email
3. Under **Data Access / Scopes**, add **only**:
   - `https://www.googleapis.com/auth/drive.file`
   *(See, edit, create, and delete only the specific Google Drive files you use with this app.)*
4. Under **Audience / Test users**, add your Gmail address(es) while the app is in **Testing** mode.

---

## 5. Create OAuth 2.0 Client IDs

### Android OAuth Client (Required for Android)
1. Go to **APIs & Services → Credentials → Create Credentials → OAuth client ID**.
2. Application type: **Android**.
3. Name: `Flute Android Debug`.
4. Package name: `com.flute.app`.
5. SHA-1 certificate fingerprint: paste the `SHA1` from Step 2.
6. Click **Create** (no `google-services.json` is required for `google_sign_in` with Android OAuth client IDs, though you may optionally configure a Web client ID as `serverClientId` if your flow needs server auth).

### iOS OAuth Client (When building for iOS)
1. Create an **iOS** OAuth client ID with Bundle ID `com.flute.app`.
2. Add the reversed client ID URL scheme (`CFBundleURLTypes`) and `GIDClientID` to `ios/Runner/Info.plist`.

---

## 6. Verify Isolation Behavior
Once signed in:
- Flute creates or locates a single folder named **`Flute Music`** tagged with `appProperties: { "flute_root": "true" }`.
- Only audio files inside that folder can be listed, uploaded, deleted, or streamed.
