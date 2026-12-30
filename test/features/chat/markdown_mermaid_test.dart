import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/core/providers/storage_providers.dart';
import 'package:localmind/features/chat/views/components/chat_bubble/markdown/markdown_code_block.dart';
import 'package:localmind/features/chat/views/components/chat_bubble/markdown/markdown_mermaid_block.dart';
import 'package:localmind/features/chat/views/components/chat_bubble/markdown/themed_gpt_markdown.dart';
import 'package:localmind/l10n/app_localizations.dart';
import 'package:mermaid_flutter/mermaid_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:syntax_highlight/syntax_highlight.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    // Preload the highlighter so code-block fallbacks in these tests don't
    // race the test's fake async zone.
    await Highlighter.initialize(['dart']);
  });

  Future<void> pumpMarkdown(
    WidgetTester tester,
    String content, {
    bool isDark = false,
  }) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData(
            brightness: isDark ? Brightness.dark : Brightness.light,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              child: MarkdownBodyContent(content: content, isDark: isDark),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  group('isMermaidFence', () {
    test('accepts mermaid labels with optional info', () {
      expect(isMermaidFence('mermaid'), isTrue);
      expect(isMermaidFence(' Mermaid title=flow '), isTrue);
      expect(isMermaidFence('dart'), isFalse);
      expect(isMermaidFence(''), isFalse);
    });
  });

  testWidgets('a mermaid fence renders as a native diagram', (tester) async {
    await pumpMarkdown(
      tester,
      '```mermaid\nflowchart TD\n  A[Start] --> B{Works?}\n  B -->|Yes| C[Ship it]\n```',
    );

    expect(find.byType(MarkdownMermaidBlock), findsOneWidget);
    expect(find.byType(MermaidDiagram), findsOneWidget);
    expect(find.byType(MarkdownCodeBlock), findsNothing);
    expect(find.text('Mermaid'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('mermaid renders in dark mode too', (tester) async {
    await pumpMarkdown(
      tester,
      '```mermaid\nsequenceDiagram\n  Alice->>Bob: Hello\n  Bob-->>Alice: Hi\n```',
      isDark: true,
    );

    expect(find.byType(MermaidDiagram), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping the preview opens the fullscreen pan/zoom viewer', (
    tester,
  ) async {
    await pumpMarkdown(
      tester,
      '```mermaid\nflowchart LR\n  A --> B --> C\n```',
    );

    await tester.tap(find.byKey(const ValueKey('mermaid_diagram_preview')));
    await tester.pumpAndSettle();

    expect(find.byType(MermaidView), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mermaid_fullscreen_close')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('mermaid_fullscreen_close')));
    await tester.pumpAndSettle();
    expect(find.byType(MermaidView), findsNothing);
  });

  testWidgets('pinching the preview zooms in place without opening fullscreen', (
    tester,
  ) async {
    await pumpMarkdown(
      tester,
      '```mermaid\nflowchart TD\n  A[Start] --> B{Works?}\n  B -->|Yes| C[Ship it]\n```',
    );
    await tester.pump();

    final zoomFinder = find.byKey(const ValueKey('mermaid_diagram_zoom'));
    final center = tester.getCenter(zoomFinder);
    final first = await tester.startGesture(
      center - const Offset(20, 0),
      pointer: 1,
    );
    final second = await tester.startGesture(
      center + const Offset(20, 0),
      pointer: 2,
    );
    await tester.pump();
    await first.moveTo(center - const Offset(80, 0));
    await second.moveTo(center + const Offset(80, 0));
    await tester.pump();
    await first.up();
    await second.up();
    await tester.pumpAndSettle();

    expect(find.byType(MermaidView), findsNothing);
    final viewer = tester.widget<InteractiveViewer>(zoomFinder);
    final scale = viewer.transformationController!.value.getMaxScaleOnAxis();
    expect(scale, greaterThan(1.0));
    expect(viewer.panEnabled, isTrue);
  });

  testWidgets('copy button copies the mermaid source', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await pumpMarkdown(tester, '```mermaid\nflowchart TD\n  A --> B\n```');
    await tester.tap(find.text('Copy'));
    await tester.pump();

    expect(copied, 'flowchart TD\n  A --> B');
    expect(find.text('Copied!'), findsOneWidget);
  });

  testWidgets('invalid mermaid falls back to an error panel with source', (
    tester,
  ) async {
    await pumpMarkdown(
      tester,
      '```mermaid\nflowchart TD\n  A --> --> broken [[[\n```',
    );

    expect(find.byKey(const ValueKey('mermaid_render_error')), findsOneWidget);
    expect(find.textContaining('A --> --> broken'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an unclosed streaming mermaid fence stays a code block', (
    tester,
  ) async {
    await pumpMarkdown(tester, '```mermaid\nflowchart TD\n  A --> B');

    expect(find.byType(MarkdownCodeBlock), findsOneWidget);
    expect(find.byType(MarkdownMermaidBlock), findsNothing);
  });
}
