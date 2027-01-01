import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/core/models/enums.dart';
import 'package:localmind/core/providers/app_providers.dart';
import 'package:localmind/features/chat/data/chat_api_error.dart';
import 'package:localmind/features/chat/data/chat_service.dart';
import 'package:localmind/features/chat/data/models/chat_parameters.dart';
import 'package:localmind/features/chat/data/models/mcp_integration.dart';
import 'package:localmind/features/chat/data/models/message.dart';
import 'package:localmind/features/chat/data/tools/tool_definition.dart';
import 'package:localmind/features/chat/providers/chat_providers.dart';
import 'package:localmind/features/continuous_video/data/continuous_video_target.dart';
import 'package:localmind/features/continuous_video/data/continuous_video_tap.dart';
import 'package:localmind/features/continuous_video/data/models/video_fact.dart';
import 'package:localmind/features/continuous_video/data/video_facts_history.dart';
import 'package:localmind/features/continuous_video/providers/continuous_video_providers.dart';
import 'package:localmind/features/continuous_video/providers/continuous_video_target_provider.dart';
import 'package:localmind/features/models/data/models/model_info.dart';
import 'package:localmind/features/servers/data/models/server.dart';
import 'package:localmind/features/settings/data/models/app_settings.dart';

Server _remoteServer() => Server(
  id: 's1',
  name: 'Server',
  type: ServerType.openAICompatible,
  host: '127.0.0.1',
  port: 8080,
  createdAt: DateTime.utc(2026),
  lastConnectedAt: DateTime.utc(2026),
  status: ConnectionStatus.connected,
);

Server _onDeviceServer() => Server(
  id: 'on-device',
  name: 'On-Device',
  type: ServerType.onDevice,
  host: '',
  port: 0,
  createdAt: DateTime.utc(2026),
  lastConnectedAt: DateTime.utc(2026),
  status: ConnectionStatus.connected,
);

ModelInfo _visionModel({String serverId = 's1'}) => ModelInfo(
  id: 'vision',
  name: 'Vision',
  serverType: serverId == 'on-device'
      ? ServerType.onDevice
      : ServerType.openAICompatible,
  serverId: serverId,
  supportsVision: true,
);

ContinuousVideoTarget _readyTarget({Server? server, ModelInfo? model}) {
  final resolvedServer = server ?? _remoteServer();
  final resolvedModel = model ?? _visionModel(serverId: resolvedServer.id);
  return ContinuousVideoTarget(
    server: resolvedServer,
    model: resolvedModel,
    effectiveModelId: resolvedModel.id,
    modelLabel: resolvedModel.displayName,
    issue: ContinuousVideoTargetIssue.none,
  );
}

ProviderContainer _container({
  required _FakeChatService fake,
  required _RecordingFactsHistory history,
  ContinuousVideoTarget? target,
}) {
  return ProviderContainer(
    overrides: [
      chatServiceFactoryProvider.overrideWithValue((_) => fake),
      continuousVideoTargetProvider.overrideWithValue(target ?? _readyTarget()),
      videoFactsHistoryProvider.overrideWithValue(history),
      settingsProvider.overrideWith(_TestSettingsNotifier.new),
    ],
  );
}

class _TestSettingsNotifier extends SettingsNotifier {
  @override
  AppSettings build() => AppSettings(
    resumeLastChat: false,
    mcpEnabled: false,
    newChatMcpEnabled: false,
  );
}

class _RecordingFactsHistory extends VideoFactsHistory {
  _RecordingFactsHistory()
    : super(directoryProvider: () async => Directory.systemTemp);

  final facts = <VideoFact>[];

  @override
  Future<void> append(VideoFact fact) async {
    facts.add(fact);
  }
}

class _Call {
  _Call({
    required this.modelId,
    required this.messages,
    required this.params,
    required this.integrations,
    required this.tools,
    required this.frameExistedDuringCall,
  });

  final String modelId;
  final List<Message> messages;
  final ChatParameters params;
  final List<McpIntegration>? integrations;
  final List<ToolDefinition>? tools;
  final bool frameExistedDuringCall;
}

class _FakeReply {
  _FakeReply.message(this.reply, {this.gated = false, this.hangCancel = false})
    : error = null;
  _FakeReply.error(this.error)
    : reply = null,
      gated = false,
      hangCancel = false;

  final String? reply;
  final String? error;
  final bool gated;
  final bool hangCancel;
}

class _FakeChatService implements ChatService {
  final calls = <_Call>[];
  final started = Completer<void>();
  final cancelStarted = Completer<void>();
  final _queue = <_FakeReply>[];
  Completer<void>? _gate;
  Completer<void>? _hangingCancelGate;
  int cancelCount = 0;

  void enqueueReply(String text) => _queue.add(_FakeReply.message(text));
  void enqueueError(String content) => _queue.add(_FakeReply.error(content));
  void enqueueGatedReply(String text) =>
      _queue.add(_FakeReply.message(text, gated: true));
  void enqueueReplyWithHangingCancel(String text) =>
      _queue.add(_FakeReply.message(text, hangCancel: true));

  void release() {
    final gate = _gate;
    if (gate != null && !gate.isCompleted) gate.complete();
  }

  void releaseHangingCancel() {
    final gate = _hangingCancelGate;
    if (gate != null && !gate.isCompleted) gate.complete();
  }

  @override
  Stream<ChatResponse> sendMessage({
    required Server server,
    required String modelId,
    required List<Message> messages,
    required ChatParameters params,
    List<McpIntegration>? integrations,
    List<ToolDefinition>? tools,
    bool continueGeneration = false,
  }) {
    final current = _queue.isEmpty
        ? _FakeReply.message('')
        : _queue.removeAt(0);
    final paths = messages.last.attachmentPaths;
    final framePath = paths != null && paths.isNotEmpty ? paths.first : null;
    calls.add(
      _Call(
        modelId: modelId,
        messages: messages,
        params: params,
        integrations: integrations,
        tools: tools,
        frameExistedDuringCall:
            framePath != null && File(framePath).existsSync(),
      ),
    );
    if (!started.isCompleted) started.complete();
    if (current.hangCancel) {
      final gate = Completer<void>();
      _hangingCancelGate = gate;
      late StreamController<ChatResponse> controller;
      controller = StreamController<ChatResponse>(
        onListen: () {
          controller.add(
            ChatResponse(
              type: ChatResponseType.message,
              content: current.reply,
            ),
          );
          controller.add(const ChatResponse(type: ChatResponseType.done));
        },
        onCancel: () async {
          if (!cancelStarted.isCompleted) cancelStarted.complete();
          await gate.future;
          await controller.close();
        },
      );
      return controller.stream;
    }
    return _scriptedReply(current);
  }

  Stream<ChatResponse> _scriptedReply(_FakeReply current) async* {
    if (current.gated) {
      _gate = Completer<void>();
      await _gate!.future;
    }
    if (current.error != null) {
      yield ChatResponse(type: ChatResponseType.error, content: current.error);
      return;
    }
    yield ChatResponse(type: ChatResponseType.message, content: current.reply);
    yield const ChatResponse(type: ChatResponseType.done);
  }

  @override
  void cancelStream() {
    cancelCount++;
    release();
  }
}

Future<ContinuousVideoFrameOutcome> _send(
  ContinuousVideoNotifier notifier, {
  ContinuousVideoTap? tap,
}) => notifier.analyzeFrame(
  Uint8List.fromList([1, 2, 3]),
  languageName: 'English',
  languageCode: 'en',
  tap: tap,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'sends transient messages, shows one sentence, and appends a fact',
    () async {
      final fake = _FakeChatService()
        ..enqueueReply(
          'A medium croissant is about 230 kcal. It costs 3 euros.',
        );
      final history = _RecordingFactsHistory();
      final container = _container(fake: fake, history: history);
      addTearDown(container.dispose);
      final notifier = container.read(continuousVideoProvider.notifier)
        ..startSession();

      final outcome = await _send(notifier);

      expect(outcome, ContinuousVideoFrameOutcome.updated);
      expect(
        container.read(continuousVideoProvider).caption,
        'A medium croissant is about 230 kcal.',
      );
      final call = fake.calls.single;
      expect(call.modelId, 'vision');
      expect(call.params.maxTokens, 160);
      expect(call.integrations, isNull);
      expect(call.tools, isNull);
      expect(call.messages.first.role, MessageRole.system);
      expect(call.messages.first.content, contains('English (en)'));
      expect(call.messages.last.role, MessageRole.user);
      expect(call.messages.last.content, contains('can already see the image'));
      expect(call.messages.last.content, isNot(contains('What is this?')));
      final framePath = call.messages.last.attachmentPaths!.single;
      expect(framePath, endsWith('frame.jpg'));
      expect(call.frameExistedDuringCall, isTrue);
      expect(File(framePath).existsSync(), isFalse);
      expect(history.facts, hasLength(1));
      expect(
        history.facts.single.caption,
        'A medium croissant is about 230 kcal.',
      );
      expect(history.facts.single.source, VideoFactSource.auto);
      expect(history.facts.single.modelId, 'vision');
      expect(history.facts.single.languageCode, 'en');
    },
  );

  test(
    'frame-derived intent is stored, hidden, and rolled into the next request',
    () async {
      final fake = _FakeChatService()
        ..enqueueReply(
          'INTENT: estimate calories for a pastry\n'
          'ANSWER: A medium croissant is about 230 kcal. It costs 3 euros.',
        )
        ..enqueueReply('INTENT: none\nANSWER: NO_CHANGE');
      final history = _RecordingFactsHistory();
      final container = _container(fake: fake, history: history);
      addTearDown(container.dispose);
      final notifier = container.read(continuousVideoProvider.notifier)
        ..startSession();

      expect(await _send(notifier), ContinuousVideoFrameOutcome.updated);
      final state = container.read(continuousVideoProvider);
      expect(state.caption, 'A medium croissant is about 230 kcal.');
      expect(state.recentContext, hasLength(1));
      expect(
        state.recentContext.single.intent,
        'estimate calories for a pastry',
      );
      expect(
        state.recentContext.single.caption,
        'A medium croissant is about 230 kcal.',
      );
      expect(history.facts.single.intent, 'estimate calories for a pastry');

      expect(await _send(notifier), ContinuousVideoFrameOutcome.unchanged);
      expect(history.facts, hasLength(1));
      final secondUser = fake.calls[1].messages.last.content;
      expect(secondUser, contains('Recent context (oldest to newest):'));
      expect(
        secondUser,
        contains(
          '1. INTENT: estimate calories for a pastry | ANSWER: A medium croissant is about 230 kcal.',
        ),
      );
      expect(secondUser, contains('INTENT: none'));
      expect(secondUser, contains('ANSWER: NO_CHANGE'));
    },
  );

  test('rolling intent context keeps only the three newest answers', () async {
    final fake = _FakeChatService();
    for (var i = 1; i <= 5; i++) {
      fake.enqueueReply('INTENT: need $i\nANSWER: Answer number $i.');
    }
    final history = _RecordingFactsHistory();
    final container = _container(fake: fake, history: history);
    addTearDown(container.dispose);
    final notifier = container.read(continuousVideoProvider.notifier)
      ..startSession();

    for (var i = 1; i <= 5; i++) {
      expect(await _send(notifier), ContinuousVideoFrameOutcome.updated);
    }
    final state = container.read(continuousVideoProvider);
    expect(state.recentContext.map((item) => item.intent).toList(), [
      'need 3',
      'need 4',
      'need 5',
    ]);
    final fifthUser = fake.calls[4].messages.last.content;
    expect(fifthUser, contains('1. INTENT: need 2 | ANSWER: Answer number 2.'));
    expect(fifthUser, contains('3. INTENT: need 4 | ANSWER: Answer number 4.'));
    expect(fifthUser, isNot(contains('INTENT: need 1')));
  });

  test(
    'NO_CHANGE keeps the caption and skips history, then sends previous caption',
    () async {
      final fake = _FakeChatService()
        ..enqueueReply('A croissant is about 230 kcal.')
        ..enqueueReply('NO_CHANGE');
      final history = _RecordingFactsHistory();
      final container = _container(fake: fake, history: history);
      addTearDown(container.dispose);
      final notifier = container.read(continuousVideoProvider.notifier)
        ..startSession();

      expect(await _send(notifier), ContinuousVideoFrameOutcome.updated);
      expect(await _send(notifier), ContinuousVideoFrameOutcome.unchanged);
      expect(
        container.read(continuousVideoProvider).caption,
        'A croissant is about 230 kcal.',
      );
      expect(history.facts, hasLength(1));
      final secondUser = fake.calls[1].messages.last.content;
      expect(
        secondUser,
        contains(
          '1. INTENT: not provided | ANSWER: A croissant is about 230 kcal.',
        ),
      );
      expect(secondUser, contains('INTENT: none'));
      expect(secondUser, contains('ANSWER: NO_CHANGE'));
    },
  );

  test(
    'tap forces a focused request, replaces the caption, and logs tap metadata',
    () async {
      final fake = _FakeChatService()
        ..enqueueReply('A croissant is about 230 kcal.')
        ..enqueueReply('The almond croissant on the left is about 310 kcal.');
      final history = _RecordingFactsHistory();
      final container = _container(fake: fake, history: history);
      addTearDown(container.dispose);
      final notifier = container.read(continuousVideoProvider.notifier)
        ..startSession();
      await _send(notifier);

      final outcome = await _send(
        notifier,
        tap: const ContinuousVideoTap(x: 0.25, y: 0.75),
      );

      expect(outcome, ContinuousVideoFrameOutcome.updated);
      expect(
        container.read(continuousVideoProvider).caption,
        'The almond croissant on the left is about 310 kcal.',
      );
      final tapUser = fake.calls[1].messages.last.content;
      expect(tapUser, contains('user tapped at (25%, 75%)'));
      expect(tapUser, contains('do not reply NO_CHANGE'));
      expect(history.facts, hasLength(2));
      final fact = history.facts.last;
      expect(fact.source, VideoFactSource.tap);
      expect(fact.tapX, 0.25);
      expect(fact.tapY, 0.75);
    },
  );

  test('a bold NO_CHANGE reply keeps the caption and writes nothing', () async {
    final fake = _FakeChatService()
      ..enqueueReply('A croissant is about 230 kcal.')
      ..enqueueReply('**NO_CHANGE**');
    final history = _RecordingFactsHistory();
    final container = _container(fake: fake, history: history);
    addTearDown(container.dispose);
    final notifier = container.read(continuousVideoProvider.notifier)
      ..startSession();

    expect(await _send(notifier), ContinuousVideoFrameOutcome.updated);
    expect(await _send(notifier), ContinuousVideoFrameOutcome.unchanged);
    expect(
      container.read(continuousVideoProvider).caption,
      'A croissant is about 230 kcal.',
    );
    expect(history.facts, hasLength(1));
  });

  test(
    'tap returning NO_CHANGE keeps the caption and writes nothing',
    () async {
      final fake = _FakeChatService()
        ..enqueueReply('A croissant is about 230 kcal.')
        ..enqueueReply('NO_CHANGE');
      final history = _RecordingFactsHistory();
      final container = _container(fake: fake, history: history);
      addTearDown(container.dispose);
      final notifier = container.read(continuousVideoProvider.notifier)
        ..startSession();
      await _send(notifier);

      final outcome = await _send(
        notifier,
        tap: const ContinuousVideoTap(x: 0.25, y: 0.75),
      );
      expect(outcome, ContinuousVideoFrameOutcome.unchanged);
      expect(
        container.read(continuousVideoProvider).caption,
        'A croissant is about 230 kcal.',
      );
      expect(history.facts, hasLength(1));
    },
  );

  test('identical caption is unchanged and not appended', () async {
    final fake = _FakeChatService()
      ..enqueueReply('A croissant is about 230 kcal.')
      ..enqueueReply('A croissant is about 230 kcal');
    final history = _RecordingFactsHistory();
    final container = _container(fake: fake, history: history);
    addTearDown(container.dispose);
    final notifier = container.read(continuousVideoProvider.notifier)
      ..startSession();

    expect(await _send(notifier), ContinuousVideoFrameOutcome.updated);
    expect(await _send(notifier), ContinuousVideoFrameOutcome.unchanged);
    expect(history.facts, hasLength(1));
  });

  test('notReady sends nothing and writes no history', () async {
    final fake = _FakeChatService();
    final history = _RecordingFactsHistory();
    final container = _container(
      fake: fake,
      history: history,
      target: const ContinuousVideoTarget(
        server: null,
        model: null,
        effectiveModelId: null,
        modelLabel: 'No model',
        issue: ContinuousVideoTargetIssue.activeModelNoVision,
      ),
    );
    addTearDown(container.dispose);
    final notifier = container.read(continuousVideoProvider.notifier)
      ..startSession();

    expect(await _send(notifier), ContinuousVideoFrameOutcome.notReady);
    expect(fake.calls, isEmpty);
    expect(history.facts, isEmpty);
  });

  test('remote background generations do not block on-device video', () async {
    final fake = _FakeChatService()
      ..enqueueReply('A croissant is about 230 kcal.');
    final history = _RecordingFactsHistory();
    final container = _container(
      fake: fake,
      history: history,
      target: _readyTarget(
        server: _onDeviceServer(),
        model: _visionModel(serverId: 'on-device'),
      ),
    );
    addTearDown(container.dispose);
    container.read(activeGenerationsProvider.notifier).set({
      'chat-1': const ActiveGeneration(
        conversationId: 'chat-1',
        isOnDevice: false,
      ),
    });
    final notifier = container.read(continuousVideoProvider.notifier)
      ..startSession();

    expect(await _send(notifier), ContinuousVideoFrameOutcome.updated);
    expect(fake.calls, hasLength(1));
  });

  test(
    'a reply finishing during cancel cannot update the new session',
    () async {
      final fake = _FakeChatService()
        ..enqueueReplyWithHangingCancel('A late croissant is 230 kcal.');
      final history = _RecordingFactsHistory();
      final container = _container(fake: fake, history: history);
      addTearDown(container.dispose);
      final notifier = container.read(continuousVideoProvider.notifier)
        ..startSession();

      final pending = _send(notifier);
      await fake.cancelStarted.future;
      await notifier.endSession();
      notifier.startSession();
      fake.releaseHangingCancel();

      expect(await pending, ContinuousVideoFrameOutcome.skipped);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(container.read(continuousVideoProvider).caption, isNull);
      expect(history.facts, isEmpty);
    },
  );

  test('returns busy while an on-device chat generation is active', () async {
    final fake = _FakeChatService();
    final history = _RecordingFactsHistory();
    final container = _container(
      fake: fake,
      history: history,
      target: _readyTarget(
        server: _onDeviceServer(),
        model: _visionModel(serverId: 'on-device'),
      ),
    );
    addTearDown(container.dispose);
    container.read(activeGenerationsProvider.notifier).set({
      'chat-1': const ActiveGeneration(
        conversationId: 'chat-1',
        isOnDevice: true,
      ),
    });
    final notifier = container.read(continuousVideoProvider.notifier)
      ..startSession();

    expect(await _send(notifier), ContinuousVideoFrameOutcome.busy);
    expect(fake.calls, isEmpty);
    expect(history.facts, isEmpty);
  });

  test('a second frame while one is in flight is skipped', () async {
    final fake = _FakeChatService()
      ..enqueueGatedReply('A croissant is about 230 kcal.');
    final history = _RecordingFactsHistory();
    final container = _container(fake: fake, history: history);
    addTearDown(container.dispose);
    final notifier = container.read(continuousVideoProvider.notifier)
      ..startSession();

    final first = _send(notifier);
    await fake.started.future;
    expect(await _send(notifier), ContinuousVideoFrameOutcome.skipped);
    fake.release();
    expect(await first, ContinuousVideoFrameOutcome.updated);
    expect(fake.calls, hasLength(1));
    expect(history.facts, hasLength(1));
  });

  test(
    'endSession cancels, returns skipped, and ignores a late answer',
    () async {
      final fake = _FakeChatService()
        ..enqueueGatedReply('A late croissant is 230 kcal.');
      final history = _RecordingFactsHistory();
      final container = _container(fake: fake, history: history);
      addTearDown(container.dispose);
      final notifier = container.read(continuousVideoProvider.notifier)
        ..startSession();

      final pending = _send(notifier);
      await fake.started.future;
      await notifier.endSession();

      expect(fake.cancelCount, 1);
      expect(container.read(continuousVideoProvider).isAnalyzing, isFalse);
      expect(await pending, ContinuousVideoFrameOutcome.skipped);
      fake.release();
      await Future<void>.delayed(Duration.zero);
      expect(container.read(continuousVideoProvider).caption, isNull);
      expect(history.facts, isEmpty);
    },
  );

  test('an error keeps the caption and a later success clears it', () async {
    final fake = _FakeChatService()
      ..enqueueReply('A croissant is about 230 kcal.')
      ..enqueueError(ChatApiError(message: 'server busy').encode())
      ..enqueueReply('This is a croissant. More words.');
    final history = _RecordingFactsHistory();
    final container = _container(fake: fake, history: history);
    addTearDown(container.dispose);
    final notifier = container.read(continuousVideoProvider.notifier)
      ..startSession();

    expect(await _send(notifier), ContinuousVideoFrameOutcome.updated);
    expect(await _send(notifier), ContinuousVideoFrameOutcome.failed);
    final failedState = container.read(continuousVideoProvider);
    expect(failedState.error, 'server busy');
    expect(failedState.caption, 'A croissant is about 230 kcal.');
    expect(history.facts, hasLength(1));

    expect(await _send(notifier), ContinuousVideoFrameOutcome.updated);
    final recovered = container.read(continuousVideoProvider);
    expect(recovered.caption, 'This is a croissant.');
    expect(recovered.error, isNull);
    expect(history.facts, hasLength(2));
  });

  test('startSession resets caption and error', () async {
    final fake = _FakeChatService()
      ..enqueueReply('A croissant is about 230 kcal.');
    final history = _RecordingFactsHistory();
    final container = _container(fake: fake, history: history);
    addTearDown(container.dispose);
    final notifier = container.read(continuousVideoProvider.notifier)
      ..startSession();
    await _send(notifier);

    notifier.startSession();
    final state = container.read(continuousVideoProvider);
    expect(state.caption, isNull);
    expect(state.recentContext, isEmpty);
    expect(state.error, isNull);
    expect(state.isAnalyzing, isFalse);
  });
}
