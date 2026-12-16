import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/core/models/enums.dart';
import 'package:localmind/features/chat/data/models/message.dart';
import 'package:localmind/features/chat/providers/chat_notifier.dart';
import 'package:localmind/features/voice_mode/data/voice_chat_gateway.dart';
import 'package:localmind/features/voice_mode/providers/voice_session_providers.dart';

void main() {
  final gatewayProvider = Provider<VoiceChatGateway>(
    (ref) => ChatVoiceGateway(ref),
  );

  ProviderContainer buildContainer(_FakeChatNotifier chat) {
    return ProviderContainer(
      overrides: [chatProvider.overrideWith(() => chat)],
    );
  }

  test('emits only new text, including each tool-round message once', () async {
    final chat = _FakeChatNotifier();
    final container = buildContainer(chat);
    addTearDown(container.dispose);

    final deltas = <String>[];
    final done = Completer<void>();
    container
        .read(gatewayProvider)
        .send('weather')
        .listen(deltas.add, onDone: done.complete);
    await _flush();

    chat.append('m1', 'Checking.');
    await _flush();
    chat.append('m1', 'Checking. One moment.');
    await _flush();
    // A tool round finalises m1 and continues on a new message id.
    chat.append('m2', 'The answer is 4.');
    await _flush();
    chat.finish();
    await done.future;

    expect(deltas, ['Checking.', ' One moment.', 'The answer is 4.']);
  });

  test(
    'emits the finalised tail once when streaming stopped mid-answer',
    () async {
      final chat = _FakeChatNotifier();
      final container = buildContainer(chat);
      addTearDown(container.dispose);

      final deltas = <String>[];
      final done = Completer<void>();
      container
          .read(gatewayProvider)
          .send('weather')
          .listen(deltas.add, onDone: done.complete);
      await _flush();

      // The last streaming snapshot is a partial token; the finalised message in
      // allMessages carries the rest because the UI timer was cancelled first.
      chat.append('m1', 'The answer is');
      await _flush();
      chat.finalize('m1', 'The answer is 4.');
      await done.future;

      expect(deltas, ['The answer is', ' 4.']);
      expect(deltas.join(), 'The answer is 4.');
    },
  );

  test('does not complete on the pre-send idle state', () async {
    final chat = _FakeChatNotifier(gateSend: true);
    final container = buildContainer(chat);
    addTearDown(container.dispose);

    final deltas = <String>[];
    var completed = false;
    container
        .read(gatewayProvider)
        .send('weather')
        .listen(deltas.add, onDone: () => completed = true);
    await _flush();

    // sendMessage has not started streaming yet; the session must keep waiting.
    expect(completed, isFalse);

    chat.releaseSend();
    await _flush();
    chat.append('m1', 'Sunny.');
    await _flush();
    chat.finish();
    await _flush();

    expect(completed, isTrue);
    expect(deltas, ['Sunny.']);
  });

  test('surfaces a refused turn as a stream error', () async {
    final chat = _FakeChatNotifier(refuse: true);
    final container = buildContainer(chat);
    addTearDown(container.dispose);

    final errors = <Object>[];
    final done = Completer<void>();
    container
        .read(gatewayProvider)
        .send('weather')
        .listen((delta) {}, onError: errors.add, onDone: done.complete);
    await done.future;

    expect(errors, isNotEmpty);
  });
}

Future<void> _flush() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

Message _message(String id, String content) => Message(
  id: id,
  conversationId: 'conversation',
  role: MessageRole.assistant,
  content: content,
  createdAt: DateTime.utc(2026, 12, 5),
);

class _FakeChatNotifier extends ChatNotifier {
  _FakeChatNotifier({this.gateSend = false, this.refuse = false});

  final bool gateSend;
  final bool refuse;
  Completer<void>? _gate;

  @override
  ChatState build() => const ChatState();

  @override
  Future<void> sendMessage(String content, {List<File>? attachments}) async {
    if (refuse) {
      state = state.copyWith(errorMessage: 'No server connected');
      return;
    }
    if (gateSend) {
      _gate = Completer<void>();
      await _gate!.future;
    }
    state = ChatState(isStreaming: true, streamingMessage: _message('m1', ''));
  }

  void releaseSend() => _gate?.complete();

  void append(String id, String content) {
    state = state.copyWith(streamingMessage: _message(id, content));
  }

  void finalize(String id, String content) {
    state = state.copyWith(
      allMessages: [_message(id, content)],
      isStreaming: false,
      clearStreaming: true,
    );
  }

  void finish({String? error}) {
    state = state.copyWith(
      isStreaming: false,
      clearStreaming: true,
      errorMessage: error,
    );
  }

  @override
  Future<void> cancelStream() async {
    state = state.copyWith(isStreaming: false, clearStreaming: true);
  }
}
