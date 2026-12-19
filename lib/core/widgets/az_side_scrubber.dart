import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/aurora_colors.dart';

/// Vertical translucent A–Z side scrubber rail allowing instant jumps across
/// alphabetically sorted song lists.
class AzSideScrubber extends StatefulWidget {
  /// Creates an [AzSideScrubber].
  const AzSideScrubber({
    super.key,
    required this.titles,
    required this.onJumpToIndex,
  });

  /// Ordered track titles currently rendered in the list.
  final List<String> titles;

  /// Callback receiving the target 0-based track index matching the scrubbed letter.
  final ValueChanged<int> onJumpToIndex;

  @override
  State<AzSideScrubber> createState() => _AzSideScrubberState();
}

class _AzSideScrubberState extends State<AzSideScrubber> {
  static const List<String> _letters = <String>[
    'A',
    'B',
    'C',
    'D',
    'E',
    'F',
    'G',
    'H',
    'I',
    'J',
    'K',
    'L',
    'M',
    'N',
    'O',
    'P',
    'Q',
    'R',
    'S',
    'T',
    'U',
    'V',
    'W',
    'X',
    'Y',
    'Z',
    '#',
  ];

  String? _activeLetter;

  void _handleTouch(Offset localPos, double height) {
    if (height <= 0 || widget.titles.isEmpty) {
      return;
    }
    final int idx = ((localPos.dy / height) * _letters.length).floor().clamp(
      0,
      _letters.length - 1,
    );
    final String letter = _letters[idx];
    if (_activeLetter == letter) {
      return;
    }
    setState(() => _activeLetter = letter);

    final int targetIndex = _findIndexForLetter(letter);
    if (targetIndex >= 0) {
      HapticFeedback.selectionClick();
      widget.onJumpToIndex(targetIndex);
    }
  }

  int _findIndexForLetter(String letter) {
    if (letter == '#') {
      for (int i = 0; i < widget.titles.length; i++) {
        final String clean = widget.titles[i].trim().toUpperCase();
        if (clean.isEmpty ||
            clean.codeUnitAt(0) < 65 ||
            clean.codeUnitAt(0) > 90) {
          return i;
        }
      }
      return 0;
    }
    final int targetCode = letter.codeUnitAt(0);
    for (int i = 0; i < widget.titles.length; i++) {
      final String clean = widget.titles[i].trim().toUpperCase();
      if (clean.isNotEmpty && clean.codeUnitAt(0) >= targetCode) {
        return i;
      }
    }
    return widget.titles.length - 1;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.titles.length < 12) {
      return const SizedBox.shrink();
    }
    return Align(
      alignment: Alignment.centerRight,
      child: Padding(
        padding: const EdgeInsets.only(right: 4, top: 8, bottom: 8),
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final double height = constraints.maxHeight.clamp(160.0, 420.0);
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onVerticalDragDown: (DragDownDetails d) =>
                  _handleTouch(d.localPosition, height),
              onVerticalDragUpdate: (DragUpdateDetails d) =>
                  _handleTouch(d.localPosition, height),
              onVerticalDragEnd: (_) => setState(() => _activeLetter = null),
              onVerticalDragCancel: () => setState(() => _activeLetter = null),
              child: Container(
                width: 22,
                height: height,
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(999),
                ),
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: _letters
                      .map((String ch) {
                        final bool active = _activeLetter == ch;
                        return Expanded(
                          child: Center(
                            child: Text(
                              ch,
                              style: TextStyle(
                                color: active
                                    ? AuroraColors.electricMintCyan
                                    : AuroraColors.mutedSlate.withValues(
                                        alpha: 0.8,
                                      ),
                                fontSize: active ? 10.5 : 8.5,
                                fontWeight: active
                                    ? FontWeight.w800
                                    : FontWeight.w600,
                              ),
                            ),
                          ),
                        );
                      })
                      .toList(growable: false),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
