import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/logger/app_logger.dart';
import '../data/voice_model_catalog.dart';
import 'voice_session_providers.dart';

/// Per-model install state shown by the voice model manager.
@immutable
class VoiceModelManagerState {
  const VoiceModelManagerState({
    this.installed = const {},
    this.progress = const {},
    this.errors = const {},
    this.loading = true,
  });

  /// Whether each model passed the downloader's size and digest checks.
  final Map<VoiceModelId, bool> installed;

  /// In-flight downloads, keyed by model. A key exists only while a download
  /// runs; the value is the fraction reported by the downloader (0..1).
  final Map<VoiceModelId, double> progress;

  /// The last failure for a model, cleared when it is retried or removed.
  final Map<VoiceModelId, String> errors;

  /// True until the first installed-state check finishes.
  final bool loading;

  bool isInstalled(VoiceModelId id) => installed[id] ?? false;

  bool isDownloading(VoiceModelId id) => progress.containsKey(id);

  double? progressFor(VoiceModelId id) => progress[id];

  String? errorFor(VoiceModelId id) => errors[id];

  VoiceModelManagerState copyWith({
    Map<VoiceModelId, bool>? installed,
    Map<VoiceModelId, double>? progress,
    Map<VoiceModelId, String>? errors,
    bool? loading,
  }) {
    return VoiceModelManagerState(
      installed: installed ?? this.installed,
      progress: progress ?? this.progress,
      errors: errors ?? this.errors,
      loading: loading ?? this.loading,
    );
  }
}

/// Owns the installed state, download progress and errors for every voice
/// model. The screen only renders this state and calls [install]/[delete].
final voiceModelManagerProvider =
    NotifierProvider<VoiceModelManagerNotifier, VoiceModelManagerState>(
      VoiceModelManagerNotifier.new,
    );

class VoiceModelManagerNotifier extends Notifier<VoiceModelManagerState> {
  Future<void>? _refresh;
  final Set<VoiceModelId> _busy = {};

  /// Bumped whenever an install or delete starts for a model. A refresh that
  /// began earlier uses it to drop its now-stale filesystem result instead of
  /// resurrecting a row the user just deleted (or overwriting a fresh install).
  final Map<VoiceModelId, int> _revisions = {};

  int _revisionFor(VoiceModelId id) => _revisions[id] ?? 0;

  @override
  VoiceModelManagerState build() {
    // Defer the first check so the notifier is fully initialised before it
    // reads `state`.
    Future.microtask(() {
      if (ref.mounted) unawaited(refresh());
    });
    return const VoiceModelManagerState();
  }

  /// Re-reads the downloader's installed flags without disturbing progress.
  ///
  /// Concurrent callers share one check. Results are merged per model: a model
  /// that is downloading, busy, or was installed/deleted while this pass ran
  /// keeps its current value, because that operation owns the authoritative
  /// state. `loading` is cleared on every path.
  Future<void> refresh() {
    return _refresh ??= _runRefresh().whenComplete(() => _refresh = null);
  }

  Future<void> _runRefresh() async {
    final downloader = ref.read(voiceModelDownloaderProvider);
    final checked = <VoiceModelId, bool>{};
    final revisions = <VoiceModelId, int>{};
    for (final id in VoiceModelId.values) {
      revisions[id] = _revisionFor(id);
      try {
        checked[id] = await downloader.isInstalled(id);
      } catch (_) {
        checked[id] = false;
      }
    }
    if (!ref.mounted) return;

    final merged = {...state.installed};
    for (final entry in checked.entries) {
      final id = entry.key;
      if (state.progress.containsKey(id) ||
          _busy.contains(id) ||
          _revisionFor(id) != revisions[id]) {
        continue;
      }
      merged[id] = entry.value;
    }
    state = state.copyWith(installed: merged, loading: false);
  }

  Future<void> install(VoiceModelId id) async {
    if (_busy.contains(id) || state.isDownloading(id)) return;
    _busy.add(id);
    _revisions[id] = _revisionFor(id) + 1;
    state = state.copyWith(
      progress: {...state.progress, id: 0},
      errors: _without(state.errors, id),
    );
    try {
      await ref
          .read(voiceModelDownloaderProvider)
          .install(
            id,
            onProgress: (value) {
              if (!ref.mounted || !state.progress.containsKey(id)) return;
              final fraction = value.isFinite
                  ? value.clamp(0.0, 1.0).toDouble()
                  : 0.0;
              state = state.copyWith(
                progress: {...state.progress, id: fraction},
              );
            },
          );
      if (!ref.mounted) return;
      state = state.copyWith(
        progress: _without(state.progress, id),
        installed: {...state.installed, id: true},
      );
      ref.invalidate(voiceLoopAvailableProvider);
    } catch (error) {
      if (!ref.mounted) return;
      state = state.copyWith(
        progress: _without(state.progress, id),
        installed: {...state.installed, id: false},
        errors: {
          ...state.errors,
          id: _errorMessage(error, 'Download failed. Check your connection.'),
        },
      );
    } finally {
      _busy.remove(id);
    }
  }

  Future<void> delete(VoiceModelId id) async {
    if (_busy.contains(id) || state.isDownloading(id)) return;
    _busy.add(id);
    _revisions[id] = _revisionFor(id) + 1;
    try {
      await ref.read(voiceModelDownloaderProvider).delete(id);
      if (!ref.mounted) return;
      state = state.copyWith(
        installed: {...state.installed, id: false},
        errors: _without(state.errors, id),
      );
      ref.invalidate(voiceLoopAvailableProvider);
    } catch (error) {
      if (!ref.mounted) return;
      state = state.copyWith(
        errors: {
          ...state.errors,
          id: _errorMessage(error, 'Could not delete the model. Try again.'),
        },
      );
    } finally {
      _busy.remove(id);
    }
  }

  Map<K, V> _without<K, V>(Map<K, V> source, K key) {
    return {...source}..remove(key);
  }

  String _errorMessage(Object error, String friendly) {
    // Keep the detail in logs; the card only ever shows a line the user can act
    // on rather than a stack message or an HTTP status.
    Log.error('Voice model operation failed: $error');
    return friendly;
  }
}
