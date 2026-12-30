import '../../../core/models/enums.dart';
import '../data/models/manual_model.dart';
import '../data/models/model_info.dart';
import '../data/models/rig_model_entry.dart';

/// Merges the provider's detected models with the user's hand-added ones.
///
/// Detected models keep [ModelAvailability.available]; manual models are annotated
/// from the switcher roster (when configured). A failed detection keeps the manual
/// rows as [ModelAvailability.unknown] instead of hiding them.
List<ModelInfo> mergeManualModels(
  List<ModelInfo> detected,
  List<ManualModel> manual, {
  required String serverId,
  required ServerType serverType,
  bool rosterConfigured = false,
  List<RigModelEntry>? roster,
  bool detectionFailed = false,
}) {
  final seen = <String>{};
  final merged = <ModelInfo>[];
  for (final model in detected) {
    if (!seen.add(model.id)) continue;
    merged.add(_withRosterCapabilities(model, _rosterMatch(roster, model.id)));
  }

  for (final entry in manual) {
    final id = entry.modelId.trim();
    if (id.isEmpty || !seen.add(id)) continue;
    final name = (entry.displayName ?? '').trim();
    final base = ModelInfo(
      id: id,
      name: name.isEmpty ? id : name,
      serverType: serverType,
      serverId: serverId,
      status: ModelStatus.unloaded,
      availability: _availabilityFor(
        id,
        detectionFailed: detectionFailed,
        rosterConfigured: rosterConfigured,
        roster: roster,
      ),
    );
    merged.add(_withRosterCapabilities(base, _rosterMatch(roster, id)));
  }

  return merged;
}

RigModelEntry? _rosterMatch(List<RigModelEntry>? roster, String modelId) {
  if (roster == null || roster.isEmpty) return null;
  final matches = roster
      .where((entry) => entry.servedModelName.trim() == modelId)
      .toList(growable: false);
  if (matches.isEmpty) return null;
  for (final entry in matches) {
    if (entry.enabled && entry.active) return entry;
  }
  for (final entry in matches) {
    if (entry.enabled) return entry;
  }
  return matches.first;
}

ModelInfo _withRosterCapabilities(ModelInfo model, RigModelEntry? entry) {
  final effort = entry?.reasoningEffort;
  if (effort == null) return model;

  final supported = <String>[];
  for (final value in effort.stringValues) {
    final normalized = value.trim().toLowerCase();
    if (normalized.isNotEmpty && !supported.contains(normalized)) {
      supported.add(normalized);
    }
  }
  if (effort.integerMax != null && !supported.contains('max')) {
    supported.add('max');
  }
  final supportsOff =
      supported.contains('off') ||
      supported.contains('none') ||
      supported.contains('disabled');
  final defaultEffort = effort.defaultValue?.toString().trim();

  return model.copyWith(
    supportsReasoning: true,
    supportedReasoningEfforts: supported.isEmpty ? null : supported,
    defaultReasoningEffort: defaultEffort == null || defaultEffort.isEmpty
        ? null
        : defaultEffort,
    reasoningEffortIntegerMax: effort.integerMax,
    reasoningEffortParameter: effort.parameter,
    reasoningMandatory: !supportsOff,
  );
}

ModelAvailability _availabilityFor(
  String modelId, {
  required bool detectionFailed,
  required bool rosterConfigured,
  required List<RigModelEntry>? roster,
}) {
  if (detectionFailed) return ModelAvailability.unknown;
  if (!rosterConfigured) return ModelAvailability.unavailable;
  if (roster == null) return ModelAvailability.unknown;

  final matches = roster.where(
    (entry) => entry.servedModelName.trim() == modelId,
  );
  if (matches.any((entry) => entry.enabled && entry.active)) {
    return ModelAvailability.available;
  }
  if (matches.any((entry) => entry.enabled && !entry.active)) {
    return ModelAvailability.loadable;
  }
  return ModelAvailability.unavailable;
}
