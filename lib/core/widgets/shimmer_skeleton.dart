import 'package:material_ui/material_ui.dart';

import '../theme/aurora_colors.dart';

/// Smooth pulsing OLED matte shimmer block used for async loading states
/// without spinning progress wheels or heavy GPU blurs.
class ShimmerBox extends StatefulWidget {
  /// Creates a [ShimmerBox].
  const ShimmerBox({
    super.key,
    required this.width,
    required this.height,
    this.borderRadius = 10,
  });

  final double width;
  final double height;
  final double borderRadius;

  @override
  State<ShimmerBox> createState() => _ShimmerBoxState();
}

class _ShimmerBoxState extends State<ShimmerBox>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (BuildContext context, Widget? child) => ShaderMask(
        blendMode: BlendMode.srcATop,
        shaderCallback: (Rect bounds) {
          final double shift = -1.4 + _controller.value * 2.8;
          return LinearGradient(
            begin: Alignment(shift, 0),
            end: Alignment(shift + 1.2, 0),
            colors: const <Color>[
              Color(0xFF141724),
              Color(0xFF343B4F),
              Color(0xFF141724),
            ],
            stops: const <double>[0.0, 0.5, 1.0],
          ).createShader(bounds);
        },
        child: child,
      ),
      child: Container(
        width: widget.width,
        height: widget.height,
        decoration: BoxDecoration(
          color: AuroraColors.frostedGlassElevated,
          borderRadius: BorderRadius.circular(widget.borderRadius),
        ),
      ),
    );
  }
}

/// Reusable skeleton list imitating borderless track rows while search or
/// artist/album results load.
class TrackRowSkeletonList extends StatelessWidget {
  /// Creates a [TrackRowSkeletonList].
  const TrackRowSkeletonList({super.key, this.itemCount = 6});

  final int itemCount;

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      physics: const NeverScrollableScrollPhysics(),
      shrinkWrap: true,
      itemCount: itemCount,
      itemBuilder: (BuildContext context, int index) {
        return const Padding(
          padding: EdgeInsets.only(bottom: 12),
          child: Row(
            children: <Widget>[
              ShimmerBox(width: 48, height: 48, borderRadius: 10),
              SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    ShimmerBox(width: 180, height: 14, borderRadius: 6),
                    SizedBox(height: 6),
                    ShimmerBox(width: 110, height: 11, borderRadius: 6),
                  ],
                ),
              ),
              SizedBox(width: 12),
              ShimmerBox(width: 34, height: 12, borderRadius: 6),
            ],
          ),
        );
      },
    );
  }
}
