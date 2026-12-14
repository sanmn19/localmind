import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/core/models/enums.dart';
import 'package:localmind/core/providers/app_providers.dart';
import 'package:localmind/core/providers/storage_providers.dart';
import 'package:localmind/features/chat/providers/chat_params_providers.dart';
import 'package:localmind/features/chat/providers/model_selection_providers.dart';
import 'package:localmind/features/conversations/data/models/conversation.dart';
import 'package:localmind/features/conversations/providers/conversation_providers.dart'
    as conv;
import 'package:localmind/features/models/data/models/model_info.dart';
import 'package:localmind/features/settings/data/models/app_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A chat's request budget follows the model's advertised window (vLLM's
/// `max_model_len`, OpenRouter's `context_length`) unless the user pinned a
/// value on the conversation.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<ProviderContainer> container({
    ModelInfo? model,
    Conversation? conversation,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final c = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        settingsProvider.overrideWith(_SettingsNotifier.new),
        selectedModelProvider.overrideWith(() => _SelectedModel(model)),
        conv.activeConversationProvider.overrideWith(
          () => _ActiveConversation(conversation),
        ),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  test('uses the context window the model advertises', () async {
    final c = await container(
      model: _model(ServerType.openAICompatible, contextLength: 1048576),
    );

    expect(c.read(chatParamsProvider).contextLength, 1048576);
  });

  test('a conversation override wins over the advertised window', () async {
    final c = await container(
      model: _model(ServerType.openAICompatible, contextLength: 1048576),
      conversation: Conversation(
        id: 'c1',
        title: 'Chat',
        createdAt: DateTime.utc(2026, 12, 12),
        updatedAt: DateTime.utc(2026, 12, 12),
        contextLength: 8192,
      ),
    );

    expect(c.read(chatParamsProvider).contextLength, 8192);
  });

  test(
    'falls back to the settings default without an advertised window',
    () async {
      final c = await container(model: _model(ServerType.openAICompatible));

      expect(c.read(chatParamsProvider).contextLength, 4096);
    },
  );

  test('caps an output limit that can never fit the input budget', () async {
    final c = await container(
      model: _model(ServerType.openAICompatible),
      conversation: Conversation(
        id: 'c1',
        title: 'Chat',
        createdAt: DateTime.utc(2026, 12, 13),
        updatedAt: DateTime.utc(2026, 12, 13),
        contextLength: 4096,
        maxTokens: 1000000,
      ),
    );

    final params = c.read(chatParamsProvider);
    expect(params.contextLength, 4096);
    expect(params.maxTokens, lessThan(4096));
    expect(params.maxTokens, greaterThan(0));
  });

  test('keeps a sane output limit untouched', () async {
    final c = await container(
      model: _model(ServerType.openAICompatible),
      conversation: Conversation(
        id: 'c1',
        title: 'Chat',
        createdAt: DateTime.utc(2026, 12, 13),
        updatedAt: DateTime.utc(2026, 12, 13),
        contextLength: 32768,
        maxTokens: 2048,
      ),
    );

    expect(c.read(chatParamsProvider).maxTokens, 2048);
  });
}

class _SettingsNotifier extends SettingsNotifier {
  @override
  AppSettings build() => AppSettings();
}

class _SelectedModel extends SelectedModelNotifier {
  _SelectedModel(this._model);

  final ModelInfo? _model;

  @override
  ModelInfo? build() => _model;
}

class _ActiveConversation extends conv.ActiveConversationNotifier {
  _ActiveConversation(this._conversation);

  final Conversation? _conversation;

  @override
  Conversation? build() => _conversation;
}

ModelInfo _model(ServerType type, {int? contextLength}) => ModelInfo(
  id: 'DeepSeek-V4.1-Flash',
  name: 'DeepSeek V4.1 Flash',
  serverType: type,
  serverId: 'rig',
  contextLength: contextLength,
);
