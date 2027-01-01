import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../../core/logger/app_logger.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/platform_support.dart';
import '../../chat/providers/model_selection_providers.dart';
import '../../models/views/model_picker_sheet.dart';
import '../data/continuous_video_camera_failure.dart';
import '../data/continuous_video_capture_policy.dart';
import '../data/continuous_video_frame_encoder.dart';
import '../data/continuous_video_prompt.dart';
import '../data/continuous_video_target.dart';
import '../data/continuous_video_tap.dart';
import '../providers/continuous_video_providers.dart';
import '../providers/continuous_video_target_provider.dart';
import 'components/continuous_video_camera_preview.dart';
import 'components/continuous_video_unsupported.dart';
import 'components/continuous_video_view.dart';

class ContinuousVideoScreen extends ConsumerStatefulWidget {
  const ContinuousVideoScreen({super.key});

  @override
  ConsumerState<ContinuousVideoScreen> createState() =>
      _ContinuousVideoScreenState();
}

class _ContinuousVideoScreenState extends ConsumerState<ContinuousVideoScreen>
    with WidgetsBindingObserver {
  ContinuousVideoNotifier? _notifier;
  CameraController? _controller;
  bool _isInitializing = false;
  ContinuousVideoCameraFailure? _cameraFailure;
  bool _suspendedByLifecycle = false;
  bool _disposed = false;
  int _initGeneration = 0;
  int _loopGeneration = 0;
  ContinuousVideoTap? _tapMarker;
  final ContinuousVideoTapQueue _tapQueue = ContinuousVideoTapQueue();
  Completer<void> _wakeSignal = Completer<void>();

  @override
  void initState() {
    super.initState();
    if (!supportsCameraPreview) return;
    WidgetsBinding.instance.addObserver(this);
    final notifier = ref.read(continuousVideoProvider.notifier);
    _notifier = notifier;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _disposed) return;
      notifier.startSession();
      unawaited(_initializeCamera());
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!supportsCameraPreview) return;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      if (_controller != null) {
        _suspendedByLifecycle = true;
        _suspendCamera();
      }
      return;
    }
    if (state == AppLifecycleState.resumed && _suspendedByLifecycle) {
      _suspendedByLifecycle = false;
      unawaited(_initializeCamera());
    }
  }

  @override
  void dispose() {
    _disposed = true;
    if (supportsCameraPreview) {
      WidgetsBinding.instance.removeObserver(this);
      _initGeneration++;
      _stopLoop();
      final controller = _controller;
      _controller = null;
      if (controller != null) {
        unawaited(controller.dispose());
      }
      final notifier = _notifier;
      if (notifier != null) {
        unawaited(notifier.endSession());
      }
    }
    super.dispose();
  }

  void _wake() {
    if (!_wakeSignal.isCompleted) _wakeSignal.complete();
  }

  Future<void> _interruptibleDelay(Duration duration, int generation) async {
    if (!mounted || generation != _loopGeneration) return;
    final wake = _wakeSignal;
    await Future.any([Future<void>.delayed(duration), wake.future]);
    if (wake.isCompleted) {
      _wakeSignal = Completer<void>();
    }
  }

  Future<void> _initializeCamera() async {
    if (!mounted || _disposed || !supportsCameraPreview) return;
    final initGeneration = ++_initGeneration;
    final previous = _controller;
    _controller = null;
    _stopLoop();
    if (previous != null) {
      final notifier = _notifier;
      if (notifier != null) unawaited(notifier.endSession());
      unawaited(previous.dispose());
    }
    _tapQueue.clear();
    setState(() {
      _isInitializing = true;
      _cameraFailure = null;
      _tapMarker = null;
    });

    try {
      final cameras = await availableCameras();
      if (!mounted || _disposed || initGeneration != _initGeneration) return;
      if (cameras.isEmpty) {
        _setCameraFailure(
          initGeneration,
          ContinuousVideoCameraFailure.unavailable,
        );
        return;
      }
      CameraDescription? chosen;
      for (final camera in cameras) {
        if (camera.lensDirection == CameraLensDirection.back) {
          chosen = camera;
          break;
        }
      }
      chosen ??= cameras.first;
      final controller = CameraController(
        chosen,
        ResolutionPreset.high,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.jpeg,
      );
      await controller.initialize();
      if (!mounted || _disposed || initGeneration != _initGeneration) {
        unawaited(controller.dispose());
        return;
      }
      if (!shouldActivateInitializedCamera(
        WidgetsBinding.instance.lifecycleState,
      )) {
        unawaited(controller.dispose());
        _suspendedByLifecycle = true;
        _tapQueue.clear();
        if (mounted && !_disposed) {
          setState(() {
            _isInitializing = false;
            _cameraFailure = null;
            _tapMarker = null;
          });
        }
        return;
      }
      _controller = controller;
      setState(() {
        _isInitializing = false;
        _cameraFailure = null;
      });
      _startLoop();
    } on CameraException catch (error) {
      Log.warning(
        'Continuous video camera failed: ${error.code} ${error.description}',
      );
      final failure = switch (error.code) {
        'CameraAccessDenied' ||
        'CameraAccessDeniedWithoutPrompt' ||
        'CameraAccessRestricted' =>
          ContinuousVideoCameraFailure.permissionDenied,
        _ => ContinuousVideoCameraFailure.unavailable,
      };
      _setCameraFailure(initGeneration, failure);
    } catch (error) {
      Log.warning('Continuous video camera failed: $error');
      _setCameraFailure(
        initGeneration,
        ContinuousVideoCameraFailure.unavailable,
      );
    }
  }

  void _setCameraFailure(
    int initGeneration,
    ContinuousVideoCameraFailure failure,
  ) {
    if (!mounted || _disposed || initGeneration != _initGeneration) return;
    setState(() {
      _isInitializing = false;
      _cameraFailure = failure;
    });
  }

  void _stopLoop() {
    _loopGeneration++;
    _wake();
  }

  void _startLoop() {
    final generation = ++_loopGeneration;
    _tapQueue.clear();
    unawaited(_runLoop(generation));
  }

  Future<void> _runLoop(int generation) async {
    final notifier = _notifier;
    if (notifier == null) return;
    while (mounted && !_disposed && generation == _loopGeneration) {
      final target = ref.read(continuousVideoTargetProvider);
      final generations = ref.read(activeGenerationsProvider);
      final onDeviceBusy =
          target.isReady &&
          target.server != null &&
          target.server!.isOnDevice &&
          generations.values.any((generation) => generation.isOnDevice);
      if (!target.isReady || onDeviceBusy) {
        await _interruptibleDelay(
          const Duration(milliseconds: 400),
          generation,
        );
        continue;
      }
      final controller = _controller;
      if (controller == null || !controller.value.isInitialized) {
        await _interruptibleDelay(
          const Duration(milliseconds: 400),
          generation,
        );
        continue;
      }

      if (!mounted || _disposed || generation != _loopGeneration) return;
      final pendingTap = _tapQueue.takePending();
      final screenSize = MediaQuery.sizeOf(context);
      final cropAspectRatio = screenSize.height > 0
          ? screenSize.width / screenSize.height
          : null;
      final locale = Localizations.localeOf(context);
      try {
        final shot = await controller.takePicture();
        if (!mounted || _disposed || generation != _loopGeneration) {
          await _safeDelete(shot.path);
          return;
        }
        final bytes = await shot.readAsBytes();
        await _safeDelete(shot.path);
        if (!mounted || _disposed || generation != _loopGeneration) return;

        final prepared = await prepareContinuousVideoFrame(
          bytes,
          cropAspectRatio: cropAspectRatio,
        );
        if (!mounted || _disposed || generation != _loopGeneration) return;

        final outcome = await notifier.analyzeFrame(
          prepared,
          languageName: continuousVideoLanguageName(locale),
          languageCode: continuousVideoLanguageCode(locale),
          tap: pendingTap,
        );
        if (!mounted || _disposed) return;
        if (pendingTap != null &&
            _tapQueue.pending == null &&
            _tapMarker != null) {
          setState(() => _tapMarker = null);
        }
        if (generation != _loopGeneration) return;
        if (_tapQueue.pending != null) continue;

        final delay = switch (outcome) {
          ContinuousVideoFrameOutcome.updated => const Duration(
            milliseconds: 700,
          ),
          ContinuousVideoFrameOutcome.unchanged => const Duration(
            milliseconds: 1500,
          ),
          ContinuousVideoFrameOutcome.failed => const Duration(seconds: 3),
          ContinuousVideoFrameOutcome.busy ||
          ContinuousVideoFrameOutcome.notReady ||
          ContinuousVideoFrameOutcome.skipped => const Duration(
            milliseconds: 400,
          ),
        };
        await _interruptibleDelay(delay, generation);
      } on CameraException catch (error) {
        Log.warning(
          'Continuous video capture failed: ${error.code} '
          '${error.description}',
        );
        if (mounted && generation == _loopGeneration) {
          unawaited(notifier.endSession());
          _showCaptureFailure();
        }
        return;
      } catch (error) {
        Log.warning('Continuous video frame preparation failed: $error');
        if (generation != _loopGeneration) return;
        _tapQueue.restoreIfUnsuperseded(pendingTap);
        await _interruptibleDelay(const Duration(seconds: 1), generation);
      }
    }
  }

  void _showCaptureFailure() {
    if (!mounted || _disposed) return;
    _initGeneration++;
    _stopLoop();
    final controller = _controller;
    _controller = null;
    if (controller != null) {
      unawaited(controller.dispose());
    }
    _tapQueue.clear();
    setState(() {
      _isInitializing = false;
      _cameraFailure = ContinuousVideoCameraFailure.unavailable;
      _tapMarker = null;
    });
  }

  void _suspendCamera() {
    _initGeneration++;
    _stopLoop();
    final controller = _controller;
    _controller = null;
    final notifier = _notifier;
    if (notifier != null) {
      unawaited(notifier.endSession());
    }
    if (controller != null) {
      unawaited(controller.dispose());
    }
    _tapQueue.clear();
    if (mounted) {
      setState(() {
        _isInitializing = false;
        _tapMarker = null;
      });
    }
  }

  void _handlePreviewTap(ContinuousVideoTap tap) {
    if (!mounted || _disposed) return;
    _tapQueue.request(tap);
    setState(() {
      _tapMarker = tap;
    });
    _wake();
  }

  Future<void> _safeDelete(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    if (!supportsCameraPreview) {
      return ContinuousVideoUnsupported(
        onClose: () => Navigator.of(context).maybePop(),
      );
    }
    final state = ref.watch(continuousVideoProvider);
    final target = ref.watch(continuousVideoTargetProvider);
    final generations = ref.watch(activeGenerationsProvider);
    final modelBusy =
        target.issue == ContinuousVideoTargetIssue.none &&
        target.isReady &&
        target.server != null &&
        target.server!.isOnDevice &&
        generations.values.any((generation) => generation.isOnDevice);
    final controller = _controller;
    final preview = controller != null && controller.value.isInitialized
        ? ContinuousVideoCameraPreview(controller: controller)
        : const SizedBox.expand();

    return ShadTheme(
      data: AppTheme.darkShadTheme,
      child: Theme(
        data: AppTheme.darkTheme,
        child: AnnotatedRegion<SystemUiOverlayStyle>(
          value: const SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: Brightness.light,
            statusBarBrightness: Brightness.dark,
            systemNavigationBarColor: Colors.black,
            systemNavigationBarIconBrightness: Brightness.light,
          ),
          child: ContinuousVideoView(
            preview: preview,
            state: state,
            targetIssue: target.issue,
            modelLabel: target.modelLabel,
            modelBusy: modelBusy,
            isCameraStarting: _isInitializing,
            cameraFailure: _cameraFailure,
            tapMarker: _tapMarker,
            onPreviewTap: _handlePreviewTap,
            onClose: () => Navigator.of(context).maybePop(),
            onChooseModel: () {
              showModalBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                useSafeArea: true,
                builder: (_) => const ModelPickerSheet(),
              );
            },
            onRetryCamera: () {
              _suspendedByLifecycle = false;
              unawaited(_initializeCamera());
            },
            onOpenSettings: () {
              _suspendedByLifecycle = true;
              unawaited(openAppSettings());
            },
          ),
        ),
      ),
    );
  }
}
