import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/core/models/enums.dart';
import 'package:localmind/features/models/data/model_context_defaults.dart';
import 'package:localmind/features/models/data/models/model_info.dart';

/// The global settings default (4096) is a poor budget for a model that
/// advertises a 1M window through the OpenAI-compatible `/v1/models` API.
void main() {
  group('resolveDefaultContextLength', () {
    test(
      'adopts the context window the OpenAI-compatible model advertises',
      () {
        expect(
          resolveDefaultContextLength(
            model: _model(ServerType.openAICompatible, contextLength: 1048576),
            settingsDefault: 4096,
          ),
          1048576,
        );
      },
    );

    test('adopts OpenRouter model context', () {
      expect(
        resolveDefaultContextLength(
          model: _model(ServerType.openRouter, contextLength: 200000),
          settingsDefault: 4096,
        ),
        200000,
      );
    });

    test('keeps the settings default when the model reports nothing', () {
      expect(
        resolveDefaultContextLength(
          model: _model(ServerType.openAICompatible),
          settingsDefault: 4096,
        ),
        4096,
      );
      expect(
        resolveDefaultContextLength(model: null, settingsDefault: 8192),
        8192,
      );
    });

    test('ignores a zero advertised context', () {
      expect(
        resolveDefaultContextLength(
          model: _model(ServerType.openAICompatible, contextLength: 0),
          settingsDefault: 4096,
        ),
        4096,
      );
    });

    test(
      'keeps the settings default where the value is a runtime allocation',
      () {
        // Ollama sends contextLength as num_ctx and LM Studio as
        // `context_length`; adopting the model's trained window there would
        // over-allocate KV cache instead of just widening the request budget.
        expect(
          resolveDefaultContextLength(
            model: _model(ServerType.ollama, contextLength: 131072),
            settingsDefault: 4096,
          ),
          4096,
        );
        expect(
          resolveDefaultContextLength(
            model: _model(ServerType.lmStudio, contextLength: 131072),
            settingsDefault: 4096,
          ),
          4096,
        );
        expect(
          resolveDefaultContextLength(
            model: _model(ServerType.onDevice, contextLength: 131072),
            settingsDefault: 4096,
          ),
          4096,
        );
      },
    );
  });
}

ModelInfo _model(ServerType type, {int? contextLength}) => ModelInfo(
  id: 'model',
  name: 'Model',
  serverType: type,
  serverId: 'server',
  contextLength: contextLength,
);
