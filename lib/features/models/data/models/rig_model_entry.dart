/// Reasoning-effort advertisement from the rig switcher's roster entry.
class RigReasoningEffort {
  const RigReasoningEffort({
    this.parameter,
    this.types = const [],
    this.stringValues = const [],
    this.integerMin,
    this.integerMax,
    this.defaultValue,
  });

  /// Wire parameter path, e.g. `chat_template_kwargs.reasoning_effort`.
  final String? parameter;

  /// Advertised value types, e.g. `["string", "integer"]`.
  final List<String> types;

  /// Advertised string values, e.g. `["low", "medium", "high", "max"]`.
  final List<String> stringValues;

  /// Inclusive integer range when integer efforts are advertised.
  final int? integerMin;
  final int? integerMax;

  /// Advertised default value (string or integer).
  final Object? defaultValue;
}

/// One entry of the rig model switcher's roster (`GET /v1/list`).
class RigModelEntry {
  const RigModelEntry({
    required this.name,
    required this.label,
    required this.servedModelName,
    required this.enabled,
    required this.active,
    this.reasoningEffort,
  });

  /// The switcher target (`POST /v1/switch/{name}`).
  final String name;

  final String label;

  /// The id the provider serves once this entry is loaded.
  final String servedModelName;

  final bool enabled;

  final bool active;

  /// Optional reasoning-effort capabilities advertised for this model.
  final RigReasoningEffort? reasoningEffort;
}
