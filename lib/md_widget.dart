part of 'gpt_markdown.dart';

/// It creates a markdown widget closed to each other.
class MdWidget extends StatefulWidget {
  const MdWidget(
    this.context,
    this.exp,
    this.includeGlobalComponents, {
    super.key,
    required this.config,
    this.isStreaming = false,
    this.fadeDuration = const Duration(milliseconds: 300),
    this.fadeCurve = const StreamingFadeCurve(),
  });

  /// The expression to be displayed.
  final String exp;
  final BuildContext context;

  /// Whether to include global components.
  final bool includeGlobalComponents;

  /// The configuration of the markdown widget.
  final GptMarkdownConfig config;

  /// When true, newly appended characters are faded in over [fadeDuration]
  /// using the [fadeCurve]. Each chunk of new characters animates
  /// independently so that rapid token arrivals do not cancel previous
  /// fade-ins.
  final bool isStreaming;

  /// How long each chunk of new characters takes to fade from fully
  /// transparent to fully opaque. Defaults to 300 ms.
  final Duration fadeDuration;

  /// The easing curve applied to the fade-in animation.
  ///
  /// Defaults to [StreamingFadeCurve] which reaches ~90 % opacity at 30 %
  /// of [fadeDuration] and slowly completes over the remaining 70 %.
  final Curve fadeCurve;

  @override
  State<MdWidget> createState() => _MdWidgetState();
}

class _MdWidgetState extends State<MdWidget>
    with SingleTickerProviderStateMixin {
  List<InlineSpan> list = [];

  /// Each segment tracks a range of characters and when its fade started.
  final List<_FadeSegment> _segments = [];

  /// Ticker that drives rebuilds while any segment is still animating.
  Ticker? _ticker;

  /// Accumulated elapsed milliseconds across ticker start/stop cycles.
  int _accumulatedMs = 0;

  /// Base offset saved when the ticker was last (re)started, so that
  /// [Ticker.elapsed] (which resets on start) can be added to it.
  int _tickerBaseMs = 0;

  @override
  void initState() {
    super.initState();
    list = _generate(widget.context);
  }

  /// Generates the span list for the current [MdWidget.exp], reusing a
  /// previously-parsed result when one is cached.
  ///
  /// A virtualized list (chat, feed, …) destroys and recreates this [State]
  /// every time a bubble scrolls out of and back into the cache extent, which
  /// otherwise re-runs the full markdown parse from scratch. Caching the
  /// top-level span list keyed by the source plus a value-signature of the
  /// active style/theme makes scroll re-entry an O(1) lookup.
  ///
  /// Two cases are never cached and always re-parse:
  ///  * the streaming tail ([MdWidget.isStreaming]) — [didUpdateWidget] diffs
  ///    character growth between renders to drive the fade-in, which a cache
  ///    hit would defeat; and
  ///  * inline sub-parses (`!includeGlobalComponents`) — cheap recursive
  ///    fragments handled inside [MarkdownComponent.generate].
  List<InlineSpan> _generate(BuildContext context) {
    if (widget.isStreaming || !widget.includeGlobalComponents) {
      return MarkdownComponent.generate(
        context,
        widget.exp,
        widget.config,
        widget.includeGlobalComponents,
      );
    }
    final key = _cacheKey();
    final cached = _spanCache.get(key);
    if (cached != null) return cached;
    final spans = MarkdownComponent.generate(
      context,
      widget.exp,
      widget.config,
      widget.includeGlobalComponents,
    );
    _spanCache.put(key, spans);
    return spans;
  }

  /// Cache key for [_generate]: the markdown source plus a value-signature of
  /// the exact [GptMarkdownConfig] fields that [GptMarkdownConfig.isSame] uses
  /// to decide a re-parse. Matching that field set keeps the cache precisely as
  /// correct as the widget's own update logic would be.
  ///
  /// Reads nothing from the ancestor tree (no Theme.of / GptMarkdownTheme.of):
  /// this runs in initState, and inside a SliverLayoutBuilder layout callback an
  /// inherited-widget lookup there throws ("deactivated widget's ancestor").
  /// Theme-driven differences still reach the cache through config.style, the
  /// same way the package itself decides to reparse.
  ///
  /// The component sets are keyed by type, not identity: callers rebuild the
  /// lists every build, but the same text parsed with a different syntax set
  /// (e.g. full markdown vs. a restricted one) must not share spans.
  String _cacheKey() {
    final c = widget.config;
    final sig = Object.hash(
      c.style,
      c.textAlign,
      c.textScaler,
      c.maxLines,
      c.overflow,
      c.followLinkColor,
      c.textDirection,
      _componentsSignature(c.components),
      _componentsSignature(c.inlineComponents),
    );
    return '${widget.exp} $sig';
  }

  static int? _componentsSignature(List<MarkdownComponent>? components) =>
      components == null
          ? null
          : Object.hashAll(components.map((e) => e.runtimeType));

  void _onTick(Duration elapsed) {
    _accumulatedMs = _tickerBaseMs + elapsed.inMilliseconds;

    // Discard segments whose fade has fully completed.
    final fadeDurationMs = widget.fadeDuration.inMilliseconds;
    _segments.removeWhere(
      (s) => (_accumulatedMs - s.startMs) >= fadeDurationMs,
    );

    if (_segments.isEmpty) {
      _tickerBaseMs = _accumulatedMs;
      _ticker?.stop();
    }

    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(covariant MdWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.exp != widget.exp ||
        !oldWidget.config.isSame(widget.config)) {
      final oldCharCount = _countRenderChars(list);

      list = _generate(context);

      final newCharCount = _countRenderChars(list);

      if (widget.isStreaming && newCharCount > oldCharCount) {
        _segments.add(_FadeSegment(
          fromChar: oldCharCount,
          toChar: newCharCount,
          startMs: _accumulatedMs,
        ));

        _ticker ??= createTicker(_onTick);
        if (!_ticker!.isActive) {
          _tickerBaseMs = _accumulatedMs;
          _ticker!.start();
        }
      }
    }
  }

  @override
  void dispose() {
    _ticker?.dispose();
    super.dispose();
  }

  /// Returns the current opacity for the character at [charIndex].
  double _opacityAt(int charIndex) {
    final fadeDurationMs = widget.fadeDuration.inMilliseconds;
    for (final seg in _segments) {
      if (charIndex >= seg.fromChar && charIndex < seg.toChar) {
        final ageMs = _accumulatedMs - seg.startMs;
        final linear = (ageMs / fadeDurationMs).clamp(0.0, 1.0);
        return widget.fadeCurve.transform(linear);
      }
    }
    return 1.0;
  }

  @override
  Widget build(BuildContext context) {
    // Keep rendering with fade as long as any segment is still animating,
    // even after isStreaming turns false (so the last tokens finish their fade).
    if (_segments.isNotEmpty) {
      final fadedList = _applyFade(list, _opacityAt, widget.config.style);
      return widget.config.getRich(
        TextSpan(children: fadedList, style: widget.config.style?.copyWith()),
      );
    }

    return widget.config.getRich(
      TextSpan(children: list, style: widget.config.style?.copyWith()),
    );
  }

  // ---------------------------------------------------------------------------
  // Render-character counting
  // ---------------------------------------------------------------------------

  static int _countRenderChars(List<InlineSpan> spans) {
    int count = 0;
    for (final span in spans) {
      count += _countSpanChars(span);
    }
    return count;
  }

  static int _countSpanChars(InlineSpan span) {
    if (span is TextSpan) {
      int c = span.text?.length ?? 0;
      if (span.children != null) {
        for (final child in span.children!) {
          c += _countSpanChars(child);
        }
      }
      return c;
    } else if (span is WidgetSpan) {
      return 1; // Widget replacement character
    }
    return 0;
  }

  // ---------------------------------------------------------------------------
  // Per-token fade application (multi-segment)
  // ---------------------------------------------------------------------------

  /// Walks the span tree and applies per-character opacity using [opacityAt].
  static List<InlineSpan> _applyFade(
    List<InlineSpan> spans,
    double Function(int) opacityAt,
    TextStyle? baseStyle,
  ) {
    final result = <InlineSpan>[];
    int offset = 0;
    for (final span in spans) {
      final r = _fadeSpan(span, opacityAt, offset, baseStyle);
      result.add(r.span);
      offset = r.endOffset;
    }
    return result;
  }

  static ({InlineSpan span, int endOffset}) _fadeSpan(
    InlineSpan span,
    double Function(int) opacityAt,
    int startOffset,
    TextStyle? baseStyle,
  ) {
    if (span is TextSpan) {
      return _fadeTextSpan(span, opacityAt, startOffset, baseStyle);
    }
    if (span is WidgetSpan) {
      final opacity = opacityAt(startOffset);
      if (opacity < 1.0) {
        return (
          span: WidgetSpan(
            alignment: span.alignment,
            baseline: span.baseline,
            child: Opacity(opacity: opacity, child: span.child),
          ),
          endOffset: startOffset + 1,
        );
      }
      return (span: span, endOffset: startOffset + 1);
    }
    return (span: span, endOffset: startOffset);
  }

  static ({InlineSpan span, int endOffset}) _fadeTextSpan(
    TextSpan span,
    double Function(int) opacityAt,
    int startOffset,
    TextStyle? baseStyle,
  ) {
    final textLen = span.text?.length ?? 0;
    final textEnd = startOffset + textLen;
    final effectiveStyle = span.style ?? baseStyle;

    // ---- Process children (offset begins after this span's own text) ----
    List<InlineSpan>? processedChildren;
    int childrenEnd = textEnd;
    if (span.children != null && span.children!.isNotEmpty) {
      processedChildren = [];
      int childOff = textEnd;
      for (final child in span.children!) {
        final r = _fadeSpan(child, opacityAt, childOff, effectiveStyle);
        processedChildren.add(r.span);
        childOff = r.endOffset;
      }
      childrenEnd = childOff;
    }

    // ---- No text: just pass children through ----
    if (textLen == 0) {
      return (
        span: TextSpan(
          text: span.text,
          style: span.style,
          children: processedChildren,
          recognizer: span.recognizer,
          semanticsLabel: span.semanticsLabel,
        ),
        endOffset: childrenEnd,
      );
    }

    // ---- Build runs of same-opacity characters ----
    final runs = <({int start, int end, double opacity})>[];
    double currentOpacity = opacityAt(startOffset);
    int runStart = 0;

    for (int i = 1; i < textLen; i++) {
      final op = opacityAt(startOffset + i);
      if (op != currentOpacity) {
        runs.add((start: runStart, end: i, opacity: currentOpacity));
        currentOpacity = op;
        runStart = i;
      }
    }
    runs.add((start: runStart, end: textLen, opacity: currentOpacity));

    // Single run, fully visible — no changes needed.
    if (runs.length == 1 && runs.first.opacity >= 1.0) {
      return (
        span: TextSpan(
          text: span.text,
          style: span.style,
          children: processedChildren,
          recognizer: span.recognizer,
          semanticsLabel: span.semanticsLabel,
        ),
        endOffset: childrenEnd,
      );
    }

    // Single run, uniform sub-1 opacity.
    if (runs.length == 1) {
      final fadedColor = _fadedColor(effectiveStyle?.color, runs.first.opacity);
      return (
        span: TextSpan(
          text: span.text,
          style: (effectiveStyle ?? const TextStyle())
              .copyWith(color: fadedColor),
          children: processedChildren,
          recognizer: span.recognizer,
          semanticsLabel: span.semanticsLabel,
        ),
        endOffset: childrenEnd,
      );
    }

    // Multiple runs — split text into separately-styled spans.
    final children = <InlineSpan>[];
    for (final run in runs) {
      final runText = span.text!.substring(run.start, run.end);
      if (run.opacity >= 1.0) {
        children.add(TextSpan(text: runText, style: span.style));
      } else {
        final fadedColor = _fadedColor(effectiveStyle?.color, run.opacity);
        children.add(TextSpan(
          text: runText,
          style: (span.style ?? baseStyle ?? const TextStyle())
              .copyWith(color: fadedColor),
        ));
      }
    }
    if (processedChildren != null) {
      children.addAll(processedChildren);
    }

    return (
      span: TextSpan(
        children: children,
        style: span.style,
        recognizer: span.recognizer,
        semanticsLabel: span.semanticsLabel,
      ),
      endOffset: childrenEnd,
    );
  }

  static Color _fadedColor(Color? color, double opacity) {
    final c = color ?? Colors.white;
    return c.withValues(alpha: opacity);
  }
}

/// Process-wide bounded LRU cache of top-level markdown span lists, shared by
/// every [MdWidget]. See [_MdWidgetState._generate] for what is (and isn't)
/// cached and why reusing the span lists across widget instances is safe
/// (spans hold only immutable widget configs — no live recognizers or render
/// objects — so each mount inflates its own elements).
final _MarkdownSpanCache _spanCache = _MarkdownSpanCache(128);

class _MarkdownSpanCache {
  _MarkdownSpanCache(this.capacity);

  final int capacity;

  // A plain Map is insertion-ordered (LinkedHashMap), so the first key is the
  // least-recently-used once we re-insert on every access.
  final Map<String, List<InlineSpan>> _entries = {};

  List<InlineSpan>? get(String key) {
    final hit = _entries.remove(key);
    if (hit != null) _entries[key] = hit; // promote to most-recently-used
    return hit;
  }

  void put(String key, List<InlineSpan> spans) {
    _entries.remove(key);
    _entries[key] = spans;
    if (_entries.length > capacity) {
      _entries.remove(_entries.keys.first); // evict least-recently-used
    }
  }

  int get length => _entries.length;

  void clear() => _entries.clear();
}

/// Tracks a range of characters and the time its fade animation started.
class _FadeSegment {
  final int fromChar;
  final int toChar;
  final int startMs;

  const _FadeSegment({
    required this.fromChar,
    required this.toChar,
    required this.startMs,
  });
}

/// A [Curve] optimised for streaming text fade-in.
///
/// Reaches approximately 90 % opacity at 30 % of the animation duration,
/// then eases slowly to 100 % over the remaining 70 %.
///
/// The underlying function is `f(t) = 1 − (1 − t) ^ 6.5`.
///
/// This is the default curve used by [GptMarkdown] when
/// [GptMarkdown.isStreaming] is `true`.
class StreamingFadeCurve extends Curve {
  /// Creates a [StreamingFadeCurve].
  const StreamingFadeCurve();

  @override
  double transformInternal(double t) {
    return 1.0 - pow(1.0 - t, 6.5);
  }
}

/// A custom table column width.
class CustomTableColumnWidth extends TableColumnWidth {
  @override
  double maxIntrinsicWidth(Iterable<RenderBox> cells, double containerWidth) {
    double width = 50;
    for (var each in cells) {
      each.layout(const BoxConstraints(), parentUsesSize: true);
      width = max(width, each.size.width);
    }
    return min(containerWidth, width);
  }

  @override
  double minIntrinsicWidth(Iterable<RenderBox> cells, double containerWidth) {
    return 50;
  }
}
