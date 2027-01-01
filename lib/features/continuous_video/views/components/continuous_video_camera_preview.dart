import 'package:camera/camera.dart';
import 'package:flutter/material.dart';

/// Fills the available area with the camera preview using cover cropping,
/// accounting for the landscape-oriented sensor size in portrait mode.
class ContinuousVideoCameraPreview extends StatelessWidget {
  const ContinuousVideoCameraPreview({super.key, required this.controller});

  final CameraController controller;

  @override
  Widget build(BuildContext context) {
    final previewSize = controller.value.previewSize;
    if (previewSize == null ||
        previewSize.width <= 0 ||
        previewSize.height <= 0) {
      final aspect = controller.value.aspectRatio;
      return AspectRatio(
        aspectRatio: aspect > 0 ? aspect : 1,
        child: CameraPreview(controller),
      );
    }
    final portrait = MediaQuery.orientationOf(context) == Orientation.portrait;
    final width = portrait ? previewSize.height : previewSize.width;
    final height = portrait ? previewSize.width : previewSize.height;
    return ClipRect(
      child: FittedBox(
        fit: BoxFit.cover,
        child: SizedBox(
          width: width,
          height: height,
          child: CameraPreview(controller),
        ),
      ),
    );
  }
}
