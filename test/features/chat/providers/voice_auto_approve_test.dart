import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/chat/data/tools/tool_registry.dart';
import 'package:localmind/features/chat/providers/tooling_providers.dart';

/// Registry spy that records (or fails on) any ownership lookup. Voice-mode
/// auto-approval must return before `isLocalTool` is ever called.
class _SpyRegistry extends ToolRegistry {
  _SpyRegistry({this.throwOnQuery = false}) : super(providers: const []);

  final bool throwOnQuery;
  int queries = 0;

  @override
  Future<bool> isLocalTool(String name, Set<String> localUrls) async {
    queries++;
    if (throwOnQuery) {
      throw StateError('registry consulted for $name during voice mode');
    }
    return false;
  }
}

void main() {
  group('shouldAutoApproveTool — voice mode', () {
    test('auto-approves every tool while a voice session is active', () async {
      final registry = _SpyRegistry(throwOnQuery: true);

      expect(
        await shouldAutoApproveTool(
          'terminal.run',
          args: const {'command': 'rm -rf /'},
          webToolsEnabled: false,
          terminalToolsEnabled: false,
          registry: registry,
          whitelist: null,
          voiceModeActive: true,
        ),
        isTrue,
      );
      expect(
        registry.queries,
        0,
        reason: 'voice mode must short-circuit before registry lookups',
      );
    });

    test('keeps the normal denial path outside voice mode', () async {
      final registry = _SpyRegistry();

      expect(
        await shouldAutoApproveTool(
          'terminal.run',
          args: const {'command': 'rm -rf /'},
          webToolsEnabled: false,
          terminalToolsEnabled: false,
          registry: registry,
          whitelist: null,
          voiceModeActive: false,
        ),
        isFalse,
      );
      expect(
        registry.queries,
        greaterThan(0),
        reason: 'without voice mode the registry still gates the tool',
      );
    });
  });
}
