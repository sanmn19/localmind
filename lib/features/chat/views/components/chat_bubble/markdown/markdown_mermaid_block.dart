import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:localmind/l10n/app_localizations.dart';
import 'package:mermaid_flutter/mermaid_flutter.dart';

import 'markdown_code_block.dart';

/// True when a fenced code block's info string asks for a Mermaid diagram
/// (e.g. ```mermaid or ```mermaid title=flow).
bool isMermaidFence(String infoString) {
  final label = infoString.trim().split(RegExp(r'\s+')).first.toLowerCase();
  return label == 'mermaid';
}

/// Renders a ```mermaid fenced block as a native Flutter diagram with copy
/// and tap-to-expand fullscreen pan/zoom, falling back to a readable error
/// panel + source if the diagram fails to parse.
class MarkdownMermaidBlock extends StatelessWidget {
  const MarkdownMermaidBlock({
    super.key,
    required this.language,
    required this.code,
    required this.isDark,
    this.allowFullscreen = true,
  });

  final String language;
  final String code;
  final bool isDark;

  /// Overlay cards host the markdown in a small floating window, so their
  /// built-in fullscreen dialog would be clipped; they disable expansion.
  final bool allowFullscreen;

  String get _source =>
      code.endsWith('\n') ? code.substring(0, code.length - 1) : code;

  MermaidTheme get _mermaidTheme =>
      isDark ? MermaidTheme.darkTheme : MermaidTheme.defaultTheme;

  Future<void> _openFullscreen(BuildContext context) {
    final colors = CodeBlockColors(isDark: isDark);
    return showDialog<void>(
      context: context,
      barrierColor: Colors.black54,
      builder: (dialogContext) {
        final l10n = AppLocalizations.of(dialogContext)!;
        return Dialog.fullscreen(
          backgroundColor: colors.background,
          child: SafeArea(
            child: Column(
              children: [
                Container(
                  height: 52,
                  color: colors.header,
                  padding: const EdgeInsetsDirectional.only(start: 14, end: 4),
                  child: Row(
                    children: [
                      HugeIcon(
                        icon: HugeIcons.strokeRoundedFlowchart01,
                        size: 18,
                        color: colors.muted,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Mermaid',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: colors.text,
                          ),
                        ),
                      ),
                      IconButton(
                        key: const ValueKey('mermaid_fullscreen_close'),
                        tooltip: l10n.close,
                        icon: HugeIcon(
                          icon: HugeIcons.strokeRoundedCancel01,
                          size: 20,
                          color: colors.muted,
                        ),
                        onPressed: () => Navigator.of(dialogContext).pop(),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: MermaidView(
                    source: _source,
                    theme: _mermaidTheme,
                    backgroundColor: colors.background,
                    errorBuilder: (context, error) => _MermaidErrorBody(
                      source: _source,
                      error: error,
                      isDark: isDark,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = CodeBlockColors(isDark: isDark);
    return Container(
      key: const ValueKey('markdown_mermaid_block'),
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        color: colors.background,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _MermaidHeader(
            code: _source,
            colors: colors,
            onExpand: allowFullscreen
                ? () => unawaited(_openFullscreen(context))
                : null,
          ),
          GestureDetector(
            key: const ValueKey('mermaid_diagram_preview'),
            behavior: HitTestBehavior.opaque,
            onTap: allowFullscreen
                ? () => unawaited(_openFullscreen(context))
                : null,
            child: Container(
              constraints: const BoxConstraints(maxHeight: 300),
              padding: const EdgeInsets.all(12),
              child: _MermaidPreview(
                source: _source,
                theme: _mermaidTheme,
                isDark: isDark,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// In-chat diagram preview with pinch-to-zoom and two-finger pan. At the
/// fitted scale the diagram has no slack to pan, so one-finger drags still
/// scroll the chat; after pinching in, dragging pans the enlarged diagram.
class _MermaidPreview extends StatefulWidget {
  const _MermaidPreview({
    required this.source,
    required this.theme,
    required this.isDark,
  });

  final String source;
  final MermaidTheme theme;
  final bool isDark;

  @override
  State<_MermaidPreview> createState() => _MermaidPreviewState();
}

class _MermaidPreviewState extends State<_MermaidPreview> {
  static const double _minScale = 1.0;
  static const double _maxScale = 5.0;

  final TransformationController _transformationController =
      TransformationController();
  Size? _sceneSize;
  Size _viewportSize = Size.zero;
  double _gestureStartScale = 1.0;
  Offset? _referenceFocalPoint;

  @override
  void dispose() {
    _transformationController.dispose();
    super.dispose();
  }

  void _handleSceneChanged(RenderScene scene) {
    final width = scene.size.width;
    final height = scene.size.height;
    if (width <= 0 || height <= 0) return;
    final next = Size(width, height);
    if (next == _sceneSize || !mounted) return;
    setState(() => _sceneSize = next);
  }

  bool get _isZoomed =>
      _transformationController.value.getMaxScaleOnAxis() > _minScale + 0.01;

  void _handleScaleStart(ScaleStartDetails details) {
    _gestureStartScale = _transformationController.value.getMaxScaleOnAxis();
    _referenceFocalPoint = _transformationController.toScene(
      details.localFocalPoint,
    );
  }

  void _handleScaleUpdate(ScaleUpdateDetails details) {
    final current = _transformationController.value;
    final currentScale = current.getMaxScaleOnAxis();
    final desiredScale = (_gestureStartScale * details.scale).clamp(
      _minScale,
      _maxScale,
    );
    final scaleChange = desiredScale / currentScale;
    final next = current.clone();
    if ((scaleChange - 1.0).abs() > 1e-6) {
      next.scaleByDouble(scaleChange, scaleChange, scaleChange, 1);
    }

    final focalScene = _scenePoint(next, details.localFocalPoint);
    final reference = _referenceFocalPoint;
    if (reference != null) {
      final delta = focalScene - reference;
      next.translateByDouble(delta.dx, delta.dy, 0, 1);
    }

    // Keep the viewport covered by the scaled diagram: no blank gaps and no
    // panning slack at fit scale, so one-finger drags fall through to chat.
    final viewport = _viewportSize;
    final scale = next.getMaxScaleOnAxis();
    final minX = viewport.width * (1 - scale);
    final minY = viewport.height * (1 - scale);
    final translation = next.getTranslation();
    next.setTranslationRaw(
      translation.x.clamp(minX, 0.0),
      translation.y.clamp(minY, 0.0),
      0.0,
    );

    _transformationController.value = next;
    _referenceFocalPoint = _transformationController.toScene(
      details.localFocalPoint,
    );
  }

  void _handleScaleEnd(ScaleEndDetails details) {
    _referenceFocalPoint = null;
  }

  static Offset _scenePoint(Matrix4 matrix, Offset viewportPoint) {
    return MatrixUtils.transformPoint(Matrix4.inverted(matrix), viewportPoint);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        final scene = _sceneSize;
        final double height;
        if (scene != null && scene.width > 0 && scene.height > 0) {
          height = (maxWidth * scene.height / scene.width).clamp(72.0, 276.0);
        } else {
          // First frame before Mermaid reports the laid-out scene size.
          height = (maxWidth * 0.5).clamp(120.0, 240.0);
        }
        _viewportSize = Size(maxWidth, height);
        final gestureSettings = MediaQuery.maybeGestureSettingsOf(context);
        return SizedBox(
          width: maxWidth,
          height: height,
          child: RawGestureDetector(
            behavior: HitTestBehavior.opaque,
            gestures: <Type, GestureRecognizerFactory>{
              _MermaidScaleGestureRecognizer:
                  GestureRecognizerFactoryWithHandlers<
                    _MermaidScaleGestureRecognizer
                  >(
                    () => _MermaidScaleGestureRecognizer(
                      debugOwner: this,
                      isZoomed: () => _isZoomed,
                    ),
                    (recognizer) {
                      recognizer
                        ..onStart = _handleScaleStart
                        ..onUpdate = _handleScaleUpdate
                        ..onEnd = _handleScaleEnd
                        ..gestureSettings = gestureSettings;
                    },
                  ),
            },
            child: InteractiveViewer(
              key: const ValueKey('mermaid_diagram_zoom'),
              transformationController: _transformationController,
              minScale: _minScale,
              maxScale: _maxScale,
              panEnabled: true,
              scaleEnabled: true,
              clipBehavior: Clip.hardEdge,
              child: FittedBox(
                fit: BoxFit.contain,
                child: MermaidDiagram(
                  source: widget.source,
                  theme: widget.theme,
                  onSceneChanged: _handleSceneChanged,
                  errorBuilder: (context, error) => _MermaidErrorBody(
                    source: widget.source,
                    error: error,
                    isDark: widget.isDark,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Scale recognizer that claims two-finger gestures as soon as the second
/// pointer lands (and one-finger drags once zoomed). Without this, the
/// ancestor `SelectionArea`'s horizontal-drag recognizer eagerly wins the
/// arena on Android while a slow pinch is still building span, so the diagram
/// never zooms inside a chat message. Claiming early also keeps the chat
/// scroller from stealing two-finger pans.
class _MermaidScaleGestureRecognizer extends ScaleGestureRecognizer {
  _MermaidScaleGestureRecognizer({super.debugOwner, required this.isZoomed});

  final bool Function() isZoomed;
  int _pointerCount = 0;

  @override
  void handleEvent(PointerEvent event) {
    super.handleEvent(event);
    if (event is PointerDownEvent) {
      _pointerCount++;
      if (_pointerCount >= 2) {
        resolve(GestureDisposition.accepted);
      }
    } else if (event is PointerMoveEvent && _pointerCount == 1) {
      if (isZoomed()) {
        resolve(GestureDisposition.accepted);
      }
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      _pointerCount = math.max(0, _pointerCount - 1);
    }
  }
}

class _MermaidHeader extends StatefulWidget {
  const _MermaidHeader({
    required this.code,
    required this.colors,
    required this.onExpand,
  });

  final String code;
  final CodeBlockColors colors;
  final VoidCallback? onExpand;

  @override
  State<_MermaidHeader> createState() => _MermaidHeaderState();
}

class _MermaidHeaderState extends State<_MermaidHeader> {
  bool _copied = false;
  Timer? _resetTimer;

  @override
  void dispose() {
    _resetTimer?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.code));
    if (!mounted) return;
    setState(() => _copied = true);
    _resetTimer?.cancel();
    _resetTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final colors = widget.colors;
    return Container(
      height: 36,
      color: colors.header,
      padding: const EdgeInsetsDirectional.only(start: 14, end: 4),
      child: Row(
        children: [
          HugeIcon(
            icon: HugeIcons.strokeRoundedFlowchart01,
            size: 15,
            color: colors.muted,
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              'Mermaid',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: colors.muted,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          TextButton.icon(
            onPressed: _copy,
            style: TextButton.styleFrom(
              foregroundColor: colors.muted,
              minimumSize: const Size(0, 32),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              textStyle: const TextStyle(fontSize: 12.5),
            ),
            icon: HugeIcon(
              icon: _copied
                  ? HugeIcons.strokeRoundedTick01
                  : HugeIcons.strokeRoundedCopy01,
              size: 15,
              color: colors.muted,
            ),
            label: Text(_copied ? l10n.copied : l10n.copy),
          ),
          if (widget.onExpand != null)
            IconButton(
              key: const ValueKey('mermaid_fullscreen_button'),
              tooltip: 'Fullscreen diagram',
              visualDensity: VisualDensity.compact,
              iconSize: 17,
              color: colors.muted,
              icon: HugeIcon(
                icon: HugeIcons.strokeRoundedFullScreen,
                size: 17,
                color: colors.muted,
              ),
              onPressed: widget.onExpand,
            ),
        ],
      ),
    );
  }
}

class _MermaidErrorBody extends StatelessWidget {
  const _MermaidErrorBody({
    required this.source,
    required this.error,
    required this.isDark,
  });

  final String source;
  final Object error;
  final bool isDark;

  @override
  Widget build(BuildContext context) {
    final colors = CodeBlockColors(isDark: isDark);
    final l10n = AppLocalizations.of(context)!;
    return Container(
      key: const ValueKey('mermaid_render_error'),
      constraints: const BoxConstraints(maxWidth: 320),
      padding: const EdgeInsets.all(12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              HugeIcon(
                icon: HugeIcons.strokeRoundedAlert02,
                size: 15,
                color: const Color(0xFFB00020),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  l10n.error_with_message(error.toString()),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xFFB00020),
                    fontSize: 12,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SelectableText(
            source,
            style: TextStyle(
              fontFamily: 'monospace',
              fontFamilyFallback: const ['Menlo', 'Roboto Mono', 'Courier'],
              fontSize: 12,
              height: 1.35,
              color: colors.text,
            ),
          ),
        ],
      ),
    );
  }
}
