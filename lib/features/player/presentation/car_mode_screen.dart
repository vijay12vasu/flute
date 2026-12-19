import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../audio/playback_providers.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/services/native_device_features.dart';
import '../../../core/theme/flute_icons.dart';
import '../../../core/theme/aurora_colors.dart';
import '../../../core/widgets/online_track_artwork.dart';

class CarModeScreen extends ConsumerStatefulWidget {
  const CarModeScreen({super.key});

  @override
  ConsumerState<CarModeScreen> createState() => _CarModeScreenState();
}

class _CarModeScreenState extends ConsumerState<CarModeScreen> {
  bool _liked = false;

  @override
  void initState() {
    super.initState();
    NativeDeviceFeatures.instance.setKeepScreenOn(true);
  }

  @override
  void dispose() {
    NativeDeviceFeatures.instance.setKeepScreenOn(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final playback = ref.watch(playbackControllerProvider);
    final controller = ref.read(playbackControllerProvider.notifier);
    final track = playback.currentTrack;
    final int durationMs =
        playback.duration?.inMilliseconds ?? track?.durationMs ?? 1;
    final double progress = (playback.position.inMilliseconds / durationMs)
        .clamp(0.0, 1.0);
    final double artworkSize = (MediaQuery.sizeOf(context).height * 0.34).clamp(
      160.0,
      270.0,
    );
    return Scaffold(
      resizeToAvoidBottomInset: false,
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          child: Column(
            children: <Widget>[
              Row(
                children: <Widget>[
                  const Icon(FluteIcons.device, size: 20),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Car / Commute Mode',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Exit'),
                  ),
                ],
              ),
              const Spacer(),
              OnlineTrackArtwork(
                artworkUrl: track?.artworkUrl,
                size: artworkSize,
                borderRadius: 24,
                showBorder: true,
              ),
              const SizedBox(height: 20),
              Text(
                track?.title ?? 'Nothing playing',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.headlineSmall
                    ?.copyWith(fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 5),
              Text(
                track?.artist ?? 'Choose a song to begin',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AuroraColors.mutedSlate,
                  fontSize: 16,
                ),
              ),
              const SizedBox(height: 20),
              Slider(
                value: progress,
                onChanged: (value) {
                  final int seekMs = (durationMs * value).round();
                  controller.seek(Duration(milliseconds: seekMs));
                },
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: <Widget>[
                  Text(_format(playback.position.inSeconds)),
                  Text(_format((playback.duration?.inSeconds ?? 0))),
                ],
              ),
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: <Widget>[
                  _ControlButton(
                    icon: FluteIcons.previous,
                    onPressed: controller.skipToPrevious,
                  ),
                  _ControlButton(
                    icon: playback.isPlaying
                        ? FluteIcons.pause
                        : FluteIcons.play,
                    large: true,
                    onPressed: playback.isPlaying
                        ? controller.pause
                        : controller.play,
                  ),
                  _ControlButton(
                    icon: FluteIcons.next,
                    onPressed: controller.skipToNext,
                  ),
                ],
              ),
              const SizedBox(height: 14),
              OutlinedButton.icon(
                icon: Icon(
                  _liked ? FluteIcons.heartFill : FluteIcons.heart,
                  color: _liked ? AuroraColors.electricMintCyan : null,
                ),
                label: Text(_liked ? 'Liked' : 'Like this song'),
                onPressed: track == null
                    ? null
                    : () async {
                        setState(() => _liked = !_liked);
                        await ref
                            .read(libraryRepositoryProvider)
                            .toggleFavorite(track.trackId);
                      },
              ),
              const Spacer(),
            ],
          ),
        ),
      ),
    );
  }

  String _format(int seconds) =>
      '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
}

class _ControlButton extends StatelessWidget {
  const _ControlButton({
    required this.icon,
    required this.onPressed,
    this.large = false,
  });
  final IconData icon;
  final VoidCallback onPressed;
  final bool large;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: large ? 84 : 72,
    height: large ? 84 : 72,
    child: IconButton.filledTonal(
      tooltip: icon == FluteIcons.next
          ? 'Next'
          : icon == FluteIcons.previous
          ? 'Previous'
          : 'Play or pause',
      onPressed: onPressed,
      iconSize: large ? 38 : 30,
      icon: Icon(icon),
      style: IconButton.styleFrom(shape: const CircleBorder()),
    ),
  );
}
