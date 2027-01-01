/// A point of interest on the visible camera preview.
///
/// [x] and [y] are normalized to `0..1` from the top-left of the preview. The
/// encoded frame is center-cropped to the preview's aspect ratio, so the same
/// coordinates map directly onto the frame sent to the model.
class ContinuousVideoTap {
  const ContinuousVideoTap({required this.x, required this.y})
    : assert(x >= 0 && x <= 1),
      assert(y >= 0 && y <= 1);

  final double x;
  final double y;
}
