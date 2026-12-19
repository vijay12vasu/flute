import 'package:flute/features/onboarding/presentation/navigation_dock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('dock fits above the safe area and selects each tab', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(bottom: 24);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPadding);
    int selected = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) => Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
                  child: NavigationDock(
                    selectedIndex: selected,
                    onSelect: (int index) => setState(() => selected = index),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    for (int i = 0; i < 4; i++) {
      final Finder tab = find.byKey(
        ValueKey<String>('flute_navigation_tab_$i'),
      );
      expect(tester.getSize(tab).height, greaterThanOrEqualTo(48));
      await tester.tap(tab);
      await tester.pumpAndSettle();
      expect(selected, i);
      expect(tester.takeException(), isNull);
    }
    expect(
      tester
          .getBottomRight(
            find.byKey(const ValueKey<String>('flute_navigation_dock')),
          )
          .dy,
      lessThanOrEqualTo(616),
    );
  });
}
