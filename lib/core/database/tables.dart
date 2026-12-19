import 'package:drift/drift.dart';

import '../../cloud_providers/cloud_models.dart';

/// Persists [CloudProviderType] as its stable [CloudProviderType.storageKey].
class CloudProviderTypeConverter
    extends TypeConverter<CloudProviderType, String> {
  /// Creates a [CloudProviderTypeConverter].
  const CloudProviderTypeConverter();

  @override
  CloudProviderType fromSql(String fromDb) =>
      CloudProviderType.fromStorageKey(fromDb);

  @override
  String toSql(CloudProviderType value) => value.storageKey;
}

/// Connected cloud storage accounts (metadata only, never OAuth secrets).
class CloudAccounts extends Table {
  IntColumn get id => integer().autoIncrement()();

  TextColumn get cloudType => text().map(const CloudProviderTypeConverter())();

  TextColumn get accountEmail => text()();

  TextColumn get displayName => text().nullable()();

  TextColumn get rootFolderId => text().nullable()();

  BoolColumn get isActive => boolean().withDefault(const Constant(true))();

  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();

  @override
  List<Set<Column<Object>>> get uniqueKeys => <Set<Column<Object>>>[
    <Column<Object>>{cloudType, accountEmail},
  ];
}

/// Lightweight audio track metadata indexed from connected cloud folders.
///
/// Never stores full audio binaries or local file paths.
class Tracks extends Table {
  IntColumn get id => integer().autoIncrement()();

  IntColumn get cloudAccountId =>
      integer().references(CloudAccounts, #id, onDelete: KeyAction.cascade)();

  TextColumn get cloudType => text().map(const CloudProviderTypeConverter())();

  TextColumn get remoteFileId => text()();

  TextColumn get title => text()();

  TextColumn get artist => text().nullable()();

  TextColumn get album => text().nullable()();

  IntColumn get durationMs => integer().nullable()();

  TextColumn get mimeType => text().nullable()();

  IntColumn get fileSizeBytes => integer().nullable()();

  BoolColumn get isFavorite => boolean().withDefault(const Constant(false))();

  IntColumn get playCount => integer().withDefault(const Constant(0))();

  DateTimeColumn get lastPlayedAt => dateTime().nullable()();

  BoolColumn get hasCustomTitle =>
      boolean().withDefault(const Constant(false))();

  TextColumn get sourceType => text().withDefault(const Constant('cloud'))();

  TextColumn get sourceProvider => text().nullable()();

  TextColumn get sourceUrl => text().nullable()();

  TextColumn get artworkUrl => text().nullable()();

  BoolColumn get inLibrary => boolean().withDefault(const Constant(true))();

  DateTimeColumn get snoozedUntil => dateTime().nullable()();

  BoolColumn get excludedFromTaste =>
      boolean().withDefault(const Constant(false))();

  IntColumn get lyricsOffsetMs => integer().withDefault(const Constant(0))();

  TextColumn get translatedLyricsCacheJson => text().nullable()();

  DateTimeColumn get addedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  List<Set<Column<Object>>> get uniqueKeys => <Set<Column<Object>>>[
    <Column<Object>>{cloudAccountId, remoteFileId},
  ];
}

/// User-created playlists referencing metadata tracks.
class Playlists extends Table {
  IntColumn get id => integer().autoIncrement()();

  TextColumn get name => text()();

  TextColumn get description => text().nullable()();

  BoolColumn get isPinned => boolean().withDefault(const Constant(false))();

  DateTimeColumn get pinnedAt => dateTime().nullable()();

  TextColumn get customCoverPath => text().nullable()();

  TextColumn get sortMode => text().withDefault(const Constant('custom'))();

  BoolColumn get sortMostPlayed =>
      boolean().withDefault(const Constant(false))();

  TextColumn get lastPlayedTrackId => text().nullable()();

  IntColumn get lastPlayedPositionMs => integer().nullable()();

  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();

  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

/// Ordered many-to-many join table linking [Playlists] and [Tracks].
class PlaylistTracks extends Table {
  IntColumn get id => integer().autoIncrement()();

  IntColumn get playlistId =>
      integer().references(Playlists, #id, onDelete: KeyAction.cascade)();

  IntColumn get trackId =>
      integer().references(Tracks, #id, onDelete: KeyAction.cascade)();

  IntColumn get sortOrder => integer().withDefault(const Constant(0))();

  DateTimeColumn get addedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  List<Set<Column<Object>>> get uniqueKeys => <Set<Column<Object>>>[
    <Column<Object>>{playlistId, trackId},
  ];
}

/// Persisted exact-second playback state for instant queue + position resume.
class PlaybackStates extends Table {
  IntColumn get id => integer().autoIncrement()();

  IntColumn get cloudAccountId => integer().nullable()();

  TextColumn get queueJson => text().withDefault(const Constant('[]'))();

  IntColumn get currentIndex => integer().withDefault(const Constant(-1))();

  IntColumn get positionMs => integer().withDefault(const Constant(0))();

  BoolColumn get shuffleEnabled =>
      boolean().withDefault(const Constant(false))();

  TextColumn get repeatMode => text().withDefault(const Constant('off'))();

  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

/// Lightweight persisted search history & recently clicked songs/artists.
@DataClassName('RecentSearchRecord')
class RecentSearches extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// Unique key (`q:<lowercase query>` or `t:<provider>:<remoteId>`).
  TextColumn get entryKey => text().unique()();

  /// `'query'` or `'track'`.
  TextColumn get entryType => text().withDefault(const Constant('query'))();

  TextColumn get title => text()();

  TextColumn get subtitle => text().nullable()();

  TextColumn get artworkUrl => text().nullable()();

  TextColumn get trackPayloadJson => text().nullable()();

  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

/// Tracks hidden inside a specific playlist (skipped without deleting).
class PlaylistHiddenTracks extends Table {
  IntColumn get playlistId =>
      integer().references(Playlists, #id, onDelete: KeyAction.cascade)();

  IntColumn get trackId =>
      integer().references(Tracks, #id, onDelete: KeyAction.cascade)();

  DateTimeColumn get hiddenAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column<Object>> get primaryKey => <Column<Object>>{playlistId, trackId};
}

/// 100% local listening log for Weekly/Monthly Flute Wrapped insights.
class ListeningEvents extends Table {
  IntColumn get id => integer().autoIncrement()();

  IntColumn get trackId => integer().nullable().references(
    Tracks,
    #id,
    onDelete: KeyAction.setNull,
  )();

  TextColumn get title => text()();

  TextColumn get artist => text().nullable()();

  IntColumn get listenedMs => integer().withDefault(const Constant(0))();

  DateTimeColumn get playedAt => dateTime().withDefault(currentDateAndTime)();
}

/// Multiple independent saved playback queues with independent position/shuffle.
class SavedQueues extends Table {
  IntColumn get id => integer().autoIncrement()();

  TextColumn get name => text()();

  TextColumn get queuePayloadJson => text().withDefault(const Constant('[]'))();

  IntColumn get currentIndex => integer().withDefault(const Constant(0))();

  IntColumn get positionMs => integer().withDefault(const Constant(0))();

  BoolColumn get shuffleEnabled =>
      boolean().withDefault(const Constant(false))();

  TextColumn get repeatMode => text().withDefault(const Constant('off'))();

  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}
