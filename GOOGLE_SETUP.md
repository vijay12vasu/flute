# Google Sign-In & Drive Setup (`Flute`)

Instructions for configuring Google Sign-In and the Google Drive API (`drive.file` scope) for `com.flute.app`.

## Prerequisites
- Android package ID: `com.flute.app`
- Android SDK: `minSdk 24`, `compileSdk 35`
- Scope: `https://www.googleapis.com/auth/drive.file` (per-app access limited to the `Flute Music` folder created by Flute; never request `drive` or `drive.readonly`)
- Ensure Android SDK Platform 35 and `cmdline-tools` are installed and licenses are accepted (`flutter doctor --android-licenses`)

## 1. Debug Keystore SHA-1
PowerShell:
```powershell
keytool -list -v -keystore "$env:USERPROFILE\.android\debug.keystore" -alias androiddebugkey -storepass android -keypass android | Select-String "SHA1"
```

Or via Gradle inside `android/`:
```powershell
cd android
.\gradlew.bat signingReport
```

If `~/.android/debug.keystore` does not exist yet, run `flutter build apk --debug` once to generate it.

## 2. Google Cloud Console Setup
1. Open [Google Cloud Console](https://console.cloud.google.com/) and create or select a project.
2. Enable **Google Drive API** under **APIs & Services → Library**.
3. Configure the **OAuth consent screen**:
   - User type: **External** (add your test Gmail addresses under **Test users** while in Testing mode).
   - App name: `Flute`.
   - Scope: `https://www.googleapis.com/auth/drive.file`.
4. Under **APIs & Services → Credentials → Create Credentials → OAuth client ID**:
   - **Android**: Package name `com.flute.app`, paste the SHA-1 from Step 1 (no `google-services.json` is needed for `google_sign_in`).
   - **iOS** (optional): Bundle ID `com.flute.app`, then configure `CFBundleURLTypes` and `GIDClientID` in `ios/Runner/Info.plist`.

## 3. Folder Scope Check
After signing in, Flute creates or finds a single folder named `Flute Music` tagged with `appProperties: { "flute_root": "true" }`. All synced playlists and tracks stay restricted to that folder.
