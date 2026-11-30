/// Small, dependency-free keyword search used by the stores (notes, memories) to find what's relevant
/// to a message before it goes to a language model. Not semantic search, but fast, offline and predictable.
class Text_Search {
  static const Set<String> stopWords = <String>{
    'a', 'an', 'and', 'are', 'as', 'at', 'be', 'been', 'but', 'by', 'can', 'could', 'did', 'do', 'does', 'for', 'from',
    'had', 'has', 'have', 'he', 'her', 'his', 'how', 'i', 'if', 'in', 'into', 'is', 'it', 'its', 'just', 'me', 'my',
    'of', 'on', 'or', 'our', 'she', 'so', 'than', 'that', 'the', 'their', 'them', 'then', 'there', 'they', 'this',
    'to', 'was', 'we', 'were', 'what', 'when', 'where', 'which', 'who', 'why', 'will', 'with', 'would', 'you', 'your',
    'im', 'ive', 'dont', 'about', 'any', 'some', 'all', 'get', 'got', 'also', 'very', 'really', 'too', 'up', 'out',
    'please', 'tell', 'know', 'think', 'remember', 'note', 'notes',
  };

  static final RegExp _nonWord = RegExp(r"[^a-z0-9#]+");

  /// Lower-case words worth matching on: stop words, apostrophes and one-letter words removed,
  /// and a light plural/-ing stem so "runs", "running" and "run" meet.
  static List<String> tokens(String text) {
    final String cleaned = text.toLowerCase().replaceAll("'", '').replaceAll('’', '');
    return cleaned
        .split(_nonWord)
        .where((w) => w.length > 1 && !stopWords.contains(w))
        .map(stem)
        .toList();
  }

  static String stem(String word) {
    if (word.startsWith('#')) word = word.substring(1);
    if (word.length > 5 && word.endsWith('ing')) return word.substring(0, word.length - 3);
    if (word.length > 4 && word.endsWith('ies')) return '${word.substring(0, word.length - 3)}y';
    if (word.length > 3 && word.endsWith('s') && !word.endsWith('ss')) return word.substring(0, word.length - 1);
    return word;
  }

  /// How well [text] matches [query]: the share of the query's words found in the text (0.0 - 1.0),
  /// with a small bonus when the whole query appears as a phrase.
  static double score(String query, String text) {
    final List<String> q = tokens(query).toSet().toList();
    if (q.isEmpty) return 0.0;
    final Set<String> t = tokens(text).toSet();
    final int hits = q.where(t.contains).length;
    double s = hits / q.length;
    if (hits > 0 && text.toLowerCase().contains(query.toLowerCase().trim())) s += 0.25;
    return (s > 1.0) ? 1.0 : s;
  }

  /// The [limit] best matches for [query] among [items], best first, dropping those under [minScore].
  static List<T> rank<T>(String query, Iterable<T> items, String Function(T item) textOf, { int limit = 5, double minScore = 0.2 }) {
    final List<(T, double)> scored = <(T, double)>[];
    for (final T item in items) {
      final double s = score(query, textOf(item));
      if (s >= minScore) scored.add((item, s));
    }
    scored.sort((a, b) => b.$2.compareTo(a.$2));
    return scored.take(limit).map((e) => e.$1).toList();
  }
}
