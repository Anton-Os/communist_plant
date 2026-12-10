/// A run of text with one style inside a [Rich_Block].
class Rich_Span {
  const Rich_Span(this.text, { this.bold = false, this.italic = false, this.code = false, this.strike = false, this.link });

  final String text;
  final bool bold;
  final bool italic;
  final bool code;
  final bool strike;
  /// Where the span links to (http, https, mailto or tel only). Null: not a link.
  final String? link;

  bool get isLink => link != null;
  bool get isPlain => !bold && !italic && !code && !strike && link == null;

  bool sameStyle(Rich_Span other) =>
      bold == other.bold && italic == other.italic && code == other.code && strike == other.strike && link == other.link;

  Rich_Span withText(String value) => Rich_Span(value, bold: bold, italic: italic, code: code, strike: strike, link: link);

  @override
  bool operator ==(Object other) => other is Rich_Span && other.text == text && sameStyle(other);

  @override
  int get hashCode => Object.hash(text, bold, italic, code, strike, link);

  @override
  String toString() => '${bold ? '**' : ''}${italic ? '_' : ''}$text${italic ? '_' : ''}${bold ? '**' : ''}${link == null ? '' : ' <$link>'}';
}

enum Rich_Block_Kind { paragraph, bullet, numbered, heading, quote }

/// A paragraph, list item, heading or quote.
class Rich_Block {
  const Rich_Block(this.kind, this.spans, { this.depth = 0, this.number = 0, this.level = 0 });

  final Rich_Block_Kind kind;
  final List<Rich_Span> spans;
  /// Nesting of list items (0 = top level).
  final int depth;
  /// The number of a numbered item.
  final int number;
  /// 1-6 for headings.
  final int level;

  bool get isListItem => kind == Rich_Block_Kind.bullet || kind == Rich_Block_Kind.numbered;

  /// The text without formatting (links show their text).
  String get plainText => spans.map((s) => s.text).join();

  @override
  String toString() => '${kind.name}${isListItem ? '($depth${kind == Rich_Block_Kind.numbered ? ', #$number' : ''})' : ''}: ${spans.join()}';
}

/// The light Markdown that chat models write, for showing companion replies: **bold**, *italic* / _italic_,
/// `code`, ~~strike~~, `[links](https://...)`, bare URLs, "- " / "* " / "• " bullets (nested by indenting),
/// "1." numbered items, "#" headings and "> " quotes. Emoji are plain text and pass straight through.
///
/// Parsing never fails: anything that isn't well-formed stays as literal text. Only http, https, mailto and tel
/// links are recognized, so a reply can't carry a `javascript:` link.
class Rich_Text_Format {
  Rich_Text_Format._();

  static final RegExp _bullet = RegExp(r'^(\s*)[-*•+‣◦▪]\s+(.*)$');
  static final RegExp _numbered = RegExp(r'^(\s*)(\d{1,3})[.)]\s+(.*)$');
  static final RegExp _heading = RegExp(r'^\s{0,3}(#{1,6})\s+(.*?)\s*#*\s*$');
  static final RegExp _quote = RegExp(r'^\s{0,3}>\s?(.*)$');
  static final RegExp _rule = RegExp(r'^\s{0,3}(?:[-*_]\s*){3,}$');
  static final RegExp _fence = RegExp(r'^\s*```');

  /// Splits [text] into blocks with styled spans.
  static List<Rich_Block> parse(String text) {
    final List<Rich_Block> blocks = <Rich_Block>[];
    final List<String> lines = text.replaceAll('\r\n', '\n').split('\n');
    // the block being built: its kind, text lines and list details
    Rich_Block_Kind? kind;
    final List<String> buffer = <String>[];
    int depth = 0, number = 0, level = 0;

    void flush() {
      if (kind == null) return;
      final String joined = buffer.join('\n').trim();
      if (joined.isNotEmpty || kind == Rich_Block_Kind.bullet || kind == Rich_Block_Kind.numbered) {
        blocks.add(Rich_Block(kind!, parseInline(joined), depth: depth, number: number, level: level));
      }
      kind = null;
      buffer.clear();
      depth = 0;
      number = 0;
      level = 0;
    }

    bool inFence = false;
    for (final String line in lines) {
      if (_fence.hasMatch(line)) { // ``` code blocks: kept as one code paragraph
        if (inFence) {
          blocks.add(Rich_Block(Rich_Block_Kind.paragraph, <Rich_Span>[ Rich_Span(buffer.join('\n'), code: true) ]));
          buffer.clear();
          inFence = false;
        } else {
          flush();
          inFence = true;
        }
        continue;
      }
      if (inFence) { buffer.add(line); continue; }

      if (line.trim().isEmpty) { flush(); continue; }
      if (_rule.hasMatch(line)) { flush(); continue; } // "---"
      final Match? heading = _heading.firstMatch(line);
      if (heading != null) {
        flush();
        kind = Rich_Block_Kind.heading;
        level = heading.group(1)!.length;
        buffer.add(heading.group(2)!);
        flush();
        continue;
      }
      final Match? bullet = _bullet.firstMatch(line);
      if (bullet != null && !_isEmphasisLine(line)) {
        flush();
        kind = Rich_Block_Kind.bullet;
        depth = _depthOf(bullet.group(1)!);
        buffer.add(bullet.group(2)!);
        continue;
      }
      final Match? numbered = _numbered.firstMatch(line);
      if (numbered != null) {
        flush();
        kind = Rich_Block_Kind.numbered;
        depth = _depthOf(numbered.group(1)!);
        number = int.parse(numbered.group(2)!);
        buffer.add(numbered.group(3)!);
        continue;
      }
      final Match? quote = _quote.firstMatch(line);
      if (quote != null) {
        if (kind != Rich_Block_Kind.quote) { flush(); kind = Rich_Block_Kind.quote; }
        buffer.add(quote.group(1)!);
        continue;
      }
      // continuation: an indented line goes on the list item above; anything else continues a paragraph
      if ((kind == Rich_Block_Kind.bullet || kind == Rich_Block_Kind.numbered) && line.startsWith(RegExp(r'\s'))) {
        buffer.add(line.trim());
        continue;
      }
      if (kind != Rich_Block_Kind.paragraph) { flush(); kind = Rich_Block_Kind.paragraph; }
      buffer.add(line.trimRight());
    }
    if (inFence && buffer.isNotEmpty) blocks.add(Rich_Block(Rich_Block_Kind.paragraph, <Rich_Span>[ Rich_Span(buffer.join('\n'), code: true) ]));
    else flush();
    return blocks;
  }

  /// "*really* important" is emphasis, not a bullet: a "*" marker counts as a bullet only when the rest of the
  /// line doesn't close it as emphasis.
  static bool _isEmphasisLine(String line) {
    final String t = line.trimLeft();
    if (!t.startsWith('*')) return false;
    if (t.startsWith('* ')) return false; // "* item"
    return true;
  }

  static int _depthOf(String indent) {
    final int width = indent.replaceAll('\t', '    ').length;
    return (width / 2).floor().clamp(0, 4).toInt();
  }

  // ------------ Inline ------------ //

  static final RegExp _link = RegExp(r'\[([^\]\n]+)\]\(\s*<?((?:https?://|mailto:|tel:|www\.)[^\s<>()]+(?:\([^\s<>()]*\)[^\s<>()]*)*)>?(?:\s+"[^"\n]*")?\s*\)', caseSensitive: false);
  static final RegExp _autoLink = RegExp(r'<((?:https?://|mailto:)[^\s<>]+)>', caseSensitive: false);
  static final RegExp _bareUrl = RegExp(r'(?:https?://|www\.)[^\s<>]+', caseSensitive: false);
  static const String _escapable = r'\`*_{}[]()#+-.!~>|';

  /// The styled spans of one block's text.
  static List<Rich_Span> parseInline(String text) => _merge(_inline(text, const Rich_Span('')));

  static List<Rich_Span> _inline(String s, Rich_Span style) {
    final List<Rich_Span> out = <Rich_Span>[];
    final StringBuffer plain = StringBuffer();
    void flush() {
      if (plain.isEmpty) return;
      out.add(style.withText(plain.toString()));
      plain.clear();
    }
    int i = 0;
    while (i < s.length) {
      final String ch = s[i];
      // \* and friends are literal
      if (ch == '\\' && i + 1 < s.length && _escapable.contains(s[i + 1])) {
        plain.write(s[i + 1]);
        i += 2;
        continue;
      }
      // `code`
      if (ch == '`') {
        final int end = s.indexOf('`', i + 1);
        if (end > i + 1) {
          flush();
          out.add(Rich_Span(s.substring(i + 1, end), bold: style.bold, italic: style.italic, code: true, link: style.link));
          i = end + 1;
          continue;
        }
      }
      // [text](url)
      if (ch == '[' && style.link == null) {
        final Match? m = _link.matchAsPrefix(s, i);
        if (m != null) {
          flush();
          out.addAll(_inline(m.group(1)!, _withLink(style, _href(m.group(2)!))));
          i = m.end;
          continue;
        }
      }
      // <https://...>
      if (ch == '<' && style.link == null) {
        final Match? m = _autoLink.matchAsPrefix(s, i);
        if (m != null) {
          flush();
          out.add(_withLink(style, m.group(1)!).withText(m.group(1)!));
          i = m.end;
          continue;
        }
      }
      // bare https://... or www....
      if ((ch == 'h' || ch == 'H' || ch == 'w' || ch == 'W') && style.link == null && (i == 0 || !_isWordChar(s[i - 1]) && s[i - 1] != '/')) {
        final Match? m = _bareUrl.matchAsPrefix(s, i);
        if (m != null) {
          final String url = _trimUrl(m.group(0)!);
          if (url.length > 8) {
            flush();
            out.add(_withLink(style, _href(url)).withText(url));
            i += url.length;
            continue;
          }
        }
      }
      // **bold**, __bold__, *italic*, _italic_
      if (ch == '*' || ch == '_') {
        final bool isDouble = i + 1 < s.length && s[i + 1] == ch;
        final String delim = isDouble ? '$ch$ch' : ch;
        final int close = _findClose(s, i, delim);
        if (close != -1) {
          flush();
          final String inner = s.substring(i + delim.length, close);
          final Rich_Span inside = isDouble
              ? Rich_Span('', bold: true, italic: style.italic, code: style.code, strike: style.strike, link: style.link)
              : Rich_Span('', bold: style.bold, italic: true, code: style.code, strike: style.strike, link: style.link);
          out.addAll(_inline(inner, inside));
          i = close + delim.length;
          continue;
        }
      }
      // ~~strike~~
      if (ch == '~' && i + 1 < s.length && s[i + 1] == '~') {
        final int close = s.indexOf('~~', i + 2);
        if (close > i + 2 && s[i + 2] != ' ') {
          flush();
          out.addAll(_inline(s.substring(i + 2, close),
              Rich_Span('', bold: style.bold, italic: style.italic, code: style.code, strike: true, link: style.link)));
          i = close + 2;
          continue;
        }
      }
      plain.write(ch);
      i++;
    }
    flush();
    return out;
  }

  /// Where the emphasis opened at [open] with [delim] closes, or -1. Openers must be followed by a non-space,
  /// closers preceded by one; underscores only count at word edges (snake_case stays as it is).
  static int _findClose(String s, int open, String delim) {
    final int start = open + delim.length;
    if (start >= s.length || s[start] == ' ' || s[start] == delim[0]) return -1;
    final bool underscore = delim[0] == '_';
    if (underscore && open > 0 && _isWordChar(s[open - 1])) return -1;
    int from = start + 1;
    while (true) {
      final int close = s.indexOf(delim, from);
      if (close == -1) return -1;
      final bool spaceBefore = s[close - 1] == ' ';
      final int after = close + delim.length;
      final bool longerRun = after < s.length && s[after] == delim[0]; // "***" / "**" seen from a single "*"
      final bool wordAfter = underscore && after < s.length && _isWordChar(s[after]);
      if (!spaceBefore && !longerRun && !wordAfter) return close;
      from = close + 1;
    }
  }

  static bool _isWordChar(String c) => RegExp(r'[A-Za-z0-9]').hasMatch(c);

  /// Drops trailing punctuation from a bare URL ("see https://x.com." → "https://x.com"), keeping balanced ")".
  static String _trimUrl(String url) {
    String u = url;
    while (u.isNotEmpty) {
      final String last = u[u.length - 1];
      if ('.,;:!?\'"*_~'.contains(last)) { u = u.substring(0, u.length - 1); continue; }
      if (last == ')' && '('.allMatches(u).length < ')'.allMatches(u).length) { u = u.substring(0, u.length - 1); continue; }
      if (last == ']' && '['.allMatches(u).length < ']'.allMatches(u).length) { u = u.substring(0, u.length - 1); continue; }
      break;
    }
    return u;
  }

  static String _href(String url) => url.toLowerCase().startsWith('www.') ? 'https://$url' : url;

  static Rich_Span _withLink(Rich_Span style, String link) =>
      Rich_Span('', bold: style.bold, italic: style.italic, code: style.code, strike: style.strike, link: link);

  static List<Rich_Span> _merge(List<Rich_Span> spans) {
    final List<Rich_Span> out = <Rich_Span>[];
    for (final Rich_Span span in spans) {
      if (span.text.isEmpty) continue;
      if (out.isNotEmpty && out.last.sameStyle(span)) out[out.length - 1] = out.last.withText(out.last.text + span.text);
      else out.add(span);
    }
    return out;
  }

  // ------------ Plain text ------------ //

  /// [text] without formatting: bullets become "•", numbered items keep their number, links keep their text
  /// (text-to-speech, notifications, previews).
  static String toPlain(String text) => parse(text).map((b) => switch (b.kind) {
    Rich_Block_Kind.bullet => '${'  ' * b.depth}• ${b.plainText}',
    Rich_Block_Kind.numbered => '${'  ' * b.depth}${b.number}. ${b.plainText}',
    _ => b.plainText,
  }).join('\n');

  /// A short one-line version of [text] for small bubbles: plain text, list items joined with " · ", cut after
  /// [maxSentences] sentences or [maxChars] characters (at a word, with "…"). Emoji are kept.
  static String condense(String text, { int maxChars = 140, int maxSentences = 2 }) {
    final List<Rich_Block> blocks = parse(text);
    if (blocks.isEmpty) return '';
    final StringBuffer out = StringBuffer();
    for (final Rich_Block b in blocks) {
      final String part = b.plainText.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (part.isEmpty) continue;
      if (out.isNotEmpty) out.write(b.isListItem ? ' · ' : (RegExp(r'[.!?…:]$').hasMatch(out.toString()) ? ' ' : '. '));
      out.write(part);
      if (out.length > maxChars * 2) break;
    }
    String s = out.toString();
    // sentence limit
    final Iterable<Match> ends = RegExp(r'[.!?…](?:["”’)]*)(?=\s|$)').allMatches(s);
    if (ends.length > maxSentences) s = s.substring(0, ends.elementAt(maxSentences - 1).end);
    if (s.length <= maxChars) return s.trim();
    String cut = s.substring(0, maxChars);
    final int space = cut.lastIndexOf(' ');
    if (space > maxChars ~/ 2) cut = cut.substring(0, space);
    return '${cut.replaceFirst(RegExp(r'[\s,;:·\-–—]+$'), '')}…';
  }

  /// The links in [text] (text and address), in order, without duplicates.
  static List<({String text, String url})> links(String text) {
    final List<({String text, String url})> found = <({String text, String url})>[];
    for (final Rich_Block b in parse(text)) {
      for (final Rich_Span s in b.spans) {
        if (s.link != null && !found.any((f) => f.url == s.link)) found.add((text: s.text, url: s.link!));
      }
    }
    return found;
  }

  /// True when [text] has anything beyond plain sentences (lists, emphasis, links, headings...).
  static bool hasFormatting(String text) {
    final List<Rich_Block> blocks = parse(text);
    return blocks.any((b) => b.kind != Rich_Block_Kind.paragraph || b.spans.any((s) => !s.isPlain));
  }
}
