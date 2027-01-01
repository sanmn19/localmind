import 'dart:ui' show AppLifecycleState;

import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/continuous_video/data/continuous_video_capture_policy.dart';
import 'package:localmind/features/continuous_video/data/continuous_video_tap.dart';

void main() {
  test('camera activation requires a resumed lifecycle when known', () {
    expect(shouldActivateInitializedCamera(AppLifecycleState.resumed), isTrue);
    expect(shouldActivateInitializedCamera(null), isTrue);
    expect(shouldActivateInitializedCamera(AppLifecycleState.paused), isFalse);
    expect(shouldActivateInitializedCamera(AppLifecycleState.hidden), isFalse);
    expect(
      shouldActivateInitializedCamera(AppLifecycleState.inactive),
      isFalse,
    );
    expect(
      shouldActivateInitializedCamera(AppLifecycleState.detached),
      isFalse,
    );
  });

  test(
    'a failed capture restores its tap unless a newer tap superseded it',
    () {
      final queue = ContinuousVideoTapQueue();
      const first = ContinuousVideoTap(x: 0.25, y: 0.75);
      const newer = ContinuousVideoTap(x: 0.8, y: 0.2);

      queue.request(first);
      expect(queue.takePending(), same(first));
      expect(queue.pending, isNull);
      queue.restoreIfUnsuperseded(first);
      expect(queue.pending, same(first));

      expect(queue.takePending(), same(first));
      queue.request(newer);
      queue.restoreIfUnsuperseded(first);
      expect(queue.pending, same(newer));

      queue.clear();
      expect(queue.pending, isNull);
    },
  );
}
