import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../audio/floating_island_bridge.dart';
import '../../../cloud_providers/cloud_models.dart';
import '../../../core/config/app_config.dart';
import '../../../core/database/app_database.dart';
import '../../../core/database/playlist_repository.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/theme/aurora_colors.dart';
import '../../../core/theme/flute_icons.dart';
import '../../../core/widgets/aurora_glass.dart';
import '../../../core/widgets/duration_formatter.dart';
import '../../../core/widgets/top_floating_pill.dart';
import '../../../stream_links/stream_link_models.dart';
import '../../onboarding/presentation/auth_session_provider.dart';

/// Fetches the connected cloud provider's storage quota.
final cloudStorageQuotaProvider =
    FutureProvider.family<CloudStorageQuota, CloudProviderType>((
      Ref ref,
      CloudProviderType type,
    ) {
      return ref.watch(libraryRepositoryProvider).getStorageQuota(type);
    });

/// Grouped settings screen accessible from the top-right account button.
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
    final bool isPureBlack =
        Theme.of(context).scaffoldBackgroundColor == AuroraColors.pitchBlack;
    final Color cardSurface = isPureBlack
        ? const Color(0xFF0F0F12)
        : AuroraColors.surfaceLevel1;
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
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            SafeArea(
              bottom: false,
              child: Column(
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 8, 16, 6),
                    child: Row(
                      children: <Widget>[
                        if (!embeddedInShell) ...<Widget>[
                          AuroraIconCapsule(
                            tooltip: 'Back',
                            icon: Icons.arrow_back_rounded,
                            onPressed: () => Navigator.of(context).maybePop(),
                          ),
                          const SizedBox(width: 4),
                        ] else
                          const SizedBox(width: 6),
                        const Expanded(
                          child: Text(
                            'Settings',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: AuroraColors.studioWhite,
                              fontSize: 26,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.7,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: ListView(
                      padding: EdgeInsets.fromLTRB(
                        16,
                        6,
                        16,
                        embeddedInShell ? 112 : 32,
                      ),
                      children: <Widget>[
                        // Top Account Summary Card
                        _SettingsCard(
                          surfaceColor: cardSurface,
                          padding: const EdgeInsets.all(16),
                          children: <Widget>[
                            Row(
                              children: <Widget>[
                                Container(
                                  width: 46,
                                  height: 46,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: AuroraColors.surfaceLevel2,
                                    border: Border.all(
                                      color: AuroraColors.hairlineDivider,
                                      width: 0.75,
                                    ),
                                  ),
                                  child: Icon(
                                    isCloudMode
                                        ? FluteIcons.cloudCheck
                                        : FluteIcons.headphones,
                                    color: AuroraColors.studioWhite,
                                    size: 22,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: <Widget>[
                                      Text(
                                        isCloudMode
                                            ? account.cloudType.displayName
                                            : 'Guest Mode',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: AuroraColors.studioWhite,
                                          fontWeight: FontWeight.w700,
                                          fontSize: 16,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        isCloudMode
                                            ? account.accountEmail
                                            : 'On-device library & playlists',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: AuroraColors.coolGrey,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isCloudMode
                                        ? AuroraColors.statusEmerald.withValues(
                                            alpha: 0.14,
                                          )
                                        : AuroraColors.surfaceLevel2,
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: isCloudMode
                                          ? AuroraColors.statusEmerald
                                                .withValues(alpha: 0.35)
                                          : AuroraColors.hairlineDivider,
                                      width: 0.75,
                                    ),
                                  ),
                                  child: Text(
                                    isCloudMode ? 'Synced' : 'Local device',
                                    style: TextStyle(
                                      color: isCloudMode
                                          ? AuroraColors.statusEmerald
                                          : AuroraColors.coolGrey,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            if (!isCloudMode) ...<Widget>[
                              const SizedBox(height: 14),
                              AuroraAccentButton(
                                label: 'Sign in with Google',
                                icon: FluteIcons.cloudUpload,
                                onPressed: () =>
                                    _upgradeToGoogleCloud(context, ref),
                              ),
                            ] else ...<Widget>[
                              const SizedBox(height: 14),
                              const Divider(height: 1),
                              const SizedBox(height: 12),
                              Row(
                                children: <Widget>[
                                  const Expanded(
                                    child: Text(
                                      'Cloud Storage Usage',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: AuroraColors.studioWhite,
                                        fontWeight: FontWeight.w600,
                                        fontSize: 13.5,
                                      ),
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: 'Refresh Storage Quota',
                                    visualDensity: VisualDensity.compact,
                                    constraints: const BoxConstraints(),
                                    padding: EdgeInsets.zero,
                                    icon: const Icon(
                                      FluteIcons.refresh,
                                      color: AuroraColors.coolGrey,
                                      size: 18,
                                    ),
                                    onPressed: () => ref.invalidate(
                                      cloudStorageQuotaProvider(
                                        account.cloudType,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              quotaAsync.when(
                                loading: () => const LinearProgressIndicator(
                                  color: AuroraColors.studioWhite,
                                  backgroundColor: AuroraColors.surfaceLevel2,
                                ),
                                error: (Object err, _) => Text(
                                  'Could not load storage quota: $err',
                                  style: const TextStyle(
                                    color: Color(0xFF9A9AA6),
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
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: <Widget>[
                                      ClipRRect(
                                        borderRadius: BorderRadius.circular(
                                          999,
                                        ),
                                        child: SizedBox(
                                          height: 6,
                                          width: double.infinity,
                                          child: Stack(
                                            fit: StackFit.expand,
                                            children: <Widget>[
                                              const ColoredBox(
                                                color:
                                                    AuroraColors.surfaceLevel2,
                                              ),
                                              FractionallySizedBox(
                                                alignment: Alignment.centerLeft,
                                                widthFactor: ratio.clamp(
                                                  0.0,
                                                  1.0,
                                                ),
                                                child: const ColoredBox(
                                                  color:
                                                      AuroraColors.studioWhite,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      Row(
                                        children: <Widget>[
                                          Expanded(
                                            child: Text(
                                              '$usedText used of $limitText',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                color: AuroraColors.studioWhite,
                                                fontWeight: FontWeight.w600,
                                                fontSize: 12.5,
                                                fontFeatures:
                                                    tabularNumericFeatures,
                                              ),
                                            ),
                                          ),
                                          if (quota.limitBytes != null &&
                                              quota.limitBytes! >
                                                  0) ...<Widget>[
                                            const SizedBox(width: 8),
                                            Text(
                                              '${(ratio * 100).toStringAsFixed(1)}%',
                                              style: const TextStyle(
                                                color: AuroraColors.coolGrey,
                                                fontWeight: FontWeight.w600,
                                                fontSize: 12.5,
                                                fontFeatures:
                                                    tabularNumericFeatures,
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ],
                                  );
                                },
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 18),

                        // APPEARANCE
                        const _SettingsGroupLabel('APPEARANCE'),
                        _SettingsCard(
                          surfaceColor: cardSurface,
                          children: <Widget>[
                            Padding(
                              padding: const EdgeInsets.fromLTRB(
                                16,
                                14,
                                16,
                                14,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  const Text(
                                    'Theme',
                                    style: TextStyle(
                                      color: AuroraColors.studioWhite,
                                      fontWeight: FontWeight.w600,
                                      fontSize: 14.5,
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: <Widget>[
                                      _ThemeSwatchPill(
                                        label: 'Midnight',
                                        swatchColor:
                                            AuroraColors.studioCanvas,
                                        selected:
                                            surfaceMode ==
                                            ThemeSurfaceMode.midnightLiquid,
                                        onTap: () => _selectTheme(
                                          ref,
                                          ThemeSurfaceMode.midnightLiquid,
                                        ),
                                      ),
                                      _ThemeSwatchPill(
                                        label: 'Pure Black',
                                        swatchColor: AuroraColors.pitchBlack,
                                        selected:
                                            surfaceMode ==
                                            ThemeSurfaceMode.amoledNoir,
                                        onTap: () => _selectTheme(
                                          ref,
                                          ThemeSurfaceMode.amoledNoir,
                                        ),
                                      ),
                                      _ThemeSwatchPill(
                                        label: 'Warm Vinyl',
                                        swatchColor: AuroraColors.warmCanvas,
                                        selected:
                                            surfaceMode ==
                                            ThemeSurfaceMode.warmVinyl,
                                        onTap: () => _selectTheme(
                                          ref,
                                          ThemeSurfaceMode.warmVinyl,
                                        ),
                                      ),
                                      _ThemeSwatchPill(
                                        label: 'Slate',
                                        swatchColor: AuroraColors.slateCanvas,
                                        selected:
                                            surfaceMode ==
                                            ThemeSurfaceMode.studioSlate,
                                        onTap: () => _selectTheme(
                                          ref,
                                          ThemeSurfaceMode.studioSlate,
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            const Divider(height: 1),
                            _SettingsSwitchRow(
                              icon: Icons.dark_mode_rounded,
                              title: 'Pure Black AMOLED',
                              subtitle: 'True #000000 canvas for OLED screens',
                              value: surfaceMode == ThemeSurfaceMode.amoledNoir,
                              onChanged: (bool enabled) => _selectTheme(
                                ref,
                                enabled
                                    ? ThemeSurfaceMode.amoledNoir
                                    : ThemeSurfaceMode.midnightLiquid,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 18),

                        // PLAYBACK & AUDIO
                        const _SettingsGroupLabel('PLAYBACK & AUDIO'),
                        _SettingsCard(
                          surfaceColor: cardSurface,
                          children: <Widget>[
                            Padding(
                              padding: const EdgeInsets.fromLTRB(
                                16,
                                14,
                                16,
                                12,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  const Text(
                                    'Audio Quality / Network Mode',
                                    style: TextStyle(
                                      color: AuroraColors.studioWhite,
                                      fontWeight: FontWeight.w600,
                                      fontSize: 14.5,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    currentQuality.subtitle,
                                    style: const TextStyle(
                                      color: Color(0xFF9A9AA6),
                                      fontSize: 12,
                                    ),
                                  ),
                                  const SizedBox(height: 12),
                                  Container(
                                    padding: const EdgeInsets.all(3),
                                    decoration: BoxDecoration(
                                      color: AuroraColors.surfaceLevel2,
                                      borderRadius: BorderRadius.circular(11),
                                    ),
                                    child: Row(
                                      children: AudioQualityMode.values
                                          .map((AudioQualityMode mode) {
                                            final bool selected =
                                                mode == currentQuality;
                                            final String shortLabel =
                                                switch (mode) {
                                                  AudioQualityMode.lowData =>
                                                    'Low Data',
                                                  AudioQualityMode.balanced =>
                                                    'Balanced',
                                                  AudioQualityMode.high =>
                                                    'High',
                                                };
                                            return Expanded(
                                              child: GestureDetector(
                                                behavior:
                                                    HitTestBehavior.opaque,
                                                onTap: () {
                                                  HapticFeedback.selectionClick();
                                                  ref
                                                      .read(
                                                        audioQualityModeProvider
                                                            .notifier,
                                                      )
                                                      .setQualityMode(mode);
                                                },
                                                child: AnimatedContainer(
                                                  duration: const Duration(
                                                    milliseconds: 160,
                                                  ),
                                                  curve: Curves.easeOutCubic,
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                        vertical: 8,
                                                        horizontal: 4,
                                                      ),
                                                  decoration: BoxDecoration(
                                                    color: selected
                                                        ? AuroraColors
                                                              .studioWhite
                                                        : Colors.transparent,
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          8.5,
                                                        ),
                                                  ),
                                                  child: Text(
                                                    shortLabel,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    textAlign: TextAlign.center,
                                                    style: TextStyle(
                                                      color: selected
                                                          ? AuroraColors
                                                                .studioCanvas
                                                          : AuroraColors
                                                                .coolGrey,
                                                      fontWeight: selected
                                                          ? FontWeight.w700
                                                          : FontWeight.w600,
                                                      fontSize: 12.5,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            );
                                          })
                                          .toList(growable: false),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const Divider(height: 1),
                            _SettingsSwitchRow(
                              icon: Icons.network_check_rounded,
                              title: 'Auto (Network-Smart)',
                              subtitle: '48 kbps on cellular • High on Wi-Fi',
                              value: prefs.smartNetworkQuality,
                              onChanged: (bool next) => ref
                                  .read(playbackPreferencesProvider.notifier)
                                  .setSmartNetworkQuality(next),
                            ),
                            const Divider(height: 1),
                            _SettingsSwitchRow(
                              switchKey: const ValueKey<String>(
                                'smart_volume_leveling_switch',
                              ),
                              icon: Icons.equalizer_rounded,
                              title: 'Smart Volume Leveling',
                              subtitle:
                                  'Keep quiet YouTube, Drive, and studio tracks at one consistent volume',
                              value: prefs.volumeLevelingEnabled,
                              onChanged: (bool next) => ref
                                  .read(playbackPreferencesProvider.notifier)
                                  .setVolumeLevelingEnabled(next),
                            ),
                            const Divider(height: 1),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(
                                16,
                                12,
                                16,
                                6,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Row(
                                    children: <Widget>[
                                      const _SettingsRowBadge(
                                        icon: Icons.merge_type_rounded,
                                      ),
                                      const SizedBox(width: 12),
                                      const Expanded(
                                        child: Text(
                                          'Crossfade / AutoMix',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: AuroraColors.studioWhite,
                                            fontSize: 14.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      Text(
                                        prefs.crossfadeSeconds == 0
                                            ? 'Off'
                                            : '${prefs.crossfadeSeconds}s',
                                        style: const TextStyle(
                                          color: AuroraColors.studioWhite,
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w700,
                                          fontFeatures: tabularNumericFeatures,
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
                                        .read(
                                          playbackPreferencesProvider.notifier,
                                        )
                                        .setCrossfadeSeconds(v.round()),
                                  ),
                                ],
                              ),
                            ),
                            const Divider(height: 1),
                            _SettingsSwitchRow(
                              icon: Icons.content_cut_rounded,
                              title: 'Trim Silence',
                              subtitle: 'Skip silent intros and outros',
                              value: prefs.skipSilenceEnabled,
                              onChanged: (bool next) => ref
                                  .read(playbackPreferencesProvider.notifier)
                                  .setSkipSilenceEnabled(next),
                            ),
                            const Divider(height: 1),
                            _SettingsSwitchRow(
                              icon: FluteIcons.shuffle,
                              title: 'Smart Anti-Repeat Shuffle',
                              subtitle:
                                  'Space out artists and prioritize fresh songs',
                              value: prefs.smartShuffleEnabled,
                              onChanged: (bool next) => ref
                                  .read(playbackPreferencesProvider.notifier)
                                  .setSmartShuffleEnabled(next),
                            ),
                            const Divider(height: 1),
                            _SettingsSwitchRow(
                              icon: Icons.volume_up_rounded,
                              title: 'Volume Normalization',
                              subtitle: 'Balance loudness across tracks',
                              value: prefs.volumeNormalizationEnabled,
                              onChanged: (bool next) => ref
                                  .read(playbackPreferencesProvider.notifier)
                                  .setVolumeNormalizationEnabled(next),
                            ),
                            const Divider(height: 1),
                            _SettingsSwitchRow(
                              icon: Icons.bluetooth_audio_rounded,
                              title: 'Bluetooth Auto-Resume on Connect',
                              subtitle:
                                  'Resume when headphones or car Bluetooth connect',
                              value: prefs.bluetoothAutoResumeEnabled,
                              onChanged: (bool next) => ref
                                  .read(playbackPreferencesProvider.notifier)
                                  .setBluetoothAutoResumeEnabled(next),
                            ),
                            const Divider(height: 1),
                            _SettingsSwitchRow(
                              icon: Icons.directions_car_rounded,
                              title: 'Auto-Launch Car Mode',
                              subtitle:
                                  'Open large-control UI on car Bluetooth',
                              value: prefs.bluetoothAutoCarModeEnabled,
                              onChanged: (bool next) => ref
                                  .read(playbackPreferencesProvider.notifier)
                                  .setBluetoothAutoCarModeEnabled(next),
                            ),
                            const Divider(height: 1),
                            _SettingsSwitchRow(
                              icon: Icons.visibility_off_rounded,
                              title: 'Private Listening Session',
                              subtitle: 'Pause play-history updates',
                              value: prefs.privateSessionEnabled,
                              onChanged: (bool next) => ref
                                  .read(playbackPreferencesProvider.notifier)
                                  .setPrivateSessionEnabled(next),
                            ),
                            const Divider(height: 1),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 10,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Row(
                                    children: <Widget>[
                                      const _SettingsRowBadge(
                                        icon: FluteIcons.expand,
                                      ),
                                      const SizedBox(width: 12),
                                      const Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: <Widget>[
                                            Text(
                                              'Floating Island Capsule',
                                              style: TextStyle(
                                                color: AuroraColors.studioWhite,
                                                fontWeight: FontWeight.w600,
                                                fontSize: 14.5,
                                              ),
                                            ),
                                            SizedBox(height: 2),
                                            Text(
                                              'Mini cutout capsule while minimized',
                                              style: TextStyle(
                                                color: Color(0xFF9A9AA6),
                                                fontSize: 12,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      Switch.adaptive(
                                        value: islandState.isEnabled,
                                        activeTrackColor:
                                            AuroraColors.statusEmerald,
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
                                              message:
                                                  'Allow "Display over other apps" to show Floating Island',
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
                                    const SizedBox(height: 8),
                                    AuroraGlassPill(
                                      icon: FluteIcons.security,
                                      label: 'Grant Overlay Permission',
                                      accentColor: AuroraColors.studioWhite,
                                      onTap: () => ref
                                          .read(
                                            floatingIslandControllerProvider
                                                .notifier,
                                          )
                                          .requestPermission(),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ),
                        if (snoozedTracks.isNotEmpty) ...<Widget>[
                          const SizedBox(height: 18),
                          const _SettingsGroupLabel('SNOOZED SONGS'),
                          _SettingsCard(
                            surfaceColor: cardSurface,
                            children: <Widget>[
                              for (
                                int i = 0;
                                i < snoozedTracks.length;
                                i++
                              ) ...<Widget>[
                                if (i > 0) const Divider(height: 1),
                                ListTile(
                                  dense: true,
                                  title: Text(
                                    snoozedTracks[i].title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: AuroraColors.studioWhite,
                                    ),
                                  ),
                                  trailing: TextButton(
                                    onPressed: () => ref
                                        .read(libraryRepositoryProvider)
                                        .unsnoozeTrack(snoozedTracks[i].id),
                                    child: const Text('Unsnooze'),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ],
                        const SizedBox(height: 18),

                        // CLOUD & BACKUP
                        const _SettingsGroupLabel('CLOUD & BACKUP'),
                        _SettingsCard(
                          surfaceColor: cardSurface,
                          children: <Widget>[
                            if (isCloudMode) ...<Widget>[
                              _SettingsActionRow(
                                icon: FluteIcons.refresh,
                                title: 'Sync Cloud Library',
                                subtitle:
                                    'Sync Drive songs, playlists, favorites & saved links',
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
                              _SettingsActionRow(
                                icon: FluteIcons.cloudUpload,
                                title: 'Backup Playlists & Favorites',
                                subtitle:
                                    'Write playlists.json to Google Drive',
                                onTap: () async {
                                  await ref
                                      .read(playlistRepositoryProvider)
                                      .backupPlaylistsToCloud(
                                        account.cloudType,
                                      );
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
                            _SettingsActionRow(
                              icon: FluteIcons.download,
                              title: 'Export Backup (flute_backup.json)',
                              subtitle: 'Save playlists & tracks to a file',
                              onTap: () => _exportBackup(context, ref),
                            ),
                            const Divider(height: 1),
                            _SettingsActionRow(
                              icon: FluteIcons.replay,
                              title: 'Restore Backup (flute_backup.json)',
                              subtitle: 'Import from an exported backup file',
                              onTap: () => _restoreBackup(context, ref),
                            ),
                          ],
                        ),
                        const SizedBox(height: 18),

                        // ACCOUNT
                        const _SettingsGroupLabel('ACCOUNT'),
                        _SettingsCard(
                          surfaceColor: cardSurface,
                          children: <Widget>[
                            _SettingsActionRow(
                              icon: FluteIcons.logout,
                              title: isCloudMode
                                  ? 'Log Out / Switch Account'
                                  : 'Exit Guest Mode',
                              isDestructive: true,
                              onTap: () => _confirmLogOut(context, ref),
                            ),
                          ],
                        ),
                        const SizedBox(height: 22),
                        const Center(
                          child: Text(
                            AppConfig.appName,
                            style: TextStyle(
                              color: AuroraColors.tertiaryGrey,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 0.4,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const StatusBarScrollScrim(),
          ],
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
            style: const TextStyle(color: AuroraColors.coolGrey),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFFEF4444),
                foregroundColor: AuroraColors.studioWhite,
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
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
      child: Text(
        label,
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.1,
          color: Color(0xFF7D7D87),
        ),
      ),
    );
  }
}

class _SettingsCard extends StatelessWidget {
  const _SettingsCard({
    required this.surfaceColor,
    required this.children,
    this.padding,
  });

  final Color surfaceColor;
  final List<Widget> children;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: surfaceColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: AuroraColors.hairlineDivider,
          width: 0.75,
        ),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: padding ?? EdgeInsets.zero,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ),
    );
  }
}

class _SettingsRowBadge extends StatelessWidget {
  const _SettingsRowBadge({required this.icon, this.isDestructive = false});

  final IconData icon;
  final bool isDestructive;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(9),
        color: isDestructive
            ? const Color(0xFFEF4444).withValues(alpha: 0.14)
            : const Color(0xFF25252C),
      ),
      child: Icon(
        icon,
        color: isDestructive
            ? const Color(0xFFEF4444)
            : AuroraColors.studioWhite,
        size: 18,
      ),
    );
  }
}

class _SettingsSwitchRow extends StatelessWidget {
  const _SettingsSwitchRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
    this.switchKey,
  });

  final Key? switchKey;
  final IconData icon;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: <Widget>[
          _SettingsRowBadge(icon: icon),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AuroraColors.studioWhite,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xFF9A9AA6),
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Switch.adaptive(
            key: switchKey,
            value: value,
            activeTrackColor: AuroraColors.statusEmerald,
            onChanged: (bool next) {
              HapticFeedback.selectionClick();
              onChanged(next);
            },
          ),
        ],
      ),
    );
  }
}

class _SettingsActionRow extends StatelessWidget {
  const _SettingsActionRow({
    required this.icon,
    required this.title,
    required this.onTap,
    this.subtitle,
    this.isDestructive = false,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final VoidCallback onTap;
  final bool isDestructive;

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: <Widget>[
              _SettingsRowBadge(icon: icon, isDestructive: isDestructive),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: isDestructive
                            ? const Color(0xFFEF4444)
                            : AuroraColors.studioWhite,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (subtitle != null &&
                        subtitle!.trim().isNotEmpty) ...<Widget>[
                      const SizedBox(height: 2),
                      Text(
                        subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFF9A9AA6),
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (!isDestructive) ...<Widget>[
                const SizedBox(width: 8),
                const Icon(
                  Icons.chevron_right_rounded,
                  size: 19,
                  color: Color(0xFF7D7D87),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ThemeSwatchPill extends StatelessWidget {
  const _ThemeSwatchPill({
    required this.label,
    required this.swatchColor,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final Color swatchColor;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return AuroraSpringPressable(
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: selected
                  ? AuroraColors.surfacePressed
                  : AuroraColors.surfaceLevel2,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: selected
                    ? AuroraColors.studioWhite
                    : AuroraColors.hairlineDivider,
                width: selected ? 1.25 : 0.75,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Container(
                  width: 16,
                  height: 16,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: swatchColor,
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.35),
                      width: 1,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  label,
                  style: TextStyle(
                    color: selected
                        ? AuroraColors.studioWhite
                        : AuroraColors.coolGrey,
                    fontSize: 13,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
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
