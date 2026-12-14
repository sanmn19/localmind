import 'package:localmind/core/models/enums.dart';

import 'models/model_info.dart';

/// Server types where the chat's `contextLength` is only the client-side
/// request budget: nothing is allocated on the backend from it.
///
/// Remote OpenAI-compatible endpoints (vLLM / SGLang / FLARE, Requesty,
/// OpenRouter) accept requests up to their own model limit, so a window
/// advertised by the model list is safe to use as the default budget. Ollama
/// (`num_ctx`) and LM Studio (`context_length`) turn the value into a runtime
/// allocation instead, so those keep the settings default.
bool usesAdvertisedContextLength(ServerType type) =>
    type == ServerType.openAICompatible ||
    type == ServerType.requesty ||
    type == ServerType.openRouter;

/// The context budget a chat starts with when the user has not pinned one on
/// the conversation.
///
/// Prefers the context window advertised by the server's model list — vLLM's
/// `max_model_len`, llama.cpp's `n_ctx_train`, OpenRouter's `context_length` —
/// over [settingsDefault], which is a fixed 4096 out of the box and silently
/// clips long conversations on models that support far more.
int resolveDefaultContextLength({
  required ModelInfo? model,
  required int settingsDefault,
}) {
  final advertised = model?.contextLength;
  if (model == null || advertised == null || advertised <= 0) {
    return settingsDefault;
  }
  return usesAdvertisedContextLength(model.serverType)
      ? advertised
      : settingsDefault;
}
