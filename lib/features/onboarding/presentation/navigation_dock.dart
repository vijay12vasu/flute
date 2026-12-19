import 'package:material_ui/material_ui.dart';

import '../../../core/theme/flute_icons.dart';
import '../../../core/theme/aurora_colors.dart';
import '../../../core/widgets/aurora_glass.dart';

/// Floating navigation for the four main sections.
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
    (
      label: 'Home',
      icon: FluteIcons.home,
      selectedIcon: FluteIcons.homeFill,
    ),
    (
      label: 'Library',
      icon: FluteIcons.library,
      selectedIcon: FluteIcons.libraryFill,
    ),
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
    return SizedBox(
      key: const ValueKey<String>('flute_navigation_dock'),
      height: 64,
      child: AuroraLiquidGlassOverlay(
        borderRadius: 32,
        sigma: 6,
        tintColor: AuroraColors.frostedGlass,
        fillAlpha: 0.92,
        padding: const EdgeInsets.all(4),
        child: Row(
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
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      curve: Curves.easeOutCubic,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(28),
                        color: selected
                            ? AuroraColors.electricMintCyan.withValues(
                                alpha: 0.12,
                              )
                            : Colors.transparent,
                        border: Border.all(
                          color: selected
                              ? AuroraColors.electricMintCyan.withValues(
                                  alpha: 0.32,
                                )
                              : Colors.transparent,
                        ),
                      ),
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(
                              selected ? tab.selectedIcon : tab.icon,
                              size: 21,
                              color: selected
                                  ? AuroraColors.electricMintCyan
                                  : AuroraColors.coolGrey,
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
                                        ? AuroraColors.crispLight
                                        : AuroraColors.coolGrey,
                                    fontSize: 11,
                                    height: 1.15,
                                    fontWeight: selected
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 3),
                            AnimatedContainer(
                              duration: const Duration(milliseconds: 200),
                              height: 2,
                              width: selected ? 16 : 0,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(2),
                                gradient: const LinearGradient(
                                  colors: <Color>[
                                    AuroraColors.electricMintCyan,
                                    AuroraColors.auroraViolet,
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          }),
        ),
      ),
    );
  }
}
