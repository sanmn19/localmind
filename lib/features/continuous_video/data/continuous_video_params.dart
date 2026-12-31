import '../../../core/models/enums.dart';
import '../../chat/data/models/chat_parameters.dart';
import '../../chat/providers/chat_reasoning_providers.dart';
import '../../models/data/models/model_info.dart';
import '../../settings/data/models/app_settings.dart';

/// Fixed generation settings for camera frames: short output, low creativity,
/// no persona/default system prompt, and reasoning off unless the model
/// requires it.
ChatParameters buildContinuousVideoParams({
  required ModelInfo? model,
  required AppSettings settings,
}) {
  final supportsReasoning = model?.supportsReasoning ?? false;
  return ChatParameters(
    temperature: 0.2,
    topP: 0.9,
    sendTemperature: settings.sendTemperature,
    sendTopP: settings.sendTopP,
    maxTokens: 160,
    contextLength: _resolveContextLength(model, settings.contextLength),
    reasoningEnabled: supportsReasoning
        ? (model!.reasoningMandatory ? true : false)
        : null,
    reasoningEffort: resolveEffortForModel(model, ReasoningEffort.low),
    reasoningAllowedOptions: model?.supportedReasoningEfforts,
    reasoningDefaultOption: model?.defaultReasoningEffort,
  );
}

int _resolveContextLength(ModelInfo? model, int settingsDefault) {
  final advertised = model?.contextLength;
  if (model == null || advertised == null || advertised <= 0) {
    return settingsDefault;
  }
  switch (model.serverType) {
    case ServerType.openAICompatible:
    case ServerType.requesty:
    case ServerType.openRouter:
      return advertised;
    case ServerType.lmStudio:
    case ServerType.ollama:
    case ServerType.ollamaCloud:
    case ServerType.onDevice:
      return settingsDefault;
  }
}
