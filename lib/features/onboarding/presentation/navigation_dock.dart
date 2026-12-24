import 'package:material_ui/material_ui.dart';

import '../../../core/theme/flute_icons.dart';
import '../../../core/theme/aurora_colors.dart';
import '../../../core/widgets/aurora_glass.dart';

/// Floating navigation for the three main sections.
class NavigationDock extends StatelessWidget {
  const NavigationDock({
    super.key,
    required this.selectedIndex,
    required this.onSelect,
  });

  final int selectedIndex;
  final ValueChanged<int> onSelect;

  static const List<({String label, IconData icon, IconData selectedIcon})>
  _tabs = <({String label, IconData icon, IconData selectedIcon})>[
    (label: 'Home', icon: FluteIcons.home, selectedIcon: FluteIcons.homeFill),
    (
      label: 'Search',
      icon: FluteIcons.search,
      selectedIcon: FluteIcons.searchFill,
    ),
    (
      label: 'Playlists',
      icon: FluteIcons.playlist,
      selectedIcon: FluteIcons.playlistFill,
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final Color scaffoldBg = Theme.of(context).scaffoldBackgroundColor;
    final Color? customTint = scaffoldBg == AuroraColors.studioCanvas
        ? AuroraColors.frostedGlass
        : null;
    const Color inactiveGrey = Color(0xFF80808A);

    return SizedBox(
      key: const ValueKey<String>('flute_navigation_dock'),
      height: 60,
      child: AuroraLiquidGlassOverlay(
        borderRadius: 30,
        tintColor: customTint,
        fillAlpha: 0.96,
        padding: const EdgeInsets.all(4),
        child: Stack(
          children: <Widget>[
            Positioned.fill(
              child: IgnorePointer(
                child: AnimatedAlign(
                  alignment: Alignment(
                    -1.0 + (2.0 * selectedIndex / (_tabs.length - 1)),
                    0.0,
                  ),
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  child: FractionallySizedBox(
                    widthFactor: 1 / _tabs.length,
                    heightFactor: 1,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(26),
                        color: Colors.white.withValues(alpha: 0.10),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Row(
              children: List<Widget>.generate(_tabs.length, (int index) {
                final tab = _tabs[index];
                final bool selected = selectedIndex == index;
                return Expanded(
                  child: Semantics(
                    button: true,
                    selected: selected,
                    label: tab.label,
                    child: Tooltip(
                      message: tab.label,
                      excludeFromSemantics: true,
                      child: InkWell(
                        key: ValueKey<String>('flute_navigation_tab_$index'),
                        onTap: () => onSelect(index),
                        excludeFromSemantics: true,
                        customBorder: const StadiumBorder(),
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              AnimatedScale(
                                scale: selected ? 1.0 : 0.90,
                                duration: const Duration(milliseconds: 180),
                                curve: Curves.easeOutCubic,
                                child: Icon(
                                  selected ? tab.selectedIcon : tab.icon,
                                  size: 20,
                                  color: selected
                                      ? AuroraColors.studioWhite
                                      : inactiveGrey,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 3,
                                ),
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    tab.label,
                                    maxLines: 1,
                                    style: TextStyle(
                                      color: selected
                                          ? AuroraColors.studioWhite
                                          : inactiveGrey,
                                      fontSize: 11,
                                      height: 1.15,
                                      fontWeight: selected
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              }),
            ),
          ],
        ),
      ),
    );
  }
}
