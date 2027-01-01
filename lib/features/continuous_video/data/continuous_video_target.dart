import '../../models/data/model_vision_overrides.dart';
import '../../models/data/models/model_info.dart';
import '../../servers/data/models/server.dart';

enum ContinuousVideoTargetIssue {
  none,
  resolving,
  noServer,
  activeModelNoVision,
  noVisionModel,
  onDeviceModelNotLoaded,
}

class ContinuousVideoTarget {
  const ContinuousVideoTarget({
    required this.server,
    required this.model,
    required this.effectiveModelId,
    required this.modelLabel,
    required this.issue,
  });

  final Server? server;
  final ModelInfo? model;
  final String? effectiveModelId;
  final String modelLabel;
  final ContinuousVideoTargetIssue issue;

  bool get isReady =>
      issue == ContinuousVideoTargetIssue.none &&
      server != null &&
      effectiveModelId != null;
}

ContinuousVideoTarget _target({
  Server? server,
  ModelInfo? model,
  String? effectiveModelId,
  ContinuousVideoTargetIssue issue = ContinuousVideoTargetIssue.none,
}) {
  return ContinuousVideoTarget(
    server: server,
    model: model,
    effectiveModelId: effectiveModelId,
    modelLabel: model?.displayName ?? 'No model',
    issue: issue,
  );
}

/// Resolves the model Continuous video should use for the active server.
///
/// An explicit selection is respected: a non-vision selection reports
/// [ContinuousVideoTargetIssue.activeModelNoVision] instead of being replaced.
/// When nothing is selected, a usable vision model is auto-picked for the
/// session (a single vision model always works without prior selection).
ContinuousVideoTarget resolveContinuousVideoTarget({
  required Server? server,
  required ModelInfo? selectedModel,
  required List<ModelInfo>? availableModels,
  required bool modelsLoading,
  required Map<String, bool> visionOverrides,
  required Set<String> loadedModelIds,
  required Set<String>? downloadedOnDeviceIds,
  required String? loadedOnDeviceModelId,
}) {
  if (server == null) {
    return _target(issue: ContinuousVideoTargetIssue.noServer);
  }
  final isOnDevice = server.isOnDevice;
  final selected = selectedModel != null && selectedModel.serverId == server.id
      ? applyVisionOverride(selectedModel, visionOverrides)
      : null;

  if (selected != null) {
    if (!selected.supportsVision) {
      return _target(
        server: server,
        model: selected,
        effectiveModelId: selected.id,
        issue: ContinuousVideoTargetIssue.activeModelNoVision,
      );
    }
    if (isOnDevice && loadedOnDeviceModelId != selected.id) {
      return _target(
        server: server,
        model: selected,
        effectiveModelId: selected.id,
        issue: ContinuousVideoTargetIssue.onDeviceModelNotLoaded,
      );
    }
    return _target(
      server: server,
      model: selected,
      effectiveModelId: selected.id,
    );
  }

  if (modelsLoading || (isOnDevice && downloadedOnDeviceIds == null)) {
    return _target(server: server, issue: ContinuousVideoTargetIssue.resolving);
  }

  final candidates = <ModelInfo>[];
  for (final raw in availableModels ?? const <ModelInfo>[]) {
    final model = applyVisionOverride(raw, visionOverrides);
    if (!model.supportsVision) continue;
    if (isOnDevice) {
      final downloaded = downloadedOnDeviceIds?.contains(model.id) ?? false;
      final loaded = loadedOnDeviceModelId == model.id;
      if (!downloaded && !loaded) continue;
    }
    candidates.add(model);
  }
  if (candidates.isEmpty) {
    return _target(
      server: server,
      issue: ContinuousVideoTargetIssue.noVisionModel,
    );
  }

  ModelInfo? picked;
  for (final candidate in candidates) {
    final loaded = isOnDevice
        ? loadedOnDeviceModelId == candidate.id
        : loadedModelIds.contains(candidate.id);
    if (loaded) {
      picked = candidate;
      break;
    }
  }
  picked ??= candidates.first;

  if (isOnDevice && loadedOnDeviceModelId != picked.id) {
    return _target(
      server: server,
      model: picked,
      effectiveModelId: picked.id,
      issue: ContinuousVideoTargetIssue.onDeviceModelNotLoaded,
    );
  }
  return _target(server: server, model: picked, effectiveModelId: picked.id);
}
