import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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
  /// Concurrent callers share one check. If a download starts while the check
  /// runs its result is dropped for that model, because the download owns the
  /// authoritative state until it completes.
  Future<void> refresh() {
    return _refresh ??= _runRefresh().whenComplete(() => _refresh = null);
  }

  Future<void> _runRefresh() async {
    final downloader = ref.read(voiceModelDownloaderProvider);
    final installed = <VoiceModelId, bool>{};
    for (final id in VoiceModelId.values) {
      try {
        installed[id] = await downloader.isInstalled(id);
      } catch (_) {
        installed[id] = false;
      }
    }
    if (!ref.mounted || state.progress.isNotEmpty) return;
    state = state.copyWith(installed: installed, loading: false);
  }

  Future<void> install(VoiceModelId id) async {
    if (_busy.contains(id) || state.isDownloading(id)) return;
    _busy.add(id);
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
        errors: {...state.errors, id: _describe(error)},
      );
    } finally {
      _busy.remove(id);
    }
  }

  Future<void> delete(VoiceModelId id) async {
    if (_busy.contains(id) || state.isDownloading(id)) return;
    _busy.add(id);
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
      state = state.copyWith(errors: {...state.errors, id: _describe(error)});
    } finally {
      _busy.remove(id);
    }
  }

  Map<K, V> _without<K, V>(Map<K, V> source, K key) {
    return {...source}..remove(key);
  }

  String _describe(Object error) {
    if (error is StateError) return error.message;
    if (error is ArgumentError) return error.message.toString();
    return error.toString();
  }
}
