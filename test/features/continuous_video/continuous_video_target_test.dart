import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/core/models/enums.dart';
import 'package:localmind/features/continuous_video/data/continuous_video_target.dart';
import 'package:localmind/features/models/data/models/model_info.dart';
import 'package:localmind/features/servers/data/models/server.dart';

ModelInfo _model(
  String id, {
  bool vision = true,
  ServerType type = ServerType.openAICompatible,
  String serverId = 's1',
}) => ModelInfo(
  id: id,
  name: id,
  serverType: type,
  serverId: serverId,
  supportsVision: vision,
);

Server _server({ServerType type = ServerType.openAICompatible}) => Server(
  id: 's1',
  name: 'Server',
  type: type,
  host: '127.0.0.1',
  port: 8080,
  createdAt: DateTime.utc(2026),
  lastConnectedAt: DateTime.utc(2026),
  status: ConnectionStatus.connected,
);

ContinuousVideoTarget _resolve({
  Server? server,
  ModelInfo? selected,
  List<ModelInfo>? available,
  bool loading = false,
  Map<String, bool> overrides = const {},
  Set<String> loaded = const {},
  Set<String>? downloaded,
  String? loadedOnDevice,
}) => resolveContinuousVideoTarget(
  server: server,
  selectedModel: selected,
  availableModels: available,
  modelsLoading: loading,
  visionOverrides: overrides,
  loadedModelIds: loaded,
  downloadedOnDeviceIds: downloaded,
  loadedOnDeviceModelId: loadedOnDevice,
);

void main() {
  test('auto-picks the sole vision candidate when nothing is selected', () {
    final target = _resolve(
      server: _server(),
      available: [_model('text', vision: false), _model('vision')],
    );
    expect(target.issue, ContinuousVideoTargetIssue.none);
    expect(target.isReady, isTrue);
    expect(target.effectiveModelId, 'vision');
  });

  test('explicit non-vision selection is reported, not replaced', () {
    final target = _resolve(
      server: _server(),
      selected: _model('text', vision: false),
      available: [_model('text', vision: false), _model('vision')],
    );
    expect(target.issue, ContinuousVideoTargetIssue.activeModelNoVision);
    expect(target.model?.id, 'text');
    expect(target.isReady, isFalse);
  });

  test(
    'explicit vision selection is used without waiting for the model list',
    () {
      final target = _resolve(
        server: _server(),
        selected: _model('vision'),
        loading: true,
      );
      expect(target.issue, ContinuousVideoTargetIssue.none);
      expect(target.isReady, isTrue);
      expect(target.effectiveModelId, 'vision');
    },
  );

  test('selection from another server is ignored for auto-pick', () {
    final target = _resolve(
      server: _server(),
      selected: _model('text', vision: false, serverId: 'other'),
      available: [_model('vision')],
    );
    expect(target.issue, ContinuousVideoTargetIssue.none);
    expect(target.effectiveModelId, 'vision');
  });

  test('vision override makes a model eligible for auto-pick', () {
    final target = _resolve(
      server: _server(),
      available: [_model('text', vision: false)],
      overrides: const {'s1///text': true},
    );
    expect(target.issue, ContinuousVideoTargetIssue.none);
    expect(target.effectiveModelId, 'text');
  });

  test('prefers a loaded vision model, otherwise takes the first', () {
    final available = [_model('a'), _model('b')];
    expect(
      _resolve(
        server: _server(),
        available: available,
        loaded: {'b'},
      ).effectiveModelId,
      'b',
    );
    expect(
      _resolve(server: _server(), available: available).effectiveModelId,
      'a',
    );
  });

  test('on-device vision model is ready only when loaded', () {
    final server = _server(type: ServerType.onDevice);
    final available = [_model('v', type: ServerType.onDevice)];
    final notLoaded = _resolve(
      server: server,
      available: available,
      downloaded: {'v'},
    );
    expect(notLoaded.issue, ContinuousVideoTargetIssue.onDeviceModelNotLoaded);
    expect(notLoaded.effectiveModelId, 'v');
    final loaded = _resolve(
      server: server,
      available: available,
      downloaded: {'v'},
      loadedOnDevice: 'v',
    );
    expect(loaded.issue, ContinuousVideoTargetIssue.none);
    expect(loaded.isReady, isTrue);
  });

  test('reports no server, no vision candidate, and resolving states', () {
    expect(_resolve().issue, ContinuousVideoTargetIssue.noServer);
    expect(
      _resolve(
        server: _server(),
        available: [_model('text', vision: false)],
      ).issue,
      ContinuousVideoTargetIssue.noVisionModel,
    );
    expect(
      _resolve(server: _server(), loading: true).issue,
      ContinuousVideoTargetIssue.resolving,
    );
  });
}
