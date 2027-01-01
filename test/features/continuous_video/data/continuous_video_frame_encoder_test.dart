import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:localmind/features/continuous_video/data/continuous_video_frame_encoder.dart';

void main() {
  test('downscales landscape and portrait frames without upscaling', () async {
    final landscape = Uint8List.fromList(
      img.encodeJpg(img.Image(width: 1600, height: 1200), quality: 90),
    );
    final decoded = img.decodeJpg(
      await prepareContinuousVideoFrame(landscape),
    )!;
    expect(decoded.width, 1024);
    expect(decoded.height, 768);

    final portrait = Uint8List.fromList(
      img.encodeJpg(img.Image(width: 900, height: 1600), quality: 90),
    );
    final portraitOut = img.decodeJpg(
      await prepareContinuousVideoFrame(portrait),
    )!;
    expect(portraitOut.width, 576);
    expect(portraitOut.height, 1024);

    final small = Uint8List.fromList(
      img.encodeJpg(img.Image(width: 320, height: 200), quality: 90),
    );
    final smallOut = img.decodeJpg(await prepareContinuousVideoFrame(small))!;
    expect(smallOut.width, 320);
    expect(smallOut.height, 200);
  });

  test(
    'center-crops to the preview aspect so tap coordinates map 1:1',
    () async {
      final landscape = Uint8List.fromList(
        img.encodeJpg(img.Image(width: 1600, height: 1200), quality: 90),
      );
      final cropped = img.decodeJpg(
        await prepareContinuousVideoFrame(landscape, cropAspectRatio: 0.5),
      )!;
      expect(cropped.width, 512);
      expect(cropped.height, 1024);
    },
  );

  test('rejects invalid image bytes', () async {
    await expectLater(
      prepareContinuousVideoFrame(Uint8List.fromList([1, 2, 3])),
      throwsA(isA<FormatException>()),
    );
  });
}
