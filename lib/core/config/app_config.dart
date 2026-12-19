/// Central branding and application-wide configuration for Flute.
///
/// Keeping branding and cloud root identifiers here guarantees renaming
/// or rebranding requires editing only this file.
abstract final class AppConfig {
  /// User-facing application name.
  static const String appName = 'Flute';

  /// Short tagline shown during onboarding and foundation surfaces.
  static const String appTagline = 'High-craft streaming. Zero clutter.';

  /// Dedicated folder name created inside each connected cloud drive.
  static const String cloudFolderName = 'Flute Music';

  /// Android application ID and iOS bundle identifier.
  static const String packageId = 'com.flute.app';

  /// Cloud metadata property key used to mark the isolated root folder.
  static const String rootFolderAppPropertyKey = 'flute_root';

  /// Cloud metadata property value paired with [rootFolderAppPropertyKey].
  static const String rootFolderAppPropertyValue = 'true';

  /// Local SQLite database filename for lightweight metadata only.
  static const String databaseName = 'flute_metadata.sqlite';

  /// Cloud metadata backup filename stored strictly inside [cloudFolderName].
  static const String playlistsBackupFileName = 'playlists.json';

  /// Exported Guest Mode backup filename (`flute_backup.json`).
  static const String guestBackupFileName = 'flute_backup.json';

  /// Internal identifier stored on the active Guest Mode account row.
  static const String guestAccountEmail = 'guest@device.flute';
}
