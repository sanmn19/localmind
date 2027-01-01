enum VideoFactSource { auto, tap }

/// One accepted continuous-video caption, persisted as a JSONL line in the
/// separate video-facts history file. Frames themselves are never stored.
class VideoFact {
  const VideoFact({
    required this.capturedAt,
    required this.caption,
    required this.languageCode,
    required this.serverId,
    required this.modelId,
    required this.source,
    this.intent,
    this.tapX,
    this.tapY,
  });

  final DateTime capturedAt;
  final String caption;
  final String languageCode;
  final String serverId;
  final String modelId;
  final VideoFactSource source;

  /// The model's free-form, frame-derived intent for this caption.
  final String? intent;
  final double? tapX;
  final double? tapY;

  Map<String, dynamic> toJson() => {
    'capturedAt': capturedAt.toUtc().toIso8601String(),
    'caption': caption,
    'languageCode': languageCode,
    'serverId': serverId,
    'modelId': modelId,
    'source': source.name,
    if (intent != null && intent!.trim().isNotEmpty) 'intent': intent,
    if (tapX != null) 'tapX': tapX,
    if (tapY != null) 'tapY': tapY,
  };

  static VideoFact? fromJson(Map<String, dynamic> json) {
    final caption = json['caption'];
    if (caption is! String || caption.trim().isEmpty) return null;
    final capturedRaw = json['capturedAt'];
    if (capturedRaw is! String) return null;
    final capturedAt = DateTime.tryParse(capturedRaw);
    if (capturedAt == null) return null;
    final sourceRaw = json['source'];
    final VideoFactSource source;
    if (sourceRaw == VideoFactSource.tap.name) {
      source = VideoFactSource.tap;
    } else if (sourceRaw == VideoFactSource.auto.name) {
      source = VideoFactSource.auto;
    } else {
      return null;
    }
    double? readDouble(Object? value) => value is num ? value.toDouble() : null;
    return VideoFact(
      capturedAt: capturedAt.toUtc(),
      caption: caption,
      languageCode: json['languageCode'] as String? ?? '',
      serverId: json['serverId'] as String? ?? '',
      modelId: json['modelId'] as String? ?? '',
      source: source,
      intent: (json['intent'] as String?)?.trim().isEmpty == true
          ? null
          : (json['intent'] as String?),
      tapX: readDouble(json['tapX']),
      tapY: readDouble(json['tapY']),
    );
  }
}
