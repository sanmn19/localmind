import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/logger/app_logger.dart';
import '../../../core/models/enums.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/providers/storage_providers.dart';
import '../../chat/data/chat_api_error.dart';
import '../../chat/data/chat_service.dart';
import '../../chat/data/models/chat_parameters.dart';
import '../../chat/data/models/message.dart';
import '../../chat/providers/chat_service_providers.dart';
import '../../chat/providers/model_selection_providers.dart';
import '../../servers/data/models/server.dart';
import '../data/continuous_video_answer.dart';
import '../data/continuous_video_params.dart';
import '../data/continuous_video_prompt.dart';
import '../data/continuous_video_reply.dart';
import '../data/continuous_video_tap.dart';
import '../data/models/video_fact.dart';
import '../data/video_facts_history.dart';
import 'continuous_video_target_provider.dart';

final videoFactsHistoryProvider = Provider<VideoFactsHistory>((ref) {
  return VideoFactsHistory(
    directoryProvider: () => ref.read(storageDirectoryProvider.future),
  );
});

enum ContinuousVideoFrameOutcome {
  updated,
  unchanged,
  notReady,
  busy,
  skipped,
  failed,
}

class ContinuousVideoState {
  const ContinuousVideoState({
    this.caption,
    this.recentContext = const [],
    this.isAnalyzing = false,
    this.error,
  });

  final String? caption;

  /// Accepted `(intent, answer)` pairs from this session, oldest first.
  final List<ContinuousVideoContextItem> recentContext;
  final bool isAnalyzing;
  final String? error;

  ContinuousVideoState copyWith({
    String? caption,
    List<ContinuousVideoContextItem>? recentContext,
    bool? isAnalyzing,
    String? error,
    bool clearError = false,
    bool clearCaption = false,
  }) {
    return ContinuousVideoState(
      caption: clearCaption ? null : (caption ?? this.caption),
      recentContext: recentContext ?? this.recentContext,
      isAnalyzing: isAnalyzing ?? this.isAnalyzing,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

final continuousVideoProvider =
    NotifierProvider<ContinuousVideoNotifier, ContinuousVideoState>(
      ContinuousVideoNotifier.new,
    );

class ContinuousVideoNotifier extends Notifier<ContinuousVideoState> {
  int _generation = 0;
  bool _inFlight = false;
  StreamSubscription<ChatResponse>? _activeSubscription;
  ChatService? _activeService;
  Completer<ContinuousVideoFrameOutcome>? _activeCompletion;
  Completer<_RawReply>? _activeRawCompletion;

  @override
  ContinuousVideoState build() {
    ref.onDispose(_abortActive);
    return const ContinuousVideoState();
  }

  void startSession() {
    if (!ref.mounted) return;
    _abortActive();
    state = const ContinuousVideoState();
  }

  Future<void> endSession() async {
    _abortActive();
    if (ref.mounted && state.isAnalyzing) {
      state = state.copyWith(isAnalyzing: false);
    }
  }

  Future<ContinuousVideoFrameOutcome> analyzeFrame(
    Uint8List jpegBytes, {
    required String languageName,
    required String languageCode,
    ContinuousVideoTap? tap,
  }) {
    if (_inFlight) {
      return Future.value(ContinuousVideoFrameOutcome.skipped);
    }
    if (!ref.mounted) {
      return Future.value(ContinuousVideoFrameOutcome.skipped);
    }
    final target = ref.read(continuousVideoTargetProvider);
    if (!target.isReady ||
        target.server == null ||
        target.effectiveModelId == null) {
      return Future.value(ContinuousVideoFrameOutcome.notReady);
    }
    final server = target.server!;
    final onDeviceBusy = ref
        .read(activeGenerationsProvider)
        .values
        .any((generation) => generation.isOnDevice);
    if (server.isOnDevice && onDeviceBusy) {
      return Future.value(ContinuousVideoFrameOutcome.busy);
    }
    final service = ref.read(chatServiceFactoryProvider)(server);
    if (service == null) {
      return Future.value(ContinuousVideoFrameOutcome.notReady);
    }

    final settings = ref.read(settingsProvider);
    final params = buildContinuousVideoParams(
      model: target.model,
      settings: settings,
    );
    final recentContext = List<ContinuousVideoContextItem>.unmodifiable(
      state.recentContext,
    );
    final history = ref.read(videoFactsHistoryProvider);
    final requestId = ++_generation;
    _inFlight = true;
    state = state.copyWith(isAnalyzing: true, clearError: true);

    final completion = Completer<ContinuousVideoFrameOutcome>();
    _activeCompletion = completion;
    unawaited(
      _runFrame(
        requestId: requestId,
        server: server,
        effectiveModelId: target.effectiveModelId!,
        service: service,
        params: params,
        jpegBytes: jpegBytes,
        languageName: languageName,
        languageCode: languageCode,
        tap: tap,
        recentContext: recentContext,
        history: history,
        completion: completion,
      ),
    );
    return completion.future;
  }

  Future<void> _runFrame({
    required int requestId,
    required Server server,
    required String effectiveModelId,
    required ChatService service,
    required ChatParameters params,
    required Uint8List jpegBytes,
    required String languageName,
    required String languageCode,
    required ContinuousVideoTap? tap,
    required List<ContinuousVideoContextItem> recentContext,
    required VideoFactsHistory history,
    required Completer<ContinuousVideoFrameOutcome> completion,
  }) async {
    Directory? tempDirectory;
    StreamSubscription<ChatResponse>? subscription;
    try {
      tempDirectory = await Directory.systemTemp.createTemp('localmind_cv_');
      if (!_isCurrent(requestId)) return;
      final framePath =
          '${tempDirectory.path}${Platform.pathSeparator}frame.jpg';
      await File(framePath).writeAsBytes(jpegBytes, flush: true);
      if (!_isCurrent(requestId)) return;

      final now = DateTime.now();
      final messages = <Message>[
        Message(
          id: 'continuous-video-system-$requestId',
          conversationId: 'continuous-video',
          role: MessageRole.system,
          content: buildContinuousVideoSystemPrompt(
            languageName: languageName,
            languageCode: languageCode,
          ),
          createdAt: now,
        ),
        Message(
          id: 'continuous-video-user-$requestId',
          conversationId: 'continuous-video',
          role: MessageRole.user,
          content: buildContinuousVideoUserMessage(
            recentContext: recentContext,
            tap: tap,
          ),
          createdAt: now,
          attachmentPaths: [framePath],
        ),
      ];

      final rawCompletion = Completer<_RawReply>();
      final buffer = StringBuffer();
      _activeService = service;
      _activeRawCompletion = rawCompletion;
      subscription = service
          .sendMessage(
            server: server,
            modelId: effectiveModelId,
            messages: messages,
            params: params,
          )
          .listen(
            (response) {
              if (!_isCurrent(requestId) || rawCompletion.isCompleted) return;
              switch (response.type) {
                case ChatResponseType.message:
                  if (response.content != null) buffer.write(response.content);
                case ChatResponseType.error:
                case ChatResponseType.timeoutError:
                  rawCompletion.complete(
                    _RawReply.error(_friendlyError(response.content)),
                  );
                case ChatResponseType.done:
                  rawCompletion.complete(_RawReply.ok(buffer.toString()));
                case ChatResponseType.reasoning:
                case ChatResponseType.toolCall:
                case ChatResponseType.invalidToolCall:
                case ChatResponseType.processing:
                  break;
              }
            },
            onError: (Object error, StackTrace stackTrace) {
              if (!_isCurrent(requestId) || rawCompletion.isCompleted) return;
              rawCompletion.complete(_RawReply.error(error.toString()));
            },
            onDone: () {
              if (!_isCurrent(requestId) || rawCompletion.isCompleted) return;
              rawCompletion.complete(_RawReply.ok(buffer.toString()));
            },
            cancelOnError: true,
          );
      _activeSubscription = subscription;

      final reply = await rawCompletion.future;
      if (!_isCurrent(requestId) || reply.cancelled) return;
      await subscription.cancel();
      if (!_isCurrent(requestId) || !ref.mounted) return;
      if (identical(_activeSubscription, subscription)) {
        _activeRawCompletion = null;
        _activeSubscription = null;
        _activeService = null;
      }

      if (reply.error != null) {
        _failFrame(requestId, completion, reply.error!);
        return;
      }
      final raw = reply.content ?? '';
      final parsedReply = parseContinuousVideoReply(raw);
      if (isContinuousVideoNoChange(raw) ||
          isContinuousVideoNoChange(parsedReply.answer)) {
        _completeUnchanged(requestId, completion);
        return;
      }
      final sanitized = sanitizeContinuousVideoAnswer(parsedReply.answer);
      if (sanitized.isEmpty) {
        _failFrame(requestId, completion, 'Empty response');
        return;
      }
      final previousCaption = recentContext.isEmpty
          ? state.caption
          : recentContext.last.caption;
      if (previousCaption != null && _sameCaption(previousCaption, sanitized)) {
        _completeUnchanged(requestId, completion);
        return;
      }

      final nextContext = [
        ...recentContext,
        ContinuousVideoContextItem(
          intent: parsedReply.intent,
          caption: sanitized,
        ),
      ];
      final boundedContext = nextContext.length > continuousVideoMaxContextItems
          ? nextContext.sublist(
              nextContext.length - continuousVideoMaxContextItems,
            )
          : nextContext;
      state = state.copyWith(
        caption: sanitized,
        recentContext: List.unmodifiable(boundedContext),
        isAnalyzing: false,
        clearError: true,
      );
      final fact = VideoFact(
        capturedAt: DateTime.now().toUtc(),
        caption: sanitized,
        languageCode: languageCode,
        serverId: server.id,
        modelId: effectiveModelId,
        source: tap == null ? VideoFactSource.auto : VideoFactSource.tap,
        intent: parsedReply.intent,
        tapX: tap?.x,
        tapY: tap?.y,
      );
      try {
        await history.append(fact);
      } catch (error) {
        Log.warning('Continuous video history append failed: $error');
      }
      _finishRequest(requestId);
      if (!completion.isCompleted) {
        completion.complete(ContinuousVideoFrameOutcome.updated);
      }
    } catch (error) {
      if (_isCurrent(requestId) && !completion.isCompleted) {
        _failFrame(requestId, completion, error.toString());
      }
    } finally {
      if (subscription != null) {
        unawaited(subscription.cancel());
      }
      if (tempDirectory != null) {
        try {
          await tempDirectory.delete(recursive: true);
        } catch (_) {}
      }
      if (requestId == _generation) {
        _inFlight = false;
        _activeCompletion = null;
        _activeRawCompletion = null;
        _activeSubscription = null;
        _activeService = null;
        if (ref.mounted && state.isAnalyzing) {
          state = state.copyWith(isAnalyzing: false);
        }
      }
    }
  }

  void _completeUnchanged(
    int requestId,
    Completer<ContinuousVideoFrameOutcome> completion,
  ) {
    if (!_isCurrent(requestId)) return;
    state = state.copyWith(isAnalyzing: false, clearError: true);
    _finishRequest(requestId);
    if (!completion.isCompleted) {
      completion.complete(ContinuousVideoFrameOutcome.unchanged);
    }
  }

  void _failFrame(
    int requestId,
    Completer<ContinuousVideoFrameOutcome> completion,
    String message,
  ) {
    if (!_isCurrent(requestId)) return;
    Log.warning('Continuous video frame failed: $message');
    state = state.copyWith(isAnalyzing: false, error: message);
    _finishRequest(requestId);
    if (!completion.isCompleted) {
      completion.complete(ContinuousVideoFrameOutcome.failed);
    }
  }

  void _finishRequest(int requestId) {
    if (requestId != _generation) return;
    _inFlight = false;
    _activeCompletion = null;
    _activeRawCompletion = null;
    _activeSubscription = null;
    _activeService = null;
  }

  bool _isCurrent(int requestId) => requestId == _generation;

  void _abortActive() {
    _generation++;
    _inFlight = false;
    final completion = _activeCompletion;
    _activeCompletion = null;
    if (completion != null && !completion.isCompleted) {
      completion.complete(ContinuousVideoFrameOutcome.skipped);
    }
    final rawCompletion = _activeRawCompletion;
    _activeRawCompletion = null;
    if (rawCompletion != null && !rawCompletion.isCompleted) {
      rawCompletion.complete(const _RawReply.cancelled());
    }
    final subscription = _activeSubscription;
    _activeSubscription = null;
    if (subscription != null) {
      unawaited(subscription.cancel());
    }
    final service = _activeService;
    _activeService = null;
    if (service != null) {
      service.cancelStream();
    }
  }

  static String _friendlyError(String? raw) {
    final parsed = ChatApiError.tryParse(raw);
    final message = (parsed?.message ?? raw ?? 'Unknown error').trim();
    return message.isEmpty ? 'Unknown error' : message;
  }

  static bool _sameCaption(String first, String second) {
    return _normalizeCaption(first) == _normalizeCaption(second);
  }

  static String _normalizeCaption(String value) {
    return value
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAll(RegExp(r'[.!?。！？…]+$'), '')
        .trim();
  }
}

class _RawReply {
  const _RawReply.ok(this.content) : error = null, cancelled = false;
  const _RawReply.error(this.error) : content = null, cancelled = false;
  const _RawReply.cancelled() : content = null, error = null, cancelled = true;

  final String? content;
  final String? error;
  final bool cancelled;
}
