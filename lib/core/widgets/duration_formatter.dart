import 'package:material_ui/material_ui.dart';

/// Enforces equal-width tabular numerals on duration and timer readouts so
/// incrementing timestamps never jitter horizontally.
const List<FontFeature> tabularNumericFeatures = <FontFeature>[
  FontFeature.tabularFigures(),
];

/// Formats a [Duration] as `mm:ss` (or `h:mm:ss` when >= 1 hour).
String formatTrackDuration(Duration? duration) {
  if (duration == null || duration.isNegative) {
    return '--:--';
  }
  final int totalSeconds = duration.inSeconds;
  final int hours = totalSeconds ~/ 3600;
  final int minutes = (totalSeconds % 3600) ~/ 60;
  final int seconds = totalSeconds % 60;

  final String mm = minutes.toString().padLeft(hours > 0 ? 2 : 1, '0');
  final String ss = seconds.toString().padLeft(2, '0');
  if (hours > 0) {
    return '$hours:$mm:$ss';
  }
  return '$mm:$ss';
}
