import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:flute/core/widgets/flute_logo.dart';
import 'package:flute/core/widgets/flute_logo_mark.dart';

void main() {
  testWidgets(
    'FluteLogoMark and FluteLogo render violet layered-wave eighth-note asset',
    (WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Center(child: FluteLogoMark(size: 180, glowStrength: 0.8)),
              Center(child: FluteLogo(size: 76, glowStrength: 1.0)),
            ],
          ),
        ),
      ),
    );

    expect(find.byType(FluteLogoMark), findsNWidgets(2));
    expect(find.byType(FluteLogo), findsOneWidget);
    final List<Image> images = tester
        .widgetList<Image>(find.byType(Image))
        .toList();
    expect(images, hasLength(2));
    for (final Image image in images) {
      expect(
        image.image,
        isA<AssetImage>().having(
          (AssetImage asset) => asset.assetName,
          'assetName',
          'assets/branding/flute_mark.png',
        ),
      );
    }
    expect(tester.takeException(), isNull);
  });
}
