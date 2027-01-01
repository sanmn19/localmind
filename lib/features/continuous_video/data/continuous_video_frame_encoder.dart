import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Crops, downscales, and JPEG-encodes one captured camera frame off the UI
/// isolate. [cropAspectRatio] is the visible preview's width / height; when
/// supplied, the image is center-cropped to that ratio so preview tap
/// coordinates map 1:1 onto the encoded frame.
Future<Uint8List> prepareContinuousVideoFrame(
  Uint8List sourceJpeg, {
  int maxDimension = 1024,
  int quality = 78,
  double? cropAspectRatio,
}) {
  return Isolate.run(
    () => _encodeContinuousVideoFrame(
      sourceJpeg,
      maxDimension,
      quality,
      cropAspectRatio,
    ),
  );
}

Uint8List _encodeContinuousVideoFrame(
  Uint8List sourceJpeg,
  int maxDimension,
  int quality,
  double? cropAspectRatio,
) {
  img.Image? decoded;
  try {
    decoded = img.decodeImage(sourceJpeg);
  } catch (_) {
    decoded = null;
  }
  if (decoded == null) {
    throw const FormatException('Invalid JPEG frame');
  }
  var image = img.bakeOrientation(decoded);

  if (cropAspectRatio != null &&
      cropAspectRatio > 0 &&
      image.width > 0 &&
      image.height > 0) {
    final current = image.width / image.height;
    if (current > cropAspectRatio) {
      final targetWidth = (image.height * cropAspectRatio)
          .round()
          .clamp(1, image.width)
          .toInt();
      final x = ((image.width - targetWidth) / 2).round();
      image = img.copyCrop(
        image,
        x: x,
        y: 0,
        width: targetWidth,
        height: image.height,
      );
    } else if (current < cropAspectRatio) {
      final targetHeight = (image.width / cropAspectRatio)
          .round()
          .clamp(1, image.height)
          .toInt();
      final y = ((image.height - targetHeight) / 2).round();
      image = img.copyCrop(
        image,
        x: 0,
        y: y,
        width: image.width,
        height: targetHeight,
      );
    }
  }

  final maxSide = image.width > image.height ? image.width : image.height;
  if (maxSide > maxDimension) {
    image = image.width >= image.height
        ? img.copyResize(
            image,
            width: maxDimension,
            interpolation: img.Interpolation.average,
          )
        : img.copyResize(
            image,
            height: maxDimension,
            interpolation: img.Interpolation.average,
          );
  }

  return Uint8List.fromList(img.encodeJpg(image, quality: quality));
}
