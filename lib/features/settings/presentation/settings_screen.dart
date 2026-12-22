import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/flute_icons.dart';

import '../../../audio/floating_island_bridge.dart';
import '../../../cloud_providers/cloud_models.dart';
import '../../../core/config/app_config.dart';
import '../../../core/database/app_database.dart';
import '../../../core/database/playlist_repository.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/theme/aurora_colors.dart';
import '../../../core/widgets/aurora_glass.dart';
import '../../../core/widgets/top_floating_pill.dart';
import '../../../stream_links/stream_link_models.dart';
import '../../library/presentation/library_providers.dart';
import '../../onboarding/presentation/auth_session_provider.dart';

/// Fetches the connected cloud provider's storage quota.
final cloudStorageQuotaProvider =
    FutureProvider.family<CloudStorageQuota, CloudProviderType>((
      Ref ref,
      CloudProviderType type,
    ) {
      return ref.watch(libraryRepositoryProvider).getStorageQuota(type);
    });

/// Settings screen accessible from the top-right account avatar button.
///
/// Supports both **Cloud Mode** (Google Drive quota, sync, backup, account
/// switch) and **Guest Mode** (`Upgrade to Google Cloud`, 1-tap
/// `flute_backup.json` export & restore, and exit Guest Mode).
class SettingsScreen extends ConsumerWidget {
  /// Creates a [SettingsScreen].
  const SettingsScreen({
    super.key,
    required this.account,
    this.embeddedInShell = false,
  });

  final CloudAccount account;
  final bool embeddedInShell;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool isCloudMode = account.cloudType.isCloud;
    final AsyncValue<CloudStorageQuota> quotaAsync = isCloudMode
        ? ref.watch(cloudStorageQuotaProvider(account.cloudType))
        : const AsyncData<CloudStorageQuota>(
            CloudStorageQuota(usedBytes: 0, limitBytes: null),
          );
    final AudioQualityMode currentQuality = ref.watch(audioQualityModeProvider);
    final PlaybackPreferences prefs = ref.watch(playbackPreferencesProvider);
    final ThemeSurfaceMode surfaceMode = ref.watch(themeSurfaceModeProvider);
    final FloatingIslandState islandState = ref.watch(
      floatingIslandControllerProvider,
    );
    final List<Track> allTracks =
        ref.watch(allAccountTracksProvider(account.id)).value ??
        const <Track>[];
    final List<Track> snoozedTracks = allTracks
        .where(
          (Track t) =>
              t.snoozedUntil != null &&
              t.snoozedUntil!.isAfter(DateTime.now().toUtc()),
        )
        .toList(growable: false);

    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: AuroraScaffoldBackground(
        child: SafeArea(
          child: Column(
            children: <Widget>[
              AppBar(
                automaticallyImplyLeading: !embeddedInShell,
                title: const Text('Account & Settings'),
              ),
              Expanded(
                child: ListView(
                  padding: EdgeInsets.fromLTRB(
                    16,
                    8,
                    16,
                    embeddedInShell ? 112 : 28,
                  ),
                  children: <Widget>[
                    // Account / Storage Mode Card
                    AuroraGlassCard(
                      padding: const EdgeInsets.all(18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              Container(
                                width: 46,
                                height: 46,
                                decoration: const BoxDecoration(
                                  shape: BoxShape.circle,
                                  gradient: LinearGradient(
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                    colors: <Color>[
                                      AuroraColors.electricCoralRose,
                                      AuroraColors.studioIndigo,
                                    ],
                                  ),
                                ),
                                child: Icon(
                                  isCloudMode
                                      ? FluteIcons.cloudCheck
                                      : FluteIcons.headphones,
                                  color: Colors.white,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    Text(
                                      isCloudMode
                                          ? account.cloudType.displayName
                                          : 'Guest (Device Mode)',
                                      style: const TextStyle(
                                        color: AuroraColors.crispLight,
                                        fontWeight: FontWeight.w700,
                                        fontSize: 16,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      isCloudMode
                                          ? account.accountEmail
                                          : 'On-device MP3s, URLs & playlists',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: AuroraColors.mutedSlate,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          AuroraGlassPill(
                            icon: isCloudMode
                                ? FluteIcons.lock
                                : FluteIcons.device,
                            label: isCloudMode
                                ? 'Isolated to "${AppConfig.cloudFolderName}"'
                                : 'Private on-device metadata + backup JSON',
                            accentColor: AuroraColors.coolGrey,
                          ),
                          if (!isCloudMode) ...<Widget>[
                            const SizedBox(height: 16),
                            AuroraAccentButton(
                              label: 'Upgrade to Google Cloud',
                              icon: FluteIcons.cloudUpload,
                              onPressed: () =>
                                  _upgradeToGoogleCloud(context, ref),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),

                    if (isCloudMode) ...<Widget>[
                      AuroraGlassCard(
                        padding: const EdgeInsets.all(18),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Row(
                              children: <Widget>[
                                const Expanded(
                                  child: Text(
                                    'Cloud Storage Usage',
                                    style: TextStyle(
                                      color: AuroraColors.crispLight,
                                      fontWeight: FontWeight.w700,
                                      fontSize: 15,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  tooltip: 'Refresh Storage Quota',
                                  visualDensity: VisualDensity.compact,
                                  icon: const Icon(
                                    FluteIcons.refresh,
                                    color: AuroraColors.studioWhite,
                                    size: 20,
                                  ),
                                  onPressed: () => ref.invalidate(
                                    cloudStorageQuotaProvider(
                                      account.cloudType,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            quotaAsync.when(
                              loading: () => const LinearProgressIndicator(
                                color: AuroraColors.studioWhite,
                                backgroundColor: AuroraColors.surfaceLevel2,
                              ),
                              error: (Object err, _) => Text(
                                'Could not load storage quota: $err',
                                style: const TextStyle(
                                  color: AuroraColors.mutedSlate,
                                  fontSize: 12,
                                ),
                              ),
                              data: (CloudStorageQuota quota) {
                                final double ratio = quota.usageRatio ?? 0.0;
                                final String usedText = _formatBytes(
                                  quota.usedBytes,
                                );
                                final String limitText =
                                    quota.limitBytes != null
                                    ? _formatBytes(quota.limitBytes!)
                                    : 'Unlimited';

                                return Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(999),
                                      child: SizedBox(
                                        height: 8,
                                        width: double.infinity,
                                        child: Stack(
                                          fit: StackFit.expand,
                                          children: <Widget>[
                                            const ColoredBox(
                                              color: AuroraColors.surfaceLevel2,
                                            ),
                                            FractionallySizedBox(
                                              alignment: Alignment.centerLeft,
                                              widthFactor: ratio,
                                              child: const DecoratedBox(
                                                decoration: BoxDecoration(
                                                  gradient: LinearGradient(
                                                    colors: <Color>[
                                                      AuroraColors
                                                          .electricCoralRose,
                                                      AuroraColors.studioWhite,
                                                    ],
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 10),
                                    Row(
                                      children: <Widget>[
                                        Expanded(
                                          child: Text(
                                            '$usedText used of $limitText',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              color: AuroraColors.crispLight,
                                              fontWeight: FontWeight.w600,
                                              fontSize: 13,
                                            ),
                                          ),
                                        ),
                                        if (quota.limitBytes != null &&
                                            quota.limitBytes! > 0) ...<Widget>[
                                          const SizedBox(width: 8),
                                          Text(
                                            '${(ratio * 100).toStringAsFixed(1)}%',
                                            style: const TextStyle(
                                              color: AuroraColors.studioWhite,
                                              fontWeight: FontWeight.w700,
                                              fontSize: 13,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                    if (quota.driveUsedBytes !=
                                        null) ...<Widget>[
                                      const SizedBox(height: 4),
                                      Text(
                                        'Google Drive files: ${_formatBytes(quota.driveUsedBytes!)}',
                                        style: const TextStyle(
                                          color: AuroraColors.mutedSlate,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ],
                                  ],
                                );
                              },
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                    ],

                    // Floating Island Capsule (Vivo / Android Background Overlay)
                    const _SettingsGroupLabel('BACKGROUND & LIVE ISLAND'),
                    AuroraGlassCard(
                      borderRadius: 18,
                      padding: const EdgeInsets.fromLTRB(16, 14, 14, 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              Container(
                                width: 38,
                                height: 38,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(10),
                                  color: AuroraColors.surfaceLevel2,
                                ),
                                child: const Icon(
                                  FluteIcons.expand,
                                  color: AuroraColors.crispLight,
                                  size: 20,
                                ),
                              ),
                              const SizedBox(width: 12),
                              const Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    Text(
                                      'Floating Island Capsule',
                                      style: TextStyle(
                                        color: AuroraColors.crispLight,
                                        fontWeight: FontWeight.w700,
                                        fontSize: 15,
                                      ),
                                    ),
                                    SizedBox(height: 2),
                                    Text(
                                      'Top-center cutout capsule when Flute is minimized',
                                      style: TextStyle(
                                        color: AuroraColors.mutedSlate,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Switch.adaptive(
                                value: islandState.isEnabled,
                                activeTrackColor: AuroraColors.statusEmerald,
                                onChanged: (bool next) async {
                                  HapticFeedback.selectionClick();
                                  final bool granted = await ref
                                      .read(
                                        floatingIslandControllerProvider
                                            .notifier,
                                      )
                                      .setEnabled(next);
                                  if (next &&
                                      islandState.isSupported &&
                                      !granted &&
                                      context.mounted) {
                                    showTopFloatingPill(
                                      context,
                                      message: 'Allow "Display over other apps" to show Floating Island',
                                      icon: FluteIcons.layers,
                                    );
                                  }
                                },
                              ),
                            ],
                          ),
                          if (islandState.isEnabled &&
                              islandState.isSupported &&
                              !islandState.hasPermission) ...<Widget>[
                            const SizedBox(height: 10),
                            AuroraGlassPill(
                              icon: FluteIcons.security,
                              label: 'Grant Overlay Permission',
                              accentColor: AuroraColors.studioWhite,
                              onTap: () => ref
                                  .read(
                                    floatingIslandControllerProvider.notifier,
                                  )
                                  .requestPermission(),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),

                    // Theme Surface Mode Visual Preview Cards
                    const _SettingsGroupLabel('APPEARANCE'),
                    AuroraGlassCard(
                      borderRadius: 18,
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          const Text(
                            'Appearance',
                            style: TextStyle(
                              color: AuroraColors.crispLight,
                              fontWeight: FontWeight.w700,
                              fontSize: 15,
                            ),
                          ),
                          const SizedBox(height: 4),
                          const Text(
                            'Choose a handcrafted Flute look',
                            style: TextStyle(
                              color: AuroraColors.mutedSlate,
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Column(
                            children: <Widget>[
                              Row(
                                children: <Widget>[
                                  Expanded(
                                    child: _ThemePreviewTile(
                                      title: 'Midnight Liquid',
                                      subtitle: '#07080F · Default',
                                      canvasColor: AuroraColors.studioCanvas,
                                      selected:
                                          surfaceMode ==
                                          ThemeSurfaceMode.midnightLiquid,
                                      onTap: () => _selectTheme(
                                        ref,
                                        ThemeSurfaceMode.midnightLiquid,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: _ThemePreviewTile(
                                      title: 'AMOLED Noir',
                                      subtitle: 'Pure Black',
                                      canvasColor: AuroraColors.pitchBlack,
                                      selected:
                                          surfaceMode ==
                                          ThemeSurfaceMode.amoledNoir,
                                      onTap: () => _selectTheme(
                                        ref,
                                        ThemeSurfaceMode.amoledNoir,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              Row(
                                children: <Widget>[
                                  Expanded(
                                    child: _ThemePreviewTile(
                                      title: 'Warm Vinyl',
                                      subtitle: '#110E0C · Amber',
                                      canvasColor: AuroraColors.warmCanvas,
                                      selected:
                                          surfaceMode ==
                                          ThemeSurfaceMode.warmVinyl,
                                      onTap: () => _selectTheme(
                                        ref,
                                        ThemeSurfaceMode.warmVinyl,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: _ThemePreviewTile(
                                      title: 'Studio Slate',
                                      subtitle: '#10141C · Ice',
                                      canvasColor: AuroraColors.slateCanvas,
                                      selected:
                                          surfaceMode ==
                                          ThemeSurfaceMode.studioSlate,
                                      onTap: () => _selectTheme(
                                        ref,
                                        ThemeSurfaceMode.studioSlate,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),

                    const _SettingsGroupLabel('PLAYBACK & STREAMING'),

                    // Audio Quality / Network Mode Card
                    AuroraGlassCard(
                      padding: const EdgeInsets.fromLTRB(18, 16, 18, 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          const Text(
                            'Audio Quality / Network Mode',
                            style: TextStyle(
                              color: AuroraColors.crispLight,
                              fontWeight: FontWeight.w700,
                              fontSize: 15,
                            ),
                          ),
                          const SizedBox(height: 4),
                          const Text(
                            'Auto drops to 48 kbps on weak mobile connections for instant startup',
                            style: TextStyle(
                              color: AuroraColors.mutedSlate,
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(height: 6),
                          SwitchListTile.adaptive(
                            contentPadding: EdgeInsets.zero,
                            title: const Text(
                              'Auto (Network-Smart)',
                              style: TextStyle(
                                color: AuroraColors.crispLight,
                                fontWeight: FontWeight.w700,
                                fontSize: 14,
                              ),
                            ),
                            subtitle: const Text(
                              '48 kbps on slow/cellular • High on Wi-Fi',
                              style: TextStyle(
                                color: AuroraColors.mutedSlate,
                                fontSize: 11.5,
                              ),
                            ),
                            value: prefs.smartNetworkQuality,
                            activeTrackColor: AuroraColors.statusEmerald,
                            onChanged: (bool next) => ref
                                .read(playbackPreferencesProvider.notifier)
                                .setSmartNetworkQuality(next),
                          ),
                          const Divider(height: 8),
                          ...AudioQualityMode.values.map((
                            AudioQualityMode mode,
                          ) {
                            final bool selected = mode == currentQuality;
                            return InkWell(
                              borderRadius: BorderRadius.circular(12),
                              onTap: () {
                                ref
                                    .read(audioQualityModeProvider.notifier)
                                    .setQualityMode(mode);
                              },
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 8,
                                ),
                                child: Row(
                                  children: <Widget>[
                                    Icon(
                                      selected
                                          ? FluteIcons.circle
                                          : Icons
                                                .radio_button_unchecked_rounded,
                                      color: selected
                                          ? AuroraColors.studioWhite
                                          : AuroraColors.mutedSlate,
                                      size: 20,
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: <Widget>[
                                          Text(
                                            mode.label,
                                            style: TextStyle(
                                              color: selected
                                                  ? AuroraColors.studioWhite
                                                  : AuroraColors.crispLight,
                                              fontWeight: FontWeight.w600,
                                              fontSize: 14,
                                            ),
                                          ),
                                          Text(
                                            mode.subtitle,
                                            style: const TextStyle(
                                              color: AuroraColors.mutedSlate,
                                              fontSize: 12,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          }),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),

                    // Audio Intelligence (Crossfade, Skip Silence, Normalization, Network Auto-Switch, Private Session)
                    AuroraGlassCard(
                      padding: const EdgeInsets.fromLTRB(18, 14, 14, 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          const Text(
                            'Audio Engine & Privacy',
                            style: TextStyle(
                              color: AuroraColors.crispLight,
                              fontWeight: FontWeight.w700,
                              fontSize: 15,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: <Widget>[
                              const Expanded(
                                child: Text(
                                  'Crossfade / AutoMix',
                                  style: TextStyle(
                                    color: AuroraColors.crispLight,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              Text(
                                prefs.crossfadeSeconds == 0
                                    ? 'Off (Gapless)'
                                    : '${prefs.crossfadeSeconds}s',
                                style: const TextStyle(
                                  color: AuroraColors.studioWhite,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                          Slider(
                            value: prefs.crossfadeSeconds.toDouble(),
                            min: 0,
                            max: 6,
                            divisions: 6,
                            activeColor: AuroraColors.studioWhite,
                            onChanged: (double v) => ref
                                .read(playbackPreferencesProvider.notifier)
                                .setCrossfadeSeconds(v.round()),
                          ),
                          SwitchListTile.adaptive(
                            contentPadding: EdgeInsets.zero,
                            title: const Text(
                              'Trim Silence',
                              style: TextStyle(
                                color: AuroraColors.crispLight,
                                fontSize: 14,
                              ),
                            ),
                            subtitle: const Text(
                              'Skip silent intros and outros when supported',
                              style: TextStyle(
                                color: AuroraColors.mutedSlate,
                                fontSize: 12,
                              ),
                            ),
                            value: prefs.skipSilenceEnabled,
                            activeTrackColor: AuroraColors.statusEmerald,
                            onChanged: (bool next) => ref
                                .read(playbackPreferencesProvider.notifier)
                                .setSkipSilenceEnabled(next),
                          ),
                          SwitchListTile.adaptive(
                            key: const ValueKey<String>(
                              'smart_volume_leveling_switch',
                            ),
                            contentPadding: EdgeInsets.zero,
                            title: const Text(
                              'Smart Volume Leveling',
                              style: TextStyle(
                                color: AuroraColors.crispLight,
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: const Text(
                              'Keep quiet YouTube, Drive, and studio tracks at one consistent volume',
                              style: TextStyle(
                                color: AuroraColors.mutedSlate,
                                fontSize: 12,
                              ),
                            ),
                            value: prefs.volumeLevelingEnabled,
                            activeTrackColor: Theme.of(context)
                                .colorScheme
                                .primary,
                            onChanged: (bool next) => ref
                                .read(playbackPreferencesProvider.notifier)
                                .setVolumeLevelingEnabled(next),
                          ),
                          SwitchListTile.adaptive(
                            contentPadding: EdgeInsets.zero,
                            title: const Text(
                              'Smart Anti-Repeat Shuffle',
                              style: TextStyle(
                                color: AuroraColors.crispLight,
                                fontSize: 14,
                              ),
                            ),
                            subtitle: const Text(
                              'Space artists and favor tracks played less often',
                              style: TextStyle(
                                color: AuroraColors.mutedSlate,
                                fontSize: 12,
                              ),
                            ),
                            value: prefs.smartShuffleEnabled,
                            activeTrackColor: AuroraColors.statusEmerald,
                            onChanged: (bool next) => ref
                                .read(playbackPreferencesProvider.notifier)
                                .setSmartShuffleEnabled(next),
                          ),
                          SwitchListTile.adaptive(
                            contentPadding: EdgeInsets.zero,
                            title: const Text(
                              'Volume Normalization',
                              style: TextStyle(
                                color: AuroraColors.crispLight,
                                fontSize: 14,
                              ),
                            ),
                            subtitle: const Text(
                              'Keep loudness consistent across tracks',
                              style: TextStyle(
                                color: AuroraColors.mutedSlate,
                                fontSize: 12,
                              ),
                            ),
                            value: prefs.volumeNormalizationEnabled,
                            activeTrackColor: AuroraColors.statusEmerald,
                            onChanged: (bool next) => ref
                                .read(playbackPreferencesProvider.notifier)
                                .setVolumeNormalizationEnabled(next),
                          ),
                          SwitchListTile.adaptive(
                            contentPadding: EdgeInsets.zero,
                            title: const Text(
                              'Smart Wi-Fi / Mobile Quality',
                              style: TextStyle(
                                color: AuroraColors.crispLight,
                                fontSize: 14,
                              ),
                            ),
                            subtitle: Text(
                              prefs.smartNetworkQuality
                                  ? 'High on Wi-Fi • ${prefs.cellularQuality.label} on Cellular'
                                  : 'Uses fixed quality preference above',
                              style: const TextStyle(
                                color: AuroraColors.mutedSlate,
                                fontSize: 12,
                              ),
                            ),
                            value: prefs.smartNetworkQuality,
                            activeTrackColor: AuroraColors.statusEmerald,
                            onChanged: (bool next) => ref
                                .read(playbackPreferencesProvider.notifier)
                                .setSmartNetworkQuality(next),
                          ),
                          SwitchListTile.adaptive(
                            contentPadding: EdgeInsets.zero,
                            title: const Text(
                              'Bluetooth Auto-Resume on Connect',
                              style: TextStyle(
                                color: AuroraColors.crispLight,
                                fontSize: 14,
                              ),
                            ),
                            subtitle: const Text(
                              'Resume playback when headphones or car Bluetooth connect',
                              style: TextStyle(
                                color: AuroraColors.mutedSlate,
                                fontSize: 12,
                              ),
                            ),
                            value: prefs.bluetoothAutoResumeEnabled,
                            activeTrackColor: AuroraColors.statusEmerald,
                            onChanged: (bool next) => ref
                                .read(playbackPreferencesProvider.notifier)
                                .setBluetoothAutoResumeEnabled(next),
                          ),
                          SwitchListTile.adaptive(
                            contentPadding: EdgeInsets.zero,
                            title: const Text(
                              'Auto-Launch Car Mode',
                              style: TextStyle(
                                color: AuroraColors.crispLight,
                                fontSize: 14,
                              ),
                            ),
                            subtitle: const Text(
                              'Open the large-control player when car Bluetooth connects',
                              style: TextStyle(
                                color: AuroraColors.mutedSlate,
                                fontSize: 12,
                              ),
                            ),
                            value: prefs.bluetoothAutoCarModeEnabled,
                            activeTrackColor: AuroraColors.statusEmerald,
                            onChanged: (bool next) => ref
                                .read(playbackPreferencesProvider.notifier)
                                .setBluetoothAutoCarModeEnabled(next),
                          ),
                          SwitchListTile.adaptive(
                            contentPadding: EdgeInsets.zero,
                            title: const Text(
                              'Private Listening Session',
                              style: TextStyle(
                                color: AuroraColors.crispLight,
                                fontSize: 14,
                              ),
                            ),
                            subtitle: const Text(
                              'Pause play-history updates for this session',
                              style: TextStyle(
                                color: AuroraColors.mutedSlate,
                                fontSize: 12,
                              ),
                            ),
                            value: prefs.privateSessionEnabled,
                            activeTrackColor: AuroraColors.statusEmerald,
                            onChanged: (bool next) => ref
                                .read(playbackPreferencesProvider.notifier)
                                .setPrivateSessionEnabled(next),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),

                    if (snoozedTracks.isNotEmpty) ...<Widget>[
                      AuroraGlassCard(
                        padding: const EdgeInsets.fromLTRB(18, 14, 14, 10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            const Text(
                              'Snoozed Songs (30 Days)',
                              style: TextStyle(
                                color: AuroraColors.crispLight,
                                fontWeight: FontWeight.w700,
                                fontSize: 15,
                              ),
                            ),
                            const SizedBox(height: 6),
                            ...snoozedTracks.map((Track t) {
                              return ListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                title: Text(
                                  t.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: AuroraColors.crispLight,
                                  ),
                                ),
                                trailing: TextButton(
                                  onPressed: () => ref
                                      .read(libraryRepositoryProvider)
                                      .unsnoozeTrack(t.id),
                                  child: const Text('Unsnooze'),
                                ),
                              );
                            }),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                    ],

                    // Backup, Sync & Account Actions
                    AuroraGlassCard(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Column(
                        children: <Widget>[
                          if (isCloudMode) ...<Widget>[
                            ListTile(
                              leading: const _SettingsBadgeIcon(
                                icon: FluteIcons.refresh,
                                color: Color(0xFF0A84FF),
                              ),
                              title: const Text(
                                'Sync Cloud Library',
                                style: TextStyle(
                                  color: AuroraColors.crispLight,
                                ),
                              ),
                              subtitle: const Text(
                                'Sync Drive songs, playlists, favorites & saved links',
                                style: TextStyle(
                                  color: AuroraColors.mutedSlate,
                                  fontSize: 12,
                                ),
                              ),
                              onTap: () async {
                                try {
                                  await ref
                                      .read(authSessionProvider.notifier)
                                      .syncNow(account: account);
                                  if (context.mounted) {
                                    showTopFloatingPill(
                                      context,
                                      message: 'Cloud library synced',
                                      icon: FluteIcons.refresh,
                                    );
                                  }
                                } catch (error) {
                                  if (context.mounted) {
                                    showTopFloatingPill(
                                      context,
                                      message: 'Sync failed: $error',
                                      isError: true,
                                    );
                                  }
                                }
                              },
                            ),
                            const Divider(height: 1),
                            ListTile(
                              leading: const _SettingsBadgeIcon(
                                icon: FluteIcons.refresh,
                                color: AuroraColors.studioIndigo,
                              ),
                              title: const Text(
                                'Backup Playlists & Favorites',
                                style: TextStyle(
                                  color: AuroraColors.crispLight,
                                ),
                              ),
                              onTap: () async {
                                await ref
                                    .read(playlistRepositoryProvider)
                                    .backupPlaylistsToCloud(account.cloudType);
                                if (context.mounted) {
                                  showTopFloatingPill(
                                    context,
                                    message: 'playlists.json backed up',
                                    icon: FluteIcons.cloudCheck,
                                  );
                                }
                              },
                            ),
                            const Divider(height: 1),
                          ],
                          ListTile(
                            leading: const _SettingsBadgeIcon(
                              icon: FluteIcons.download,
                              color: Color(0xFF30D158),
                            ),
                            title: const Text(
                              'Export Backup (flute_backup.json)',
                              style: TextStyle(color: AuroraColors.crispLight),
                            ),
                            subtitle: const Text(
                              'Protect playlists & URLs across phone uninstalls',
                              style: TextStyle(
                                color: AuroraColors.mutedSlate,
                                fontSize: 12,
                              ),
                            ),
                            onTap: () => _exportBackup(context, ref),
                          ),
                          const Divider(height: 1),
                          ListTile(
                            leading: const _SettingsBadgeIcon(
                              icon: FluteIcons.replay,
                              color: Color(0xFFFF9F0A),
                            ),
                            title: const Text(
                              'Restore Backup (flute_backup.json)',
                              style: TextStyle(color: AuroraColors.crispLight),
                            ),
                            onTap: () => _restoreBackup(context, ref),
                          ),
                          const Divider(height: 1),
                          ListTile(
                            leading: const _SettingsBadgeIcon(
                              icon: FluteIcons.logout,
                              color: AuroraColors.errorCoral,
                            ),
                            title: Text(
                              isCloudMode
                                  ? 'Log Out / Switch Account'
                                  : 'Exit Guest Mode',
                              style: const TextStyle(
                                color: AuroraColors.errorCoral,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            onTap: () => _confirmLogOut(context, ref),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _upgradeToGoogleCloud(
    BuildContext context,
    WidgetRef ref,
  ) async {
    await ref.read(authSessionProvider.notifier).upgradeGuestToGoogleCloud();
    if (context.mounted) {
      Navigator.of(context).popUntil((Route<dynamic> r) => r.isFirst);
    }
  }

  Future<void> _exportBackup(BuildContext context, WidgetRef ref) async {
    try {
      final String rawJson = await ref
          .read(playlistRepositoryProvider)
          .exportBackupJson();
      final bool saved = await ref
          .read(backupFilePortProvider)
          .exportBackupJson(rawJson);
      if (context.mounted && saved) {
        showTopFloatingPill(
          context,
          message: 'Exported flute_backup.json',
          icon: FluteIcons.checkCircle,
        );
      }
    } catch (error) {
      if (context.mounted) {
        showTopFloatingPill(
          context,
          message: 'Backup export failed: $error',
          isError: true,
        );
      }
    }
  }

  Future<void> _restoreBackup(BuildContext context, WidgetRef ref) async {
    try {
      final String? rawJson = await ref
          .read(backupFilePortProvider)
          .pickBackupJson();
      if (rawJson == null) {
        return;
      }
      final PlaylistRestoreResult result = await ref
          .read(playlistRepositoryProvider)
          .importBackupJson(
            rawJson,
            cloudAccountId: account.id,
            targetCloudType: account.cloudType,
          );
      if (context.mounted) {
        showTopFloatingPill(
          context,
          message:
              'Restored ${result.playlistsRestored} playlists (${result.tracksLinked} songs)',
          icon: FluteIcons.replay,
        );
      }
    } catch (error) {
      if (context.mounted) {
        showTopFloatingPill(
          context,
          message: 'Backup restore failed: $error',
          isError: true,
        );
      }
    }
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) {
      return '0 B';
    }
    const double kb = 1024;
    const double mb = kb * 1024;
    const double gb = mb * 1024;
    if (bytes >= gb) {
      return '${(bytes / gb).toStringAsFixed(2)} GB';
    }
    if (bytes >= mb) {
      return '${(bytes / mb).toStringAsFixed(1)} MB';
    }
    if (bytes >= kb) {
      return '${(bytes / kb).toStringAsFixed(0)} KB';
    }
    return '$bytes B';
  }

  Future<void> _confirmLogOut(BuildContext context, WidgetRef ref) async {
    final bool isCloudMode = account.cloudType.isCloud;
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          backgroundColor: AuroraColors.frostedGlass,
          title: Text(
            isCloudMode ? 'Log Out & Switch Account?' : 'Exit Guest Mode?',
          ),
          content: Text(
            isCloudMode
                ? 'This signs out of ${account.accountEmail}, stops active playback, and clears Flute\'s local cache.\n\nYour songs and backups in "${AppConfig.cloudFolderName}" remain safe on Google Drive.'
                : 'This stops active playback and clears your local Guest library/playlists.\n\nExport flute_backup.json first if you want to keep your playlists.',
            style: const TextStyle(color: AuroraColors.mutedSlate),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: AuroraColors.errorCoral,
                foregroundColor: AuroraColors.crispLight,
              ),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(isCloudMode ? 'Log Out' : 'Exit'),
            ),
          ],
        );
      },
    );

    if (confirmed != true) {
      return;
    }

    await ref.read(authSessionProvider.notifier).disconnect();
    if (context.mounted) {
      Navigator.of(context).popUntil((Route<dynamic> r) => r.isFirst);
    }
  }
}

void _selectTheme(WidgetRef ref, ThemeSurfaceMode mode) {
  HapticFeedback.selectionClick();
  ref.read(themeSurfaceModeProvider.notifier).setSurfaceMode(mode);
}

class _SettingsGroupLabel extends StatelessWidget {
  const _SettingsGroupLabel(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 2, 6, 8),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelLarge?.copyWith(
          fontSize: 11,
          letterSpacing: 1.1,
          color: AuroraColors.mutedSlate,
        ),
      ),
    );
  }
}

class _ThemePreviewTile extends StatelessWidget {
  const _ThemePreviewTile({
    required this.title,
    required this.subtitle,
    required this.canvasColor,
    required this.selected,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final Color canvasColor;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return AuroraSpringPressable(
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: canvasColor,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: selected
                    ? AuroraColors.studioWhite
                    : AuroraColors.hairlineBorder,
                width: selected ? 1.5 : 0.5,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Container(
                      width: 18,
                      height: 18,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: selected
                            ? AuroraColors.studioWhite
                            : AuroraColors.surfaceLevel2,
                      ),
                      child: selected
                          ? const Icon(
                              FluteIcons.done,
                              size: 13,
                              color: Colors.black,
                            )
                          : null,
                    ),
                    const Spacer(),
                    Container(
                      width: 22,
                      height: 6,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: AuroraColors.studioWhite,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: selected
                        ? AuroraColors.studioWhite
                        : AuroraColors.crispLight,
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AuroraColors.mutedSlate,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SettingsBadgeIcon extends StatelessWidget {
  const _SettingsBadgeIcon({required this.icon, required this.color});

  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 32,
      height: 32,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[color, Color.lerp(color, Colors.black, 0.25)!],
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: color.withValues(alpha: 0.28),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Icon(icon, color: Colors.white, size: 18),
    );
  }
}
