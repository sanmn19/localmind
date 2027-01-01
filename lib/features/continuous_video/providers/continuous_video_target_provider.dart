import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/enums.dart';
import '../../chat/providers/model_selection_providers.dart';
import '../../models/data/model_vision_overrides.dart';
import '../../on_device/providers/on_device_providers.dart';
import '../../servers/providers/server_providers.dart';
import '../data/continuous_video_target.dart';

/// Session-local target for Continuous video. Never writes
/// [selectedModelProvider]; an auto-picked model only applies to this screen.
final continuousVideoTargetProvider = Provider<ContinuousVideoTarget>((ref) {
  final server = ref.watch(activeServerProvider);
  final selected = ref.watch(selectedModelProvider);
  final overrides = ref.watch(modelVisionOverridesProvider);

  if (server == null) {
    return resolveContinuousVideoTarget(
      server: null,
      selectedModel: null,
      availableModels: null,
      modelsLoading: false,
      visionOverrides: overrides,
      loadedModelIds: const {},
      downloadedOnDeviceIds: null,
      loadedOnDeviceModelId: null,
    );
  }

  final availableAsync = ref.watch(availableModelsProvider(server.id));
  final isOnDevice = server.isOnDevice;
  Set<String>? downloaded;
  String? loadedOnDeviceModelId;
  var modelsLoading = availableAsync.isLoading;

  if (isOnDevice) {
    downloaded = ref.watch(downloadedModelsProvider).value;
    if (downloaded == null) modelsLoading = true;
    final engine = ref.watch(onDeviceEngineProvider);
    loadedOnDeviceModelId = engine.status == OnDeviceEngineStatus.loaded
        ? engine.loadedModelId
        : null;
  }

  final loadedModelIds = isOnDevice
      ? const <String>{}
      : ref.watch(loadedModelsProvider(server)).value ?? const <String>{};

  return resolveContinuousVideoTarget(
    server: server,
    selectedModel: selected,
    availableModels: availableAsync.value,
    modelsLoading: modelsLoading,
    visionOverrides: overrides,
    loadedModelIds: loadedModelIds,
    downloadedOnDeviceIds: downloaded,
    loadedOnDeviceModelId: loadedOnDeviceModelId,
  );
});
