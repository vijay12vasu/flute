import 'dart:async';
import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../theme/aurora_colors.dart';

OverlayEntry? _activeTopPillEntry;

/// Dismisses any currently displayed top floating action pill immediately.
void hideTopFloatingPill() {
  final OverlayEntry? current = _activeTopPillEntry;
  _activeTopPillEntry = null;
  if (current != null && current.mounted) {
    current.remove();
  }
}

/// Displays a sleek translucent **Top Floating Action Pill** inside the top
/// [SafeArea] so the floating bottom navigation dock and Mini-Player are never
/// obstructed.
void showTopFloatingPill(
  BuildContext context, {
  required String message,
  IconData? icon,
  String? actionLabel,
  VoidCallback? onAction,
  Color? accentColor,
  bool isError = false,
  Duration duration = const Duration(milliseconds: 2600),
}) {
  final OverlayState? overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null || message.trim().isEmpty) {
    return;
  }

  hideTopFloatingPill();

  final Color effectiveAccent = isError
      ? AuroraColors.errorCoral
      : (accentColor ?? AuroraColors.electricMintCyan);
  final IconData effectiveIcon =
      icon ??
      (isError
          ? Icons.error_outline_rounded
          : Icons.check_circle_outline_rounded);

  late final OverlayEntry entry;
  void removeSelf() {
    if (identical(_activeTopPillEntry, entry)) {
      _activeTopPillEntry = null;
    }
    if (entry.mounted) {
      entry.remove();
    }
  }

  entry = OverlayEntry(
    builder: (BuildContext overlayContext) {
      return _TopFloatingPillOverlay(
        message: message,
        icon: effectiveIcon,
        accentColor: effectiveAccent,
        actionLabel: actionLabel,
        duration: duration,
        onAction: () {
          removeSelf();
          onAction?.call();
        },
        onDismiss: removeSelf,
      );
    },
  );

  _activeTopPillEntry = entry;
  overlay.insert(entry);
}

class _TopFloatingPillOverlay extends StatefulWidget {
  const _TopFloatingPillOverlay({
    required this.message,
    required this.icon,
    required this.accentColor,
    required this.duration,
    this.actionLabel,
    required this.onAction,
    required this.onDismiss,
  });

  final String message;
  final IconData icon;
  final Color accentColor;
  final Duration duration;
  final String? actionLabel;
  final VoidCallback onAction;
  final VoidCallback onDismiss;

  @override
  State<_TopFloatingPillOverlay> createState() =>
      _TopFloatingPillOverlayState();
}

class _TopFloatingPillOverlayState extends State<_TopFloatingPillOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
  )..forward();
  Timer? _autoHideTimer;

  @override
  void initState() {
    super.initState();
    _autoHideTimer = Timer(widget.duration, () {
      if (mounted) {
        widget.onDismiss();
      }
    });
  }

  @override
  void dispose() {
    _autoHideTimer?.cancel();
    _autoHideTimer = null;
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final CurvedAnimation animation = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutCubic,
    );

    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: IgnorePointer(
        ignoring: widget.actionLabel == null,
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, -0.45),
                end: Offset.zero,
              ).animate(animation),
              child: FadeTransition(
                opacity: animation,
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 420),
                    child: GestureDetector(
                      onTap: widget.onDismiss,
                      onVerticalDragEnd: (DragEndDetails details) {
                        if ((details.primaryVelocity ?? 0) < -120) {
                          widget.onDismiss();
                        }
                      },
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: BackdropFilter(
                          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                          child: Material(
                            color: AuroraColors.frostedGlassElevated.withValues(
                              alpha: 0.94,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(999),
                              side: BorderSide(
                                color: widget.accentColor.withValues(
                                  alpha: 0.45,
                                ),
                              ),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 10,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  Icon(
                                    widget.icon,
                                    color: widget.accentColor,
                                    size: 18,
                                  ),
                                  const SizedBox(width: 8),
                                  Flexible(
                                    child: Text(
                                      widget.message,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: AuroraColors.crispLight,
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  if (widget.actionLabel != null &&
                                      widget
                                          .actionLabel!
                                          .isNotEmpty) ...<Widget>[
                                    const SizedBox(width: 8),
                                    TextButton(
                                      style: TextButton.styleFrom(
                                        foregroundColor: widget.accentColor,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 2,
                                        ),
                                        minimumSize: Size.zero,
                                        tapTargetSize:
                                            MaterialTapTargetSize.shrinkWrap,
                                      ),
                                      onPressed: widget.onAction,
                                      child: Text(
                                        widget.actionLabel!,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
