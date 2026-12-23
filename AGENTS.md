# Flute — Permanent Engineering & Architecture Rules

All contributors and AI agents working on **Flute** (`com.flute.app`) MUST obey these permanent project rules across every task and phase.

---

## 1. Central Branding
- Store the app name (`"Flute"`), cloud root folder name (`"Flute Music"`), package ID (`"com.flute.app"`), and cloud root folder marker keys in a single configuration file: `lib/core/config/app_config.dart` (`AppConfig`).
- Never hardcode `"Flute"` or `"Flute Music"` in UI widgets, cloud provider implementations, database setup, or feature modules—always reference `AppConfig` so renaming later takes seconds.

---

## 2. Dual Storage Policy (Cloud Mode vs. Guest Mode)
- **Cloud Mode (Google Sign-In):** Strictly **never** download, persist, or cache full MP3 or audio files onto the device filesystem (no saving audio bytes via `dart:io`, `path_provider` cache/documents directories, or offline audio caching). Flute streams 100% online; uploaded MP3s and `playlists.json` live strictly inside the isolated `Flute Music` folder (`flute_root=true`, `drive.file`).
- **Guest Mode (No Login / Device Mode):** Stores user-picked internal device audio file references (`sourceType = 'local'`), pasted URLs, and local Drift playlists/metadata (`flute_backup.json`) on-device with zero cloud dependency.
- Only lightweight text/numeric metadata (`title`, `artist`, `album`, `durationMs`, `cloudType`, `remoteFileId`, `mimeType`, `fileSizeBytes`, playlists, and exact playback resume position) is stored locally in SQLite via Drift (`lib/core/database/`).

---

## 3. Multi-Cloud Modular Architecture
- Strictly isolate all cloud-specific code (SDKs, OAuth flows, REST clients, HTTP headers, folder discovery) inside `lib/cloud_providers/<provider>/` behind the abstract `CloudStorageProvider` interface in `lib/cloud_providers/cloud_storage_provider.dart`.
- **Forbidden imports**: UI (`lib/features/`), database (`lib/core/database/`), playlists, and audio player (`lib/audio/`) MUST NEVER import or talk directly to `google_drive`, `google_sign_in`, `googleapis`, or any concrete provider implementation.
- This strict boundary guarantees Dropbox, OneDrive, or additional providers can be added in V2 without touching the audio player, database, or UI layers.

---

## 4. Strict Folder Isolation (Google Drive V1)
- Request and use **ONLY** the Google Drive `drive.file` OAuth scope (`https://www.googleapis.com/auth/drive.file`). Never request `drive.readonly` or full `drive` access.
- On setup, locate or create exactly one dedicated folder named `AppConfig.cloudFolderName` (`"Flute Music"`) tagged with the appProperty:
  ```json
  { "flute_root": "true" }
  ```
- Strictly block listing, uploading, modifying, or streaming any file outside that exact `flute_root=true` folder. Every query and file operation must verify parent folder containment.

---

## 5. Unique Visual Theme ("Aurora Glass")
- Do **NOT** copy Spotify's flat black-and-green aesthetic.
- Consistently use Flute's **Aurora Glass** design system defined in `lib/core/theme/`:
  - **Midnight Ink Background**: `#080B12`
  - **Frosted Glass Surfaces**: `#131926` (paired with subtle translucency/blur and crisp hairline borders)
  - **Primary Accent (Electric Mint-Cyan)**: `#2CF6B3`
  - **Secondary Accent (Aurora Violet)**: `#7C5CFF`
  - **Typography (Crisp Light)**: `#F4F7FB`
  - **Ambient Gradients**: Smooth, atmospheric Aurora gradients blending Midnight Ink with subtle Violet and Mint-Cyan highlights.

---

## Code Standards
- Maintain strict null-safety and strong typing everywhere (`dynamic` avoided unless interfacing with untyped external JSON boundaries).
- Keep feature modules organized under `lib/features/` (`onboarding`, `home`, `search`, `playlists`, `player`, `settings` — following the 3-tab `Home`, `Search`, `Playlists` shell without MP3 upload UI), core utilities under `lib/core/`, cloud abstractions under `lib/cloud_providers/`, and playback logic under `lib/audio/`.
