import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/core/models/enums.dart';
import 'package:localmind/features/chat/providers/chat_reasoning_providers.dart';
import 'package:localmind/features/continuous_video/data/continuous_video_params.dart';
import 'package:localmind/features/models/data/models/model_info.dart';
import 'package:localmind/features/settings/data/models/app_settings.dart';

void main() {
  test('uses a short, low-creativity budget and advertised model context', () {
    final model = ModelInfo(
      id: 'v',
      name: 'Vision',
      serverType: ServerType.openAICompatible,
      serverId: 's1',
      supportsVision: true,
      supportsReasoning: true,
      contextLength: 8192,
      supportedReasoningEfforts: const ['low', 'high'],
    );
    final params = buildContinuousVideoParams(
      model: model,
      settings: AppSettings(
        temperature: 0.9,
        topP: 0.8,
        maxTokens: 2048,
        contextLength: 4096,
      ),
    );
    expect(params.temperature, 0.2);
    expect(params.topP, 0.9);
    expect(params.maxTokens, 160);
    expect(params.contextLength, 8192);
    expect(params.systemPrompt, isNull);
    expect(params.reasoningEnabled, isFalse);
    expect(params.reasoningEffort, ReasoningEffort.low);
    expect(params.reasoningAllowedOptions, const ['low', 'high']);
  });

  test('local servers keep the settings context budget', () {
    final model = ModelInfo(
      id: 'v',
      name: 'Vision',
      serverType: ServerType.lmStudio,
      serverId: 's1',
      supportsVision: true,
      contextLength: 8192,
    );
    final params = buildContinuousVideoParams(
      model: model,
      settings: AppSettings(contextLength: 4096),
    );
    expect(params.contextLength, 4096);
  });

  test(
    'keeps mandatory reasoning on and leaves unsupported reasoning null',
    () {
      final mandatory = ModelInfo(
        id: 'r',
        name: 'R',
        serverType: ServerType.openRouter,
        serverId: 's1',
        supportsVision: true,
        supportsReasoning: true,
        reasoningMandatory: true,
      );
      expect(
        buildContinuousVideoParams(
          model: mandatory,
          settings: AppSettings(),
        ).reasoningEnabled,
        isTrue,
      );

      final plain = ModelInfo(
        id: 'p',
        name: 'P',
        serverType: ServerType.openRouter,
        serverId: 's1',
        supportsVision: true,
      );
      expect(
        buildContinuousVideoParams(
          model: plain,
          settings: AppSettings(),
        ).reasoningEnabled,
        isNull,
      );
    },
  );
}
