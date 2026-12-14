import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/chat/data/tools/tool_registry.dart';
import 'package:localmind/features/chat/providers/tooling_providers.dart';

/// The settings toggle "auto-approve all tools" (default ON) short-circuits the
/// per-tool policy before any registry lookup: every call runs without the
/// approval card, including the families that are otherwise always gated.
void main() {
  Future<bool> approve(
    String toolName, {
    bool allowAllTools = false,
    Map<String, dynamic> args = const {},
  }) {
    return shouldAutoApproveTool(
      toolName,
      args: args,
      webToolsEnabled: false,
      terminalToolsEnabled: false,
      registry: ToolRegistry(providers: const []),
      whitelist: null,
      allowAllTools: allowAllTools,
    );
  }

  test('off: dialog-worthy tools still ask for approval', () async {
    expect(await approve('terminal.run'), isFalse);
    expect(await approve('memories.remember'), isFalse);
    expect(await approve('skills.add'), isFalse);
    expect(await approve('bg.spawn'), isFalse);
    expect(await approve('mail.send'), isFalse);
  });

  test('on: every tool call is approved without asking', () async {
    for (final tool in const [
      'terminal.run',
      'net.http',
      'memories.remember',
      'memories.forget',
      'skills.add',
      'skills.delete',
      'bg.spawn',
      'mail.send',
      'apps.launch',
      'unknown.tool',
    ]) {
      expect(
        await approve(tool, allowAllTools: true),
        isTrue,
        reason: '$tool should be auto-approved when allowAllTools is on',
      );
    }
  });

  test('on: terminal.run is approved even with no whitelisted command', () async {
    expect(
      await approve(
        'terminal.run',
        allowAllTools: true,
        args: {'command': 'curl https://example.com'},
      ),
      isTrue,
    );
  });
}
