import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/chat/views/components/chat_bubble/markdown/markdown_mermaid_block.dart';
import 'package:localmind/l10n/app_localizations.dart';

const _source = '''
flowchart TD
  A[Start] --> B{Works?}
  B -->|Yes| C[Ship it]
  B -->|No| D[Debug]
''';

Widget _app({required Widget child}) => MaterialApp(
  locale: const Locale('en'),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(body: child),
);

void main() {
  testWidgets('two-finger pan after pinch changes translation', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      _app(
        child: const SingleChildScrollView(
          child: Column(
            children: [
              SizedBox(height: 100),
              MarkdownMermaidBlock(
                language: 'mermaid',
                code: _source,
                isDark: false,
              ),
              SizedBox(height: 1200),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    final zoomFinder = find.byKey(const ValueKey('mermaid_diagram_zoom'));
    final center = tester.getCenter(zoomFinder);
    final a = await tester.startGesture(
      center - const Offset(20, 0),
      pointer: 1,
    );
    final b = await tester.startGesture(
      center + const Offset(20, 0),
      pointer: 2,
    );
    await tester.pump();
    await a.moveTo(center - const Offset(80, 0));
    await b.moveTo(center + const Offset(80, 0));
    await tester.pump();
    await a.up();
    await b.up();
    await tester.pumpAndSettle();
    final viewer = tester.widget<InteractiveViewer>(zoomFinder);
    final before = viewer.transformationController!.value.getTranslation();
    expect(
      viewer.transformationController!.value.getMaxScaleOnAxis(),
      greaterThan(1.0),
    );
    final c = await tester.startGesture(
      center - const Offset(30, 0),
      pointer: 3,
    );
    final d = await tester.startGesture(
      center + const Offset(30, 0),
      pointer: 4,
    );
    await tester.pump();
    await c.moveTo(center + const Offset(30, 20));
    await d.moveTo(center + const Offset(90, 20));
    await tester.pump();
    await c.up();
    await d.up();
    await tester.pumpAndSettle();
    final after = tester
        .widget<InteractiveViewer>(zoomFinder)
        .transformationController!
        .value
        .getTranslation();
    expect(after, isNot(before));
  });

  testWidgets('single-finger drag at fit scrolls parent scroll view', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      _app(
        child: const SingleChildScrollView(
          child: Column(
            children: [
              SizedBox(height: 100),
              MarkdownMermaidBlock(
                language: 'mermaid',
                code: _source,
                isDark: false,
              ),
              SizedBox(height: 1200),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    final zoomFinder = find.byKey(const ValueKey('mermaid_diagram_zoom'));
    final center = tester.getCenter(zoomFinder);
    final scrollable = tester.state<ScrollableState>(
      find.byType(Scrollable).first,
    );
    final beforePixels = scrollable.position.pixels;
    await tester.dragFrom(center, const Offset(0, -200));
    await tester.pumpAndSettle();
    final afterPixels = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position
        .pixels;
    expect(afterPixels, greaterThan(beforePixels));
  });
}
