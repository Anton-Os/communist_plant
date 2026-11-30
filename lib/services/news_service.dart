import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'package:communist_plant/services/text/text_search.dart';

/// One RSS or Atom feed.
class News_Feed {
  const News_Feed(this.name, this.url, { this.topics = const <String>[] });

  final String name;
  final String url;
  /// What the feed covers ("tech", "science"...), used to pick feeds for a topic.
  final List<String> topics;
}

/// A headline.
class News_Item {
  const News_Item({ required this.title, this.link = '', this.summary = '', this.source = '', this.published });

  final String title;
  final String link;
  final String summary;
  final String source;
  final DateTime? published;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'title': title, 'link': link, 'summary': summary, 'source': source,
    if (published != null) 'published': published!.toUtc().toIso8601String(),
  };

  /// "Title (Source): summary" for a language model's context.
  String get brief => '$title${source.isEmpty ? '' : ' ($source)'}${summary.isEmpty ? '' : ': $summary'}';

  @override
  String toString() => title;
}

/// Headlines from public RSS / Atom feeds: no API key, no extra packages. Results are cached for [cacheFor].
/// Feed URLs change now and then; pass your own [feeds] to keep them current.
class News_Service {
  News_Service({ List<News_Feed>? feeds, http.Client? client, this.cacheFor = const Duration(minutes: 30), this.timeout = const Duration(seconds: 12) })
    : feeds = feeds ?? defaultFeeds,
      _client = client ?? http.Client();

  static const List<News_Feed> defaultFeeds = <News_Feed>[
    News_Feed('BBC News', 'https://feeds.bbci.co.uk/news/rss.xml', topics: <String>['world', 'general']),
    News_Feed('NPR', 'https://feeds.npr.org/1001/rss.xml', topics: <String>['us', 'general']),
    News_Feed('BBC Technology', 'https://feeds.bbci.co.uk/news/technology/rss.xml', topics: <String>['tech', 'technology', 'ai', 'computers', 'gadgets']),
    News_Feed('BBC Science', 'https://feeds.bbci.co.uk/news/science_and_environment/rss.xml', topics: <String>['science', 'space', 'climate', 'environment', 'nature', 'health']),
    News_Feed('BBC Business', 'https://feeds.bbci.co.uk/news/business/rss.xml', topics: <String>['business', 'money', 'economy', 'finance', 'markets']),
    News_Feed('BBC Entertainment', 'https://feeds.bbci.co.uk/news/entertainment_and_arts/rss.xml', topics: <String>['entertainment', 'movies', 'music', 'art', 'arts', 'tv', 'culture']),
  ];

  final List<News_Feed> feeds;
  final Duration cacheFor;
  final Duration timeout;

  /// The newest headlines across the general feeds.
  Future<List<News_Item>> latest({ int limit = 10 }) async {
    final List<News_Feed> general = feeds.where((f) => f.topics.contains('general')).toList();
    final List<News_Item> items = await _fetchAll(general.isEmpty ? feeds : general);
    return _newestFirst(items).take(limit).toList();
  }

  /// Headlines about any of [topics]: feeds that cover a topic, plus matching headlines from all feeds.
  /// Falls back to [latest] when nothing matches.
  Future<List<News_Item>> about(List<String> topics, { int limit = 8 }) async {
    final List<String> wanted = topics.map((t) => t.trim().toLowerCase()).where((t) => t.isNotEmpty).toList();
    if (wanted.isEmpty) return latest(limit: limit);
    final Set<News_Feed> topical = feeds.where((f) => f.topics.any((t) => wanted.any((w) => w.contains(t) || t.contains(w)))).toSet();
    final List<News_Item> all = await _fetchAll(feeds);
    final String query = wanted.join(' ');
    final List<News_Item> matching = Text_Search.rank<News_Item>(query, all, (i) => '${i.title} ${i.summary}', limit: limit, minScore: 0.01);
    final List<News_Item> fromTopical = _newestFirst(all.where((i) => topical.any((f) => f.name == i.source)).toList());
    final List<News_Item> merged = <News_Item>[];
    for (final News_Item i in <News_Item>[ ...matching, ...fromTopical ]) {
      if (!merged.any((m) => m.title == i.title)) merged.add(i);
      if (merged.length >= limit) break;
    }
    return merged.isEmpty ? latest(limit: limit) : merged;
  }

  Future<List<News_Item>> _fetchAll(List<News_Feed> list) async {
    final List<List<News_Item>> results = await Future.wait(list.map(fetchFeed));
    return results.expand((r) => r).toList();
  }

  /// One feed's items (cached). Empty when it can't be reached or parsed.
  Future<List<News_Item>> fetchFeed(News_Feed feed) async {
    final ({DateTime at, List<News_Item> items})? cached = _cache[feed.url];
    if (cached != null && DateTime.now().difference(cached.at) < cacheFor) return cached.items;
    try {
      final http.Response response = await _client.get(Uri.parse(feed.url)).timeout(timeout);
      if (response.statusCode != 200) {
        print('News_Service: ${feed.name} answered ${response.statusCode}');
        return cached?.items ?? const <News_Item>[];
      }
      final List<News_Item> items = parseFeed(utf8.decode(response.bodyBytes, allowMalformed: true), source: feed.name);
      _cache[feed.url] = (at: DateTime.now(), items: items);
      return items;
    } catch (e) {
      print('News_Service: ${feed.name} failed: $e');
      return cached?.items ?? const <News_Item>[];
    }
  }

  void clearCache() => _cache.clear();

  void dispose() => _client.close();

  // ------------ Parsing ------------ //

  static final RegExp _itemRe = RegExp(r'<(item|entry)\b[^>]*>([\s\S]*?)</\1>', caseSensitive: false);

  /// Items from an RSS 2.0 or Atom document. Tolerant of CDATA, entities and stray HTML in summaries.
  static List<News_Item> parseFeed(String xml, { String source = '' }) {
    final List<News_Item> items = <News_Item>[];
    for (final Match m in _itemRe.allMatches(xml)) {
      final String body = m.group(2)!;
      final String title = _clean(_tag(body, 'title'));
      if (title.isEmpty) continue;
      String link = _clean(_tag(body, 'link'));
      if (link.isEmpty) link = RegExp(r'''<link\b[^>]*href=["']([^"']+)["']''', caseSensitive: false).firstMatch(body)?.group(1) ?? ''; // Atom
      String summary = _clean(_tag(body, 'description'));
      if (summary.isEmpty) summary = _clean(_tag(body, 'summary'));
      if (summary.length > 280) summary = '${summary.substring(0, 277)}...';
      final String date = _clean(_tag(body, 'pubDate').isNotEmpty ? _tag(body, 'pubDate') : (_tag(body, 'published').isNotEmpty ? _tag(body, 'published') : _tag(body, 'updated')));
      items.add(News_Item(title: title, link: link, summary: summary, source: source, published: parseDate(date)));
    }
    return items;
  }

  static String _tag(String body, String name) {
    final Match? m = RegExp('<$name\\b[^>]*>([\\s\\S]*?)</$name>', caseSensitive: false).firstMatch(body);
    return m?.group(1) ?? '';
  }

  static String _clean(String raw) {
    String s = raw.trim();
    s = s.replaceAllMapped(RegExp(r'<!\[CDATA\[([\s\S]*?)\]\]>'), (m) => m.group(1)!);
    s = _decodeEntities(s); // entity-encoded HTML (&lt;p&gt;) becomes tags, removed next
    s = s.replaceAll(RegExp(r'<[^>]+>'), ' ');
    return s.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static String _decodeEntities(String s) => s
      .replaceAllMapped(RegExp(r'&#(\d+);'), (m) => String.fromCharCode(int.parse(m.group(1)!)))
      .replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) => String.fromCharCode(int.parse(m.group(1)!, radix: 16)))
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&#39;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&');

  static const Map<String, int> _months = <String, int>{
    'jan': 1, 'feb': 2, 'mar': 3, 'apr': 4, 'may': 5, 'jun': 6, 'jul': 7, 'aug': 8, 'sep': 9, 'oct': 10, 'nov': 11, 'dec': 12,
  };

  /// ISO-8601 (Atom) or RFC-822 ("Mon, 30 Nov 2026 14:05:00 GMT", RSS). Null when unreadable.
  static DateTime? parseDate(String text) {
    final String t = text.trim();
    if (t.isEmpty) return null;
    final DateTime? iso = DateTime.tryParse(t);
    if (iso != null) return iso.toLocal();
    final Match? m = RegExp(r'(\d{1,2})\s+([A-Za-z]{3})[a-z]*\s+(\d{2,4})\s+(\d{1,2}):(\d{2})(?::(\d{2}))?\s*([+-]\d{4}|[A-Za-z]{1,4})?').firstMatch(t);
    if (m == null) return null;
    final int? month = _months[m.group(2)!.toLowerCase()];
    if (month == null) return null;
    int year = int.parse(m.group(3)!);
    if (year < 100) year += 2000;
    DateTime utc = DateTime.utc(year, month, int.parse(m.group(1)!), int.parse(m.group(4)!), int.parse(m.group(5)!), int.tryParse(m.group(6) ?? '') ?? 0);
    final String zone = m.group(7) ?? 'GMT';
    final Match? offset = RegExp(r'^([+-])(\d{2})(\d{2})$').firstMatch(zone);
    if (offset != null) {
      final Duration d = Duration(hours: int.parse(offset.group(2)!), minutes: int.parse(offset.group(3)!));
      utc = (offset.group(1) == '+') ? utc.subtract(d) : utc.add(d);
    } else {
      const Map<String, int> zones = <String, int>{ 'EST': -5, 'EDT': -4, 'CST': -6, 'CDT': -5, 'MST': -7, 'MDT': -6, 'PST': -8, 'PDT': -7, 'BST': 1 };
      final int? hours = zones[zone.toUpperCase()];
      if (hours != null) utc = utc.subtract(Duration(hours: hours));
    }
    return utc.toLocal();
  }

  static List<News_Item> _newestFirst(List<News_Item> items) => List<News_Item>.of(items)
    ..sort((a, b) => (b.published ?? DateTime(1970)).compareTo(a.published ?? DateTime(1970)));

  final http.Client _client;
  final Map<String, ({DateTime at, List<News_Item> items})> _cache = <String, ({DateTime at, List<News_Item> items})>{};
}
