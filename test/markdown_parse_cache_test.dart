import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gpt_markdown/gpt_markdown.dart';

/// Mounts a [GptMarkdown] for [text]. Each call replaces the whole tree, so a
/// preceding mount is torn down first — the same lifecycle a virtualized list
/// drives when a bubble scrolls out of and back into the cache extent.
Future<void> _pump(
  WidgetTester tester,
  String text, {
  bool isStreaming = false,
  TextStyle? style,
}) {
  return tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: GptMarkdown(text, isStreaming: isStreaming, style: style),
      ),
    ),
  );
}

void main() {
  setUp(MarkdownComponent.debugResetCaches);

  testWidgets('reuses cached spans when the same message re-mounts', (
    tester,
  ) async {
    const md = 'Hello **world** with `code` and a [link](https://x.com).';

    await _pump(tester, md);
    expect(MarkdownComponent.debugGenerateCount, 1);
    expect(MarkdownComponent.debugSpanCacheLength, 1);

    // Scroll out of the cache extent, then back in: re-mount the same message.
    await tester.pumpWidget(const SizedBox());
    await _pump(tester, md);

    // Cache hit — no second top-level parse.
    expect(MarkdownComponent.debugGenerateCount, 1);
    expect(MarkdownComponent.debugSpanCacheLength, 1);
  });

  testWidgets('streaming tail bypasses the cache and re-parses each mount', (
    tester,
  ) async {
    const md = 'partial assistant reply';

    await _pump(tester, md, isStreaming: true);
    expect(MarkdownComponent.debugGenerateCount, 1);
    expect(MarkdownComponent.debugSpanCacheLength, 0); // not cached

    await tester.pumpWidget(const SizedBox());
    await _pump(tester, md, isStreaming: true);
    expect(MarkdownComponent.debugGenerateCount, 2); // re-parsed
    expect(MarkdownComponent.debugSpanCacheLength, 0);
  });

  testWidgets('different text style yields a separate cache entry', (
    tester,
  ) async {
    const md = 'Style aware **text**';

    // The cache key mirrors GptMarkdownConfig.isSame, whose first field is
    // `style`. Callers recolor per theme by passing a different style, so a
    // style change must not return the previously-cached spans.
    await _pump(tester, md, style: const TextStyle(color: Color(0xFFFF0000)));
    expect(MarkdownComponent.debugSpanCacheLength, 1);
    final afterFirst = MarkdownComponent.debugGenerateCount;

    await tester.pumpWidget(const SizedBox());
    await _pump(tester, md, style: const TextStyle(color: Color(0xFF0000FF)));

    expect(MarkdownComponent.debugGenerateCount, afterFirst + 1);
    expect(MarkdownComponent.debugSpanCacheLength, 2);
  });

  testWidgets('different component sets yield separate cache entries', (
    tester,
  ) async {
    const md = '# Not a heading here';

    Future<void> pumpWith(List<MarkdownComponent>? components) =>
        tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: GptMarkdown(md, components: components)),
          ),
        );

    await pumpWith(null);
    expect(find.text('# Not a heading here', findRichText: true), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await pumpWith([CodeBlockMd()]);

    expect(MarkdownComponent.debugSpanCacheLength, 2);
    expect(
      find.text('# Not a heading here', findRichText: true),
      findsOneWidget,
    );

    // Fresh instances of the same types still hit the cache.
    final parses = MarkdownComponent.debugGenerateCount;
    await tester.pumpWidget(const SizedBox());
    await pumpWith([CodeBlockMd()]);
    expect(MarkdownComponent.debugGenerateCount, parses);
  });

  testWidgets('compiled-regex caches are reused across parses, not rebuilt', (
    tester,
  ) async {
    await _pump(tester, 'one **two** three');
    final (combined1, anchored1) = MarkdownComponent.debugRegexCacheSizes;
    expect(combined1, greaterThan(0));
    expect(anchored1, greaterThan(0));

    // A different message re-parses but must not grow the regex caches —
    // the grammar's pattern set is fixed, so nothing is recompiled.
    await tester.pumpWidget(const SizedBox());
    await _pump(tester, 'four _five_ six [a](https://b.com)');
    final (combined2, anchored2) = MarkdownComponent.debugRegexCacheSizes;
    expect(combined2, combined1);
    expect(anchored2, anchored1);
  });

  // Note: the original crash ("deactivated widget's ancestor") came from
  // _cacheKey doing Theme.of/GptMarkdownTheme.of in initState during a
  // SliverLayoutBuilder layout callback. The fix removes every ancestor lookup
  // from the key, so it cannot throw that error by construction. A faithful
  // widget-test repro needs scroll-time element *deactivation* (not just a
  // first mount), which isn't reliable to stage here — verified instead by
  // running the app. The cache tests above already fail if _cacheKey throws on
  // a normal mount.
}
