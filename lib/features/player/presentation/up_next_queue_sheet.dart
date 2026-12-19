import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/flute_icons.dart';

import '../../../audio/playable_track.dart';
import '../../../audio/playback_providers.dart';
import '../../../core/database/app_database.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/theme/aurora_colors.dart';
import '../../../core/widgets/aurora_glass.dart';
import '../../../core/widgets/duration_formatter.dart';
import '../../../core/widgets/top_floating_pill.dart';
import '../../../online_music/online_music_models.dart';
import '../../../online_music/online_music_provider.dart';
import '../../search/presentation/search_providers.dart';

/// Slide-up Liquid Glass "Up Next" queue sheet displaying `N songs • M min`
/// `left`, collapsible **"Previously Played"** history above the active track,
/// tap-to-jump, remove, drag-to-reorder, and **Multiple Independent Queues**.
class UpNextQueueSheet extends ConsumerStatefulWidget {
  /// Creates an [UpNextQueueSheet].
  const UpNextQueueSheet({super.key});

  @override
  ConsumerState<UpNextQueueSheet> createState() => _UpNextQueueSheetState();
}

class _QueueRemainingSummary extends ConsumerWidget {
  const _QueueRemainingSummary({
    required this.queue,
    required this.currentIndex,
  });

  final List<PlayableTrack> queue;
  final int currentIndex;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final Duration position = ref.watch(
      playbackControllerProvider.select((snapshot) => snapshot.position),
    );
    int remainingMs = 0;
    for (int i = currentIndex >= 0 ? currentIndex : 0; i < queue.length; i++) {
      remainingMs += queue[i].durationMs ?? 0;
    }
    if (currentIndex >= 0 &&
        currentIndex < queue.length &&
        remainingMs > position.inMilliseconds) {
      remainingMs -= position.inMilliseconds;
    }
    final int minutes = (remainingMs / 60000).ceil().clamp(0, 9999);
    final String text = queue.isEmpty
        ? '0 songs'
        : '${queue.length} ${queue.length == 1 ? 'song' : 'songs'} • $minutes min left';
    return Text(
      text,
      style: TextStyle(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        fontSize: 12,
        fontFeatures: tabularNumericFeatures,
      ),
    );
  }
}

class _UpNextQueueSheetState extends ConsumerState<UpNextQueueSheet> {
  bool _showPreviouslyPlayed = false;
  bool _steeringMood = false;

  Future<void> _steerRadioMood(TasteRadioMood mood) async {
    final TasteRadioSeedState? radioSeed = ref.read(tasteRadioSeedProvider);
    if (radioSeed == null || _steeringMood) {
      return;
    }
    setState(() => _steeringMood = true);
    ref.read(tasteRadioSeedProvider.notifier).setMood(mood);
    try {
      final List<OnlineTrackResult> tracks = await ref
          .read(onlineMusicProvider)
          .buildTasteRadioQueue(radioSeed.seed, mood: mood, limit: 18);
      if (!mounted) {
        return;
      }
      if (tracks.isNotEmpty) {
        final List<PlayableTrack> mapped = tracks
            .map(
              (OnlineTrackResult r) => onlineResultToPlayableTrack(
                r,
                cloudType: radioSeed.cloudType,
              ),
            )
            .toList(growable: false);
        await ref
            .read(playbackControllerProvider.notifier)
            .startRadioQueue(mapped);
      }
      if (mounted) {
        showTopFloatingPill(
          context,
          message: 'Up Next tuned to ${mood.label}',
          icon: FluteIcons.sparkle,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _steeringMood = false);
      }
    }
  }

  Future<void> _saveCurrentQueueDialog(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final TextEditingController textCtrl = TextEditingController();
    final String? name = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          backgroundColor: Theme.of(dialogContext).colorScheme.surface,
          title: const Text('Save Active Queue'),
          content: TextField(
            controller: textCtrl,
            autofocus: true,
            decoration: const InputDecoration(
              hintText: 'Queue name (e.g. Commute Mix)',
            ),
            onSubmitted: (String v) => Navigator.of(dialogContext).pop(v),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () =>
                  Navigator.of(dialogContext).pop(textCtrl.text.trim()),
              child: const Text('Save'),
            ),
          ],
        );
      },
    );
    textCtrl.dispose();
    if (name == null || name.trim().isEmpty || !context.mounted) {
      return;
    }
    await ref.read(playbackControllerProvider.notifier).saveCurrentQueue(name);
    if (context.mounted) {
      showTopFloatingPill(
        context,
        message: 'Saved queue "$name"',
        icon: FluteIcons.playlist,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final ({List<PlayableTrack> queue, int currentIndex}) queueState = ref
        .watch(
          playbackControllerProvider.select(
            (snapshot) =>
                (queue: snapshot.queue, currentIndex: snapshot.currentIndex),
          ),
        );
    final PlaybackController controller = ref.read(
      playbackControllerProvider.notifier,
    );
    final List<PlayableTrack> queue = queueState.queue;
    final List<SavedQueue> savedQueues =
        ref.watch(savedQueuesProvider).value ?? const <SavedQueue>[];
    final TasteRadioSeedState? radioSeed = ref.watch(tasteRadioSeedProvider);

    final int curIdx = queueState.currentIndex.clamp(-1, queue.length - 1);
    final List<({int index, PlayableTrack track})> previousEntries =
        <({int index, PlayableTrack track})>[
          for (int i = 0; i < (curIdx > 0 ? curIdx : 0); i++)
            (index: i, track: queue[i]),
        ];

    return AuroraLiquidGlassOverlay(
      borderRadius: 28,
      sigma: 0,
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        const Text(
                          'Up Next',
                          style: TextStyle(
                            color: AuroraColors.crispLight,
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        _QueueRemainingSummary(
                          queue: queue,
                          currentIndex: curIdx,
                        ),
                      ],
                    ),
                  ),
                  if (queue.isNotEmpty) ...<Widget>[
                    AuroraGlassButton(
                      compact: true,
                      expand: false,
                      icon: FluteIcons.playlistAdd,
                      label: 'Save',
                      onPressed: () => _saveCurrentQueueDialog(context, ref),
                    ),
                    const SizedBox(width: 8),
                    AuroraGlassButton(
                      compact: true,
                      expand: false,
                      label: 'Clear',
                      accentColor: AuroraColors.errorCoral,
                      onPressed: () {
                        controller.clearQueue();
                        Navigator.of(context).pop();
                      },
                    ),
                  ],
                ],
              ),
            ),
            if (radioSeed != null && queue.isNotEmpty) ...<Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: TasteRadioMood.values
                        .map((TasteRadioMood m) {
                          return AuroraFilterCapsule(
                            compact: true,
                            label: _steeringMood && radioSeed.mood == m
                                ? 'Tuning...'
                                : m.label,
                            selected: radioSeed.mood == m,
                            onTap: () => _steerRadioMood(m),
                          );
                        })
                        .toList(growable: false),
                  ),
                ),
              ),
            ],
            if (savedQueues.isNotEmpty) ...<Widget>[
              SizedBox(
                height: 36,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  itemCount: savedQueues.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 8),
                  itemBuilder: (BuildContext context, int i) {
                    final SavedQueue sq = savedQueues[i];
                    return InputChip(
                      label: Text(
                        sq.name,
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: AuroraColors.crispLight,
                        ),
                      ),
                      backgroundColor: Theme.of(context).colorScheme.surface,
                      deleteIconColor: AuroraColors.mutedSlate,
                      side: BorderSide.none,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      onPressed: () async {
                        HapticFeedback.selectionClick();
                        await controller.switchToSavedQueue(sq);
                        if (context.mounted) {
                          showTopFloatingPill(
                            context,
                            message: 'Switched to "${sq.name}"',
                            icon: FluteIcons.playlist,
                          );
                        }
                      },
                      onDeleted: () => controller.deleteSavedQueue(sq.id),
                    );
                  },
                ),
              ),
              const SizedBox(height: 8),
            ],
            const Divider(height: 1),
            if (queue.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 48, horizontal: 24),
                child: Text(
                  'Your playback queue is empty.',
                  style: TextStyle(color: AuroraColors.mutedSlate),
                ),
              )
            else ...<Widget>[
              if (previousEntries.isNotEmpty) ...<Widget>[
                InkWell(
                  onTap: () {
                    HapticFeedback.selectionClick();
                    setState(() {
                      _showPreviouslyPlayed = !_showPreviouslyPlayed;
                    });
                  },
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 16, 6),
                    child: Row(
                      children: <Widget>[
                        const Icon(
                          FluteIcons.history,
                          size: 16,
                          color: AuroraColors.mutedSlate,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Previously Played (${previousEntries.length})',
                            style: const TextStyle(
                              color: AuroraColors.mutedSlate,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        Icon(
                          _showPreviouslyPlayed
                              ? FluteIcons.chevronDown
                              : FluteIcons.chevronDown,
                          color: AuroraColors.mutedSlate,
                          size: 18,
                        ),
                      ],
                    ),
                  ),
                ),
                if (_showPreviouslyPlayed)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 160),
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: previousEntries.length,
                      itemBuilder: (BuildContext context, int idx) {
                        final entry = previousEntries[idx];
                        return ListTile(
                          dense: true,
                          leading: const Icon(
                            FluteIcons.replay,
                            size: 18,
                            color: AuroraColors.mutedSlate,
                          ),
                          title: Text(
                            entry.track.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: AuroraColors.mutedSlate,
                              fontSize: 13.5,
                            ),
                          ),
                          trailing: Text(
                            formatTrackDuration(entry.track.duration),
                            style: const TextStyle(
                              color: AuroraColors.mutedSlate,
                              fontSize: 11,
                              fontFeatures: tabularNumericFeatures,
                            ),
                          ),
                          onTap: () => controller.skipToIndex(entry.index),
                        );
                      },
                    ),
                  ),
              ],
              Flexible(
                child: ReorderableListView.builder(
                  shrinkWrap: true,
                  buildDefaultDragHandles: false,
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  itemCount: queue.length,
                  onReorderItem: (int oldIndex, int newIndex) {
                    controller.reorderQueue(oldIndex, newIndex);
                  },
                  itemBuilder: (BuildContext context, int index) {
                    final PlayableTrack track = queue[index];
                    final bool isCurrent = index == curIdx;

                    return ListTile(
                      key: ValueKey<String>(
                        '${track.trackId}-${track.remoteFileId}-$index',
                      ),
                      selected: isCurrent,
                      selectedTileColor: AuroraColors.studioWhite.withValues(
                        alpha: 0.08,
                      ),
                      leading: Icon(
                        isCurrent
                            ? FluteIcons.waveform
                            : FluteIcons.musicNote,
                        color: isCurrent
                            ? AuroraColors.statusEmerald
                            : AuroraColors.mutedSlate,
                      ),
                      title: Text(
                        track.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: isCurrent
                              ? AuroraColors.statusEmerald
                              : AuroraColors.crispLight,
                          fontWeight: isCurrent
                              ? FontWeight.w700
                              : FontWeight.w500,
                        ),
                      ),
                      subtitle: Text(
                        formatTrackDuration(track.duration),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AuroraColors.mutedSlate,
                          fontSize: 12,
                          fontFeatures: tabularNumericFeatures,
                        ),
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          IconButton(
                            tooltip: 'Remove from queue',
                            icon: const Icon(
                              FluteIcons.close,
                              size: 18,
                              color: AuroraColors.mutedSlate,
                            ),
                            onPressed: () => controller.removeFromQueue(index),
                          ),
                          ReorderableDragStartListener(
                            index: index,
                            child: const Padding(
                              padding: EdgeInsets.all(6),
                              child: Icon(
                                FluteIcons.drag,
                                color: AuroraColors.mutedSlate,
                              ),
                            ),
                          ),
                        ],
                      ),
                      onTap: () => controller.skipToIndex(index),
                    );
                  },
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
