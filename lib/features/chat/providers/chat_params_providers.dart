import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:localmind/core/providers/app_providers.dart';
import 'package:localmind/features/conversations/providers/conversation_providers.dart'
    as conv;
import 'package:localmind/features/personas/providers/personas_providers.dart';
import 'package:localmind/features/personas/utils/persona_prompt_utils.dart';
import '../data/models/chat_parameters.dart';
import '../../models/data/model_context_defaults.dart';
import 'chat_reasoning_providers.dart';
import 'model_selection_providers.dart';

final chatParamsProvider = Provider<ChatParameters>((ref) {
  final settings = ref.watch(settingsProvider);
  final activeConv = ref.watch(conv.activeConversationProvider);
  final selectedModel = ref.watch(selectedModelProvider);
  final reasoningConfig = ref.watch(chatReasoningConfigProvider);
  final modelSupportsReasoning = selectedModel?.supportsReasoning ?? false;
  // Mandatory-reasoning models can't run with thinking off, so force it on
  // regardless of the toggle state.
  final reasoningEnabled = modelSupportsReasoning
      ? (selectedModel!.reasoningMandatory ? true : reasoningConfig.enabled)
      : null;

  double temperature = settings.temperature;
  double topP = settings.topP;
  int maxTokens = settings.maxTokens;
  // A chat with no pinned budget follows the window the model advertises from
  // the server's model list (vLLM's `max_model_len`, OpenRouter's
  // `context_length`), falling back to the global settings default.
  int contextLength = resolveDefaultContextLength(
    model: selectedModel,
    settingsDefault: settings.contextLength,
  );

  if (activeConv?.temperature != null) {
    temperature = activeConv!.temperature!;
  }
  if (activeConv?.topP != null) {
    topP = activeConv!.topP!;
  }
  if (activeConv?.maxTokens != null) {
    maxTokens = activeConv!.maxTokens!;
  }
  if (activeConv?.contextLength != null) {
    contextLength = activeConv!.contextLength!;
  }

  String? systemPrompt;
  if (activeConv?.systemPrompt != null &&
      activeConv!.systemPrompt!.trim().isNotEmpty) {
    systemPrompt = activeConv.systemPrompt;
  } else if (activeConv?.personaId != null) {
    final personasAsync = ref.read(personasNotifierProvider);
    final personas = personasAsync.value ?? [];
    final selected = PersonaPromptUtils.resolvePersonas(
      activeConv!.personaId,
      personas,
    );
    if (selected.isNotEmpty) {
      systemPrompt = PersonaPromptUtils.combineSystemPrompts(selected);
      final persona = selected.first;
      if (persona.preferredParams != null) {
        final params = persona.preferredParams as Map<String, dynamic>;
        if (params['temperature'] != null) {
          temperature = (params['temperature'] as num).toDouble();
        }
        if (params['topP'] != null) topP = (params['topP'] as num).toDouble();
        if (params['maxTokens'] != null) {
          maxTokens = (params['maxTokens'] as num).toInt();
        }
      }
    }
  }

  // Fallback-only: never stacks with a chat prompt or persona (#81).
  final defaultSystemPrompt = settings.defaultSystemPrompt.trim();
  if (systemPrompt == null && defaultSystemPrompt.isNotEmpty) {
    systemPrompt = defaultSystemPrompt;
  }

  // An output limit at (or near) the input budget can never be satisfied:
  // prompt + max_tokens exceeds the window before a single message is read.
  // Older chats may carry such a value in their per-chat params, so cap it
  // here for every consumer (send, retry, background, title generation).
  if (contextLength > 0) {
    final ceiling = math.max(256, contextLength - 1024);
    if (maxTokens > ceiling) maxTokens = ceiling;
  }

  return ChatParameters(
    temperature: temperature,
    topP: topP,
    sendTemperature: settings.sendTemperature,
    sendTopP: settings.sendTopP,
    maxTokens: maxTokens,
    contextLength: contextLength,
    systemPrompt: systemPrompt,
    reasoningEnabled: reasoningEnabled,
    reasoningEffort: resolveEffortForModel(
      selectedModel,
      reasoningConfig.effort,
    ),
    reasoningAllowedOptions: selectedModel?.supportedReasoningEfforts,
    reasoningDefaultOption: selectedModel?.defaultReasoningEffort,
    reasoningEffortIntegerMax: selectedModel?.reasoningEffortIntegerMax,
    reasoningEffortParameter: selectedModel?.reasoningEffortParameter,
  );
});
