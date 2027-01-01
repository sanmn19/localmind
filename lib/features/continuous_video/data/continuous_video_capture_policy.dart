import 'dart:ui' show AppLifecycleState;

import 'continuous_video_tap.dart';

/// A freshly initialized camera may only start the preview/capture loop while
/// the app is actually in the foreground.
bool shouldActivateInitializedCamera(AppLifecycleState? lifecycleState) {
  return lifecycleState == null || lifecycleState == AppLifecycleState.resumed;
}

/// Holds the latest tap waiting to be consumed by the capture loop. If that
/// capture attempt fails before reaching the model, the tap is restored unless
/// a newer tap has already superseded it.
class ContinuousVideoTapQueue {
  ContinuousVideoTap? _pending;

  ContinuousVideoTap? get pending => _pending;

  void request(ContinuousVideoTap tap) {
    _pending = tap;
  }

  ContinuousVideoTap? takePending() {
    final tap = _pending;
    _pending = null;
    return tap;
  }

  void restoreIfUnsuperseded(ContinuousVideoTap? attempted) {
    if (attempted != null && _pending == null) {
      _pending = attempted;
    }
  }

  void clear() {
    _pending = null;
  }
}
