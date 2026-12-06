import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hugeicons/hugeicons.dart';

import '../data/voice_model_catalog.dart';
import '../providers/voice_model_manager_provider.dart';

/// Downloads, inspects and removes the on-device models hands-free voice mode
/// needs. Everything here runs locally; the screen never asks for a server.
class VoiceModelsScreen extends ConsumerStatefulWidget {
  const VoiceModelsScreen({super.key});

  @override
  ConsumerState<VoiceModelsScreen> createState() => _VoiceModelsScreenState();
}

class _VoiceModelsScreenState extends ConsumerState<VoiceModelsScreen> {
  @override
  void initState() {
    super.initState();
    // Re-check on every visit: a model may have been removed from the file
    // system outside the app.
    unawaited(ref.read(voiceModelManagerProvider.notifier).refresh());
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(voiceModelManagerProvider);
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('Voice models'), centerTitle: false),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            const _PrivacyNote(),
            const SizedBox(height: 16),
            for (final id in VoiceModelId.values) ...[
              _VoiceModelCard(
                spec: voiceModelCatalog[id]!,
                loading: state.loading,
                installed: state.isInstalled(id),
                progress: state.progressFor(id),
                error: state.errorFor(id),
                onDownload: () => unawaited(
                  ref.read(voiceModelManagerProvider.notifier).install(id),
                ),
                onDelete: () => unawaited(
                  ref.read(voiceModelManagerProvider.notifier).delete(id),
                ),
              ),
              const SizedBox(height: 12),
            ],
            const SizedBox(height: 4),
            Text(
              'Hands-free voice mode needs all three models. They run '
              'entirely on this phone.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.55),
                height: 1.4,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PrivacyNote extends StatelessWidget {
  const _PrivacyNote();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accent = theme.colorScheme.primary;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accent.withValues(alpha: 0.24)),
      ),
      child: Row(
        children: [
          HugeIcon(
            icon: HugeIcons.strokeRoundedShield01,
            size: 22,
            color: accent,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Audio never leaves this phone',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Voice activity, the wake phrase and speech recognition '
                  'all run on-device.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.65),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _VoiceModelCard extends StatelessWidget {
  const _VoiceModelCard({
    required this.spec,
    required this.loading,
    required this.installed,
    required this.progress,
    required this.error,
    required this.onDownload,
    required this.onDelete,
  });

  final VoiceModelSpec spec;
  final bool loading;
  final bool installed;
  final double? progress;
  final String? error;
  final VoidCallback onDownload;
  final VoidCallback onDelete;

  bool get _downloading => progress != null;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final borderColor = installed
        ? Colors.green.withValues(alpha: 0.35)
        : _downloading
        ? const Color(0xFFF59E0B).withValues(alpha: 0.35)
        : theme.colorScheme.outline.withValues(alpha: 0.25);

    return Container(
      key: ValueKey('voice-model-card-${spec.id.name}'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: HugeIcon(
                  icon: _iconFor(spec.id),
                  size: 18,
                  color: theme.colorScheme.primary,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      spec.displayName,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${_formatSize(_totalBytes(spec))} · ${spec.license}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurface.withValues(
                          alpha: 0.55,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              _StatusPill(
                loading: loading,
                installed: installed,
                downloading: _downloading,
              ),
            ],
          ),
          if (_downloading) ...[
            const SizedBox(height: 14),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 6,
                backgroundColor: theme.colorScheme.primary.withValues(
                  alpha: 0.12,
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '${((progress ?? 0) * 100).round()}%',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.55),
              ),
            ),
          ],
          if (error != null) ...[
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const HugeIcon(
                  icon: HugeIcons.strokeRoundedAlert02,
                  size: 14,
                  color: Colors.red,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    error!,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: Colors.red,
                      height: 1.35,
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (!loading) ...[
            const SizedBox(height: 14),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: _ActionButton(
                spec: spec,
                downloading: _downloading,
                installed: installed,
                onDownload: onDownload,
                onDelete: onDelete,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({
    required this.loading,
    required this.installed,
    required this.downloading,
  });

  final bool loading;
  final bool installed;
  final bool downloading;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (label, color) = loading
        ? ('Checking…', theme.colorScheme.onSurface.withValues(alpha: 0.5))
        : downloading
        ? ('Downloading', const Color(0xFFF59E0B))
        : installed
        ? ('Installed', Colors.green)
        : (
            'Not downloaded',
            theme.colorScheme.onSurface.withValues(alpha: 0.5),
          );

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          color: color,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _ActionButton extends StatelessWidget {
  const _ActionButton({
    required this.spec,
    required this.downloading,
    required this.installed,
    required this.onDownload,
    required this.onDelete,
  });

  final VoiceModelSpec spec;
  final bool downloading;
  final bool installed;
  final VoidCallback onDownload;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final name = spec.id.name;
    if (downloading) {
      return OutlinedButton.icon(
        key: ValueKey('voice-model-progress-$name'),
        // A download is already running; this button is a deliberate no-op so
        // a second tap cannot start another install.
        onPressed: null,
        icon: const HugeIcon(icon: HugeIcons.strokeRoundedDownload04, size: 16),
        label: const Text('Downloading'),
      );
    }
    if (installed) {
      return OutlinedButton.icon(
        key: ValueKey('voice-model-delete-$name'),
        onPressed: onDelete,
        icon: const HugeIcon(
          icon: HugeIcons.strokeRoundedDelete01,
          size: 16,
          color: Colors.red,
        ),
        label: const Text('Delete'),
        style: OutlinedButton.styleFrom(foregroundColor: Colors.red),
      );
    }
    return OutlinedButton.icon(
      key: ValueKey('voice-model-download-$name'),
      onPressed: onDownload,
      icon: const HugeIcon(icon: HugeIcons.strokeRoundedDownload04, size: 16),
      label: const Text('Download'),
    );
  }
}

List<List<dynamic>> _iconFor(VoiceModelId id) {
  return switch (id) {
    VoiceModelId.vad => HugeIcons.strokeRoundedAudioWave01,
    VoiceModelId.keywordSpotter => HugeIcons.strokeRoundedMic01,
    VoiceModelId.streamingAsr => HugeIcons.strokeRoundedVoice,
  };
}

int _totalBytes(VoiceModelSpec spec) {
  return spec.archive?.sizeBytes ??
      spec.files.fold<int>(0, (sum, file) => sum + file.sizeBytes);
}

String _formatSize(int bytes) {
  if (bytes >= 1024 * 1024) {
    final mb = bytes / (1024 * 1024);
    return '${mb.toStringAsFixed(mb >= 10 ? 0 : 1)} MB';
  }
  return '${(bytes / 1024).toStringAsFixed(0)} KB';
}
