import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'package:communist_plant/services/text/chat.dart';
import 'package:communist_plant/services/text/text_search.dart';

/// What a [Web_Result] points at.
enum Web_Result_Kind {
  /// An ordinary web page from a search engine.
  web,
  /// A news story (RSS / news search).
  news,
  /// An encyclopedia article (Wikipedia).
  encyclopedia,
  /// A direct answer, abstract or definition (DuckDuckGo Instant Answers).
  instant,
}

/// One search hit: a page with a title, a link and a short snippet.
class Web_Result {
  const Web_Result({ required this.title, required this.url, this.snippet = '', this.source = '', this.published, this.kind = Web_Result_Kind.web });

  final String title;
  final String url;
  final String snippet;
  /// Who published it ("BBC News", "Wikipedia"). Empty: use [domain].
  final String source;
  final DateTime? published;
  final Web_Result_Kind kind;

  /// "bbc.co.uk" (without "www.").
  String get domain {
    String host = Uri.tryParse(url)?.host ?? '';
    if (host.startsWith('www.')) host = host.substring(4);
    return host;
  }

  /// [source], or the [domain] when there's no source name.
  String get sourceLabel => source.isNotEmpty ? source : domain;

  /// "Title (Source): snippet" for a language model's context.
  String get brief => '$title${sourceLabel.isEmpty ? '' : ' ($sourceLabel)'}${snippet.isEmpty ? '' : ': $snippet'}';

  /// A Markdown link to the page: `[Title](url)`.
  String get markdownLink => '[${title.replaceAll('[', '(').replaceAll(']', ')')}]($url)';

  Web_Result copyWith({ String? title, String? snippet, String? source, DateTime? published, Web_Result_Kind? kind }) => Web_Result(
    title: title ?? this.title, url: url, snippet: snippet ?? this.snippet, source: source ?? this.source,
    published: published ?? this.published, kind: kind ?? this.kind,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'title': title, 'url': url, 'snippet': snippet, 'source': source, 'kind': kind.name,
    if (published != null) 'published': published!.toUtc().toIso8601String(),
  };

  factory Web_Result.fromJson(Map<String, dynamic> json) => Web_Result(
    title: json['title'] as String? ?? '',
    url: json['url'] as String? ?? '',
    snippet: json['snippet'] as String? ?? '',
    source: json['source'] as String? ?? '',
    published: DateTime.tryParse(json['published'] as String? ?? '')?.toLocal(),
    kind: Web_Result_Kind.values.firstWhere((k) => k.name == json['kind'], orElse: () => Web_Result_Kind.web),
  );

  @override
  String toString() => '$title <$url>';
}

/// An answer to a question, written from web results, with the pages it came from.
class Web_Answer {
  const Web_Answer({ required this.question, required this.text, this.sources = const <Web_Result>[], this.fromModel = false });

  final String question;
  /// The answer. May contain light Markdown: **bold**, bullet points and `[links](https://...)` to [sources].
  final String text;
  /// The pages the answer was written from, most useful first.
  final List<Web_Result> sources;
  /// True when a language model wrote [text]; false when it was put together from the results directly.
  final bool fromModel;

  bool get isEmpty => text.trim().isEmpty;

  /// [text] followed by up to [max] source links, for places that can't show [sources] on their own.
  String withSourceLinks({ int max = 3 }) {
    final List<Web_Result> shown = sources.where((s) => !text.contains(s.url)).take(max).toList();
    if (shown.isEmpty) return text;
    return '$text\n\nSources: ${shown.map((s) => '[${s.sourceLabel}](${s.url})').join(' · ')}';
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'question': question, 'text': text, 'fromModel': fromModel, 'sources': sources.map((s) => s.toJson()).toList(),
  };

  factory Web_Answer.fromJson(Map<String, dynamic> json) => Web_Answer(
    question: json['question'] as String? ?? '',
    text: json['text'] as String? ?? '',
    fromModel: json['fromModel'] as bool? ?? false,
    sources: ((json['sources'] as List?) ?? const <dynamic>[]).whereType<Map>().map((m) => Web_Result.fromJson(Map<String, dynamic>.from(m))).toList(),
  );

  @override
  String toString() => text;
}

/// One RSS or Atom feed, used for top headlines.
class News_Feed {
  const News_Feed(this.name, this.url, { this.topics = const <String>[] });

  final String name;
  final String url;
  /// What the feed covers ("tech", "science"...), used to pick feeds for a topic.
  final List<String> topics;
}

// =====================================================================================================================
// Providers
// =====================================================================================================================

/// A place to search. Providers never throw from [search]: they return what they found, or nothing.
abstract class Web_Search_Provider {
  const Web_Search_Provider();

  /// Short name used in logs ("duckduckgo").
  String get name;

  Future<List<Web_Result>> search(String query, http.Client client, { int limit = 8, Duration timeout = const Duration(seconds: 10) });

  /// Headers sent with every request.
  static const Map<String, String> headers = <String, String>{
    'User-Agent': 'communist_plant/0.4 (Flutter; +https://pub.dev/packages/http)',
    'Accept-Language': 'en-US,en;q=0.8',
  };

  /// GETs [url] and returns the body, or null on any failure.
  static Future<String?> fetch(http.Client client, Uri url, { Duration timeout = const Duration(seconds: 10), Map<String, String>? extraHeaders, String label = 'web' }) async {
    try {
      final http.Response response = await client.get(url, headers: <String, String>{ ...headers, ...?extraHeaders }).timeout(timeout);
      if (response.statusCode != 200) {
        print('Web_Search_Service: $label answered ${response.statusCode}');
        return null;
      }
      return utf8.decode(response.bodyBytes, allowMalformed: true);
    } catch (e) {
      print('Web_Search_Service: $label failed: $e');
      return null;
    }
  }
}

/// DuckDuckGo's HTML results page: ordinary web results, no API key.
class DuckDuckGo_Html_Provider extends Web_Search_Provider {
  const DuckDuckGo_Html_Provider({ this.region = 'us-en', this.safeSearch = true });

  /// DuckDuckGo region code ("us-en", "uk-en", "wt-wt" for no region).
  final String region;
  final bool safeSearch;

  @override
  String get name => 'duckduckgo';

  @override
  Future<List<Web_Result>> search(String query, http.Client client, { int limit = 8, Duration timeout = const Duration(seconds: 10) }) async {
    final Uri url = Uri.https('html.duckduckgo.com', '/html/', <String, String>{ 'q': query, 'kl': region, if (safeSearch) 'kp': '1' });
    final String? body = await Web_Search_Provider.fetch(client, url, timeout: timeout, label: name);
    if (body == null) return const <Web_Result>[];
    return Web_Search_Service.parseDuckDuckGoHtml(body).take(limit).toList();
  }
}

/// DuckDuckGo Instant Answers: a direct answer, abstract or definition when there is one (often from Wikipedia).
class DuckDuckGo_Instant_Provider extends Web_Search_Provider {
  const DuckDuckGo_Instant_Provider();

  @override
  String get name => 'duckduckgo-instant';

  @override
  Future<List<Web_Result>> search(String query, http.Client client, { int limit = 8, Duration timeout = const Duration(seconds: 10) }) async {
    final Uri url = Uri.https('api.duckduckgo.com', '/', <String, String>{ 'q': query, 'format': 'json', 'no_html': '1', 'skip_disambig': '1', 'no_redirect': '1' });
    final String? body = await Web_Search_Provider.fetch(client, url, timeout: timeout, label: name);
    if (body == null) return const <Web_Result>[];
    return Web_Search_Service.parseDuckDuckGoInstant(body, query: query).take(limit).toList();
  }
}

/// Wikipedia's search API: encyclopedia articles, no API key.
class Wikipedia_Provider extends Web_Search_Provider {
  const Wikipedia_Provider({ this.language = 'en' });

  final String language;

  @override
  String get name => 'wikipedia';

  @override
  Future<List<Web_Result>> search(String query, http.Client client, { int limit = 8, Duration timeout = const Duration(seconds: 10) }) async {
    final Uri url = Uri.https('$language.wikipedia.org', '/w/api.php', <String, String>{
      'action': 'query', 'list': 'search', 'srsearch': query, 'srlimit': '${limit.clamp(1, 10)}', 'srprop': 'snippet|timestamp',
      'format': 'json', 'utf8': '1',
    });
    final String? body = await Web_Search_Provider.fetch(client, url, timeout: timeout, label: name,
        extraHeaders: const <String, String>{ 'Api-User-Agent': 'communist_plant/0.4' });
    if (body == null) return const <Web_Result>[];
    return Web_Search_Service.parseWikipediaSearch(body, language: language).take(limit).toList();
  }
}

/// Google News search as RSS: recent stories about a query (or the top stories with an empty query), no API key.
class Google_News_Provider extends Web_Search_Provider {
  const Google_News_Provider({ this.language = 'en', this.country = 'US' });

  final String language;
  final String country;

  @override
  String get name => 'google-news';

  @override
  Future<List<Web_Result>> search(String query, http.Client client, { int limit = 8, Duration timeout = const Duration(seconds: 10) }) async {
    final Map<String, String> params = <String, String>{ 'hl': '$language-$country', 'gl': country, 'ceid': '$country:$language' };
    final Uri url = (query.trim().isEmpty)
        ? Uri.https('news.google.com', '/rss', params)
        : Uri.https('news.google.com', '/rss/search', <String, String>{ 'q': query, ...params });
    final String? body = await Web_Search_Provider.fetch(client, url, timeout: timeout, label: name);
    if (body == null) return const <Web_Result>[];
    return Web_Search_Service.parseFeed(body).take(limit).toList();
  }
}

/// Brave Search API (needs a key from api.search.brave.com). Usually the best quality of the providers here.
class Brave_Search_Provider extends Web_Search_Provider {
  const Brave_Search_Provider(this.apiKey, { this.country = 'US' });

  final String apiKey;
  final String country;

  @override
  String get name => 'brave';

  @override
  Future<List<Web_Result>> search(String query, http.Client client, { int limit = 8, Duration timeout = const Duration(seconds: 10) }) async {
    final Uri url = Uri.https('api.search.brave.com', '/res/v1/web/search', <String, String>{ 'q': query, 'count': '${limit.clamp(1, 20)}', 'country': country });
    final String? body = await Web_Search_Provider.fetch(client, url, timeout: timeout, label: name,
        extraHeaders: <String, String>{ 'Accept': 'application/json', 'X-Subscription-Token': apiKey });
    if (body == null) return const <Web_Result>[];
    try {
      final Map<String, dynamic> json = jsonDecode(body) as Map<String, dynamic>;
      final List<dynamic> results = ((json['web'] as Map?)?['results'] as List?) ?? const <dynamic>[];
      return <Web_Result>[
        for (final Map r in results.whereType<Map>())
          if ((r['url'] as String? ?? '').startsWith('http'))
            Web_Result(
              title: Web_Search_Service.cleanHtml(r['title'] as String? ?? ''),
              url: r['url'] as String,
              snippet: Web_Search_Service.cleanHtml(r['description'] as String? ?? ''),
              source: ((r['profile'] as Map?)?['name'] as String?) ?? '',
            ),
      ].take(limit).toList();
    } catch (e) {
      print('Web_Search_Service: brave answer unreadable: $e');
      return const <Web_Result>[];
    }
  }
}

/// A SearXNG instance (self-hosted metasearch) with the JSON format enabled.
class SearXNG_Provider extends Web_Search_Provider {
  const SearXNG_Provider(this.baseUrl);

  /// e.g. "http://10.0.0.92:8888".
  final String baseUrl;

  @override
  String get name => 'searxng';

  @override
  Future<List<Web_Result>> search(String query, http.Client client, { int limit = 8, Duration timeout = const Duration(seconds: 10) }) async {
    final Uri base = Uri.parse(baseUrl.endsWith('/') ? baseUrl : '$baseUrl/');
    final Uri url = base.resolve('search').replace(queryParameters: <String, String>{ 'q': query, 'format': 'json', 'safesearch': '1' });
    final String? body = await Web_Search_Provider.fetch(client, url, timeout: timeout, label: name);
    if (body == null) return const <Web_Result>[];
    try {
      final Map<String, dynamic> json = jsonDecode(body) as Map<String, dynamic>;
      return <Web_Result>[
        for (final Map r in ((json['results'] as List?) ?? const <dynamic>[]).whereType<Map>())
          if ((r['url'] as String? ?? '').startsWith('http'))
            Web_Result(
              title: Web_Search_Service.cleanHtml(r['title'] as String? ?? ''),
              url: r['url'] as String,
              snippet: Web_Search_Service.cleanHtml(r['content'] as String? ?? ''),
              published: DateTime.tryParse(r['publishedDate'] as String? ?? '')?.toLocal(),
              kind: (r['category'] == 'news') ? Web_Result_Kind.news : Web_Result_Kind.web,
            ),
      ].take(limit).toList();
    } catch (e) {
      print('Web_Search_Service: searxng answer unreadable: $e');
      return const <Web_Result>[];
    }
  }
}

// =====================================================================================================================
// The service
// =====================================================================================================================

/// Looks things up on the internet and answers questions from what it finds.
///
/// * [search]: web results from every provider at once (DuckDuckGo, Wikipedia and DuckDuckGo Instant Answers by
///   default, no API keys), merged and de-duplicated.
/// * [news]: recent stories about a topic (Google News), or the top headlines (Google News + public RSS feeds).
/// * [readPage]: the readable text of a page, to give a model more than a snippet.
/// * [answer]: searches, reads the best pages and has a [Chat_Backend] write a short answer that links its sources.
///   Without a model (or when it fails) the answer is put together from the results.
///
/// Results are cached for [cacheFor]. Nothing here throws: failures come back as empty results.
class Web_Search_Service {
  Web_Search_Service({
    List<Web_Search_Provider>? providers,
    Web_Search_Provider? newsProvider,
    List<News_Feed>? feeds,
    http.Client? client,
    this.cacheFor = const Duration(minutes: 20),
    this.timeout = const Duration(seconds: 12),
    this.pageChars = 2400,
  }) : providers = providers ?? defaultProviders(),
       newsProvider = newsProvider ?? const Google_News_Provider(),
       feeds = feeds ?? defaultFeeds,
       _client = client ?? http.Client();

  /// DuckDuckGo Instant Answers, DuckDuckGo web results and Wikipedia: no keys needed.
  static List<Web_Search_Provider> defaultProviders() => <Web_Search_Provider>[
    const DuckDuckGo_Instant_Provider(),
    const DuckDuckGo_Html_Provider(),
    const Wikipedia_Provider(),
  ];

  static const List<News_Feed> defaultFeeds = <News_Feed>[
    News_Feed('BBC News', 'https://feeds.bbci.co.uk/news/rss.xml', topics: <String>['world', 'general']),
    News_Feed('NPR', 'https://feeds.npr.org/1001/rss.xml', topics: <String>['us', 'general']),
    News_Feed('BBC Technology', 'https://feeds.bbci.co.uk/news/technology/rss.xml', topics: <String>['tech', 'technology', 'ai', 'computers', 'gadgets']),
    News_Feed('BBC Science', 'https://feeds.bbci.co.uk/news/science_and_environment/rss.xml', topics: <String>['science', 'space', 'climate', 'environment', 'nature', 'health']),
    News_Feed('BBC Business', 'https://feeds.bbci.co.uk/news/business/rss.xml', topics: <String>['business', 'money', 'economy', 'finance', 'markets']),
    News_Feed('BBC Entertainment', 'https://feeds.bbci.co.uk/news/entertainment_and_arts/rss.xml', topics: <String>['entertainment', 'movies', 'music', 'art', 'arts', 'tv', 'culture']),
  ];

  /// Searched together by [search]. Safe to edit at any time (add a [Brave_Search_Provider] or [SearXNG_Provider]).
  final List<Web_Search_Provider> providers;
  /// Searched by [news].
  Web_Search_Provider newsProvider;
  /// Read for the top headlines when [news] has no topic.
  final List<News_Feed> feeds;
  final Duration cacheFor;
  /// For each request.
  final Duration timeout;
  /// How much of a page [readPage] keeps by default.
  final int pageChars;

  // ------------ Searching ------------ //

  /// Web results for [query] from every provider at once: instant answers first, then the providers' results
  /// interleaved (so one slow or empty provider doesn't sink the rest), without duplicates.
  Future<List<Web_Result>> search(String query, { int limit = 8 }) async {
    final String q = query.trim();
    if (q.isEmpty) return const <Web_Result>[];
    return _cached('search:$limit:${q.toLowerCase()}', () async {
      final List<List<Web_Result>> lists = await Future.wait(providers.map((p) => _safeSearch(p, q, limit)));
      final List<Web_Result> instant = <Web_Result>[ for (final List<Web_Result> l in lists) ...l.where((r) => r.kind == Web_Result_Kind.instant) ];
      final List<List<Web_Result>> rest = lists.map((l) => l.where((r) => r.kind != Web_Result_Kind.instant).toList()).toList();
      return _dedupe(<Web_Result>[ ...instant, ..._interleave(rest) ]).take(limit).toList();
    });
  }

  /// Recent stories about [topic] (or any of [topics]), newest first. With no topic: today's top headlines from
  /// the news provider and the [feeds].
  Future<List<Web_Result>> news({ String topic = '', List<String> topics = const <String>[], int limit = 8 }) async {
    final List<String> wanted = <String>[ if (topic.trim().isNotEmpty) topic.trim(), ...topics.map((t) => t.trim()).where((t) => t.isNotEmpty) ];
    final String key = 'news:$limit:${wanted.map((w) => w.toLowerCase()).join('|')}';
    return _cached(key, () async {
      if (wanted.isEmpty) {
        final List<News_Feed> general = feeds.where((f) => f.topics.contains('general')).toList();
        final List<List<Web_Result>> lists = await Future.wait(<Future<List<Web_Result>>>[
          _safeSearch(newsProvider, '', limit),
          ...general.map(fetchFeed),
        ]);
        return _dedupe(_newestFirst(lists.expand((l) => l).toList())).take(limit).toList();
      }
      final String query = (wanted.length == 1) ? wanted.first : wanted.map((w) => w.contains(' ') ? '"$w"' : w).join(' OR ');
      final List<News_Feed> topical = feeds.where((f) => f.topics.any((t) => wanted.any((w) => w.toLowerCase().contains(t) || t.contains(w.toLowerCase())))).toList();
      final List<List<Web_Result>> lists = await Future.wait(<Future<List<Web_Result>>>[
        _safeSearch(newsProvider, query, limit),
        ...topical.map(fetchFeed),
      ]);
      final List<Web_Result> searched = lists.first;
      final List<Web_Result> fromFeeds = lists.skip(1).expand((l) => l).toList();
      final List<Web_Result> matching = Text_Search.rank<Web_Result>(wanted.join(' '), fromFeeds, (r) => '${r.title} ${r.snippet}', limit: limit, minScore: 0.01);
      return _dedupe(<Web_Result>[ ..._newestFirst(searched), ...matching, ..._newestFirst(fromFeeds) ]).take(limit).toList();
    });
  }

  /// One feed's stories (cached). Empty when it can't be reached or read.
  Future<List<Web_Result>> fetchFeed(News_Feed feed) => _cached('feed:${feed.url}', () async {
    final String? body = await Web_Search_Provider.fetch(_client, Uri.parse(feed.url), timeout: timeout, label: feed.name);
    return (body == null) ? const <Web_Result>[] : parseFeed(body, source: feed.name);
  });

  /// The readable text of the page at [url] (article / main content when the page marks it), up to [maxChars].
  /// Null when it can't be fetched or isn't HTML / text.
  Future<String?> readPage(String url, { int? maxChars }) async {
    final Uri? uri = Uri.tryParse(url);
    if (uri == null || !(uri.scheme == 'https' || uri.scheme == 'http')) return null;
    final String? text = await _cachedValue<String?>('page:$url', () async {
      try {
        final http.Response response = await _client.get(uri, headers: Web_Search_Provider.headers).timeout(timeout);
        if (response.statusCode != 200) return null;
        final String type = response.headers['content-type'] ?? '';
        final String body = utf8.decode(response.bodyBytes, allowMalformed: true);
        if (type.contains('html') || body.trimLeft().startsWith('<')) return extractPageText(body);
        if (type.startsWith('text/')) return body.replaceAll(RegExp(r'\s+'), ' ').trim();
        return null;
      } catch (e) {
        print('Web_Search_Service: reading $url failed: $e');
        return null;
      }
    });
    if (text == null || text.isEmpty) return null;
    final int max = maxChars ?? pageChars;
    return (text.length <= max) ? text : '${text.substring(0, max)}...';
  }

  // ------------ Answering ------------ //

  /// Looks [question] up and answers it from the results.
  ///
  /// [model] writes the answer (in its own voice when [system] is a persona): it gets the top [maxSources] results,
  /// with the text of the first [readPages] pages, and is told to cite them as Markdown links. Links to anything
  /// that isn't one of the sources are removed from its answer. With [news], recent stories are searched as well.
  /// [instructions] are added to the prompt (tone, length...). The answer is at most about [maxWords] words.
  Future<Web_Answer> answer(String question, {
    Chat_Backend? model,
    String? system,
    String instructions = '',
    int maxSources = 5,
    int readPages = 2,
    bool news = false,
    int maxWords = 120,
    DateTime? now,
  }) async {
    final String q = question.trim();
    if (q.isEmpty) return Web_Answer(question: question, text: '');
    final List<List<Web_Result>> found = await Future.wait(<Future<List<Web_Result>>>[
      search(q, limit: maxSources + 3),
      if (news) this.news(topic: q, limit: maxSources),
    ]);
    final List<Web_Result> results = _dedupe((news) ? _interleave(<List<Web_Result>>[ found[1], found[0] ]) : found[0]).take(maxSources).toList();
    if (results.isEmpty) return Web_Answer(question: q, text: '');
    if (model == null) return Web_Answer(question: q, text: fallbackAnswer(q, results), sources: results);

    final Map<String, String> pages = <String, String>{};
    final List<Web_Result> toRead = results.where((r) => r.kind != Web_Result_Kind.instant).take(readPages).toList();
    final List<String?> texts = await Future.wait(toRead.map((r) => readPage(r.url)));
    for (int i = 0; i < toRead.length; i++) {
      if (texts[i] != null && texts[i]!.length > 40) pages[toRead[i].url] = texts[i]!; // skip cookie walls and empty shells
    }

    final String prompt = answerPrompt(q, results, pages: pages, instructions: instructions, maxWords: maxWords, now: now);
    String? text;
    try {
      text = await model.promptToTxt(prompt, system: system).timeout(const Duration(seconds: 90));
    } catch (e) {
      print('Web_Search_Service: ${model.name} could not answer: $e');
    }
    text = (text == null) ? null : keepKnownLinks(Chat_Backend.stripThinking(text), results).trim();
    if (text == null || text.isEmpty) return Web_Answer(question: q, text: fallbackAnswer(q, results), sources: results);
    return Web_Answer(question: q, text: text, sources: results, fromModel: true);
  }

  /// The prompt [answer] sends: the question, rules, and the numbered sources (with page excerpts from [pages]).
  static String answerPrompt(String question, List<Web_Result> results, { Map<String, String> pages = const <String, String>{}, String instructions = '', int maxWords = 120, DateTime? now }) {
    final DateTime t = now ?? DateTime.now();
    final String date = '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
    final StringBuffer out = StringBuffer()
      ..writeln('Answer this question using only the web sources below. Today is $date.')
      ..writeln('Question: $question')
      ..writeln()
      ..writeln('Rules:')
      ..writeln('- Start with the direct answer in one or two sentences; put the key fact in **bold**.')
      ..writeln('- Add a few "- " bullet points only if they genuinely help (several items, steps, or numbers).')
      ..writeln('- Cite sources inline as Markdown links, like [BBC](https://...), using only the URLs listed below.')
      ..writeln('- If the sources disagree, say so. If they don\'t answer the question, say that plainly.')
      ..writeln('- Never invent facts, dates, numbers or links. Mention how recent the information is when it matters.')
      ..writeln('- At most $maxWords words.');
    if (instructions.trim().isNotEmpty) out.writeln('- ${instructions.trim()}');
    out..writeln()..writeln('Sources:');
    for (int i = 0; i < results.length; i++) {
      final Web_Result r = results[i];
      final DateTime? p = r.published;
      out.writeln('[${i + 1}] ${r.title} (${r.sourceLabel}${p == null ? '' : ', ${p.year}-${p.month.toString().padLeft(2, '0')}-${p.day.toString().padLeft(2, '0')}'})');
      out.writeln('URL: ${r.url}');
      if (r.snippet.isNotEmpty) out.writeln(r.snippet);
      final String? page = pages[r.url];
      if (page != null) out.writeln('Excerpt: $page');
      out.writeln();
    }
    return out.toString().trimRight();
  }

  /// An answer put together without a model: the instant answer when there is one, otherwise the top results as
  /// linked bullet points.
  static String fallbackAnswer(String question, List<Web_Result> results) {
    if (results.isEmpty) return '';
    final Web_Result first = results.first;
    if (first.kind == Web_Result_Kind.instant && first.snippet.isNotEmpty) {
      return '${first.snippet} ([${first.sourceLabel}](${first.url}))';
    }
    final List<String> lines = <String>[
      for (final Web_Result r in results.take(3))
        '- ${r.markdownLink}${r.snippet.isEmpty ? '' : ': ${_shorten(r.snippet, 140)}'}',
    ];
    return "Here's what I found:\n${lines.join('\n')}";
  }

  static final RegExp _mdLink = RegExp(r'\[([^\]]+)\]\(\s*<?([^)\s>]+)>?\s*\)');
  static final RegExp _bareUrl = RegExp(r'''(?<![\(\[<"'])\bhttps?://[^\s<>()\]]+''');

  /// Removes links from [text] that don't point at one of [sources] (a model inventing URLs): Markdown links keep
  /// their text, bare URLs are dropped.
  static String keepKnownLinks(String text, List<Web_Result> sources) {
    final Set<String> known = <String>{ for (final Web_Result s in sources) _normalizeUrl(s.url) };
    bool isKnown(String url) => known.contains(_normalizeUrl(url));
    String out = text.replaceAllMapped(_mdLink, (m) => isKnown(m.group(2)!) ? m.group(0)! : m.group(1)!);
    out = out.replaceAllMapped(_bareUrl, (m) {
      final String url = m.group(0)!.replaceAll(RegExp(r'[.,;:!?]+$'), '');
      final String trailing = m.group(0)!.substring(url.length);
      return isKnown(url) ? m.group(0)! : trailing;
    });
    return out
        .replaceAllMapped(RegExp(r'[ \t]+([.,;:!?])'), (m) => m.group(1)!)
        .replaceAll(RegExp(r'\(\s*\)'), '')
        .replaceAll(RegExp(r'[ \t]{2,}'), ' ');
  }

  // ------------ Parsing ------------ //

  static final RegExp _ddgAnchor = RegExp(r'<a\b([^>]*\bclass="[^"]*\bresult__a\b[^"]*"[^>]*)>([\s\S]*?)</a>', caseSensitive: false);
  static final RegExp _ddgSnippet = RegExp(r'<(?:a|div|td)\b[^>]*\bclass="[^"]*\bresult__snippet\b[^"]*"[^>]*>([\s\S]*?)</(?:a|div|td)>', caseSensitive: false);
  static final RegExp _hrefAttr = RegExp(r'''\bhref=["']([^"']+)["']''', caseSensitive: false);

  /// Results from DuckDuckGo's HTML page (html.duckduckgo.com/html/). Ads and DuckDuckGo's own links are skipped.
  static List<Web_Result> parseDuckDuckGoHtml(String html) {
    final List<Web_Result> results = <Web_Result>[];
    final List<Match> anchors = _ddgAnchor.allMatches(html).toList();
    for (int i = 0; i < anchors.length; i++) {
      final Match a = anchors[i];
      final String? href = _hrefAttr.firstMatch(a.group(1)!)?.group(1);
      if (href == null) continue;
      final String? url = decodeDuckDuckGoLink(decodeEntities(href));
      if (url == null) continue;
      final String title = cleanHtml(a.group(2)!);
      if (title.isEmpty) continue;
      final int end = (i + 1 < anchors.length) ? anchors[i + 1].start : html.length;
      final Match? snippet = _ddgSnippet.firstMatch(html.substring(a.end, end));
      results.add(Web_Result(title: title, url: url, snippet: (snippet == null) ? '' : cleanHtml(snippet.group(1)!)));
    }
    return _dedupe(results);
  }

  /// The real address behind a DuckDuckGo result link ("//duckduckgo.com/l/?uddg=https%3A..."). Null for ads and
  /// DuckDuckGo's own pages.
  static String? decodeDuckDuckGoLink(String href) {
    String link = href.trim();
    if (link.startsWith('//')) link = 'https:$link';
    final Uri? uri = Uri.tryParse(link);
    if (uri == null || !uri.hasScheme) return null;
    if (uri.host.endsWith('duckduckgo.com')) {
      final String? target = uri.queryParameters['uddg'];
      if (target == null || !target.startsWith('http')) return null;
      final Uri? targetUri = Uri.tryParse(target);
      if (targetUri == null || targetUri.host.endsWith('duckduckgo.com') || targetUri.path.contains('y.js')) return null;
      return target;
    }
    return (uri.scheme == 'http' || uri.scheme == 'https') ? link : null;
  }

  /// DuckDuckGo Instant Answer JSON: the answer / abstract / definition first, then related topics.
  static List<Web_Result> parseDuckDuckGoInstant(String body, { String query = '' }) {
    Map<String, dynamic>? decoded;
    try {
      decoded = jsonDecode(body) as Map<String, dynamic>;
    } catch (_) {
      decoded = null;
    }
    if (decoded == null) return const <Web_Result>[];
    final Map<String, dynamic> json = decoded;
    final List<Web_Result> results = <Web_Result>[];
    final String heading = (json['Heading'] as String? ?? '').trim();
    final String answer = cleanHtml('${json['Answer'] ?? ''}');
    if (answer.isNotEmpty) {
      final String url = (json['AbstractURL'] as String? ?? '').isNotEmpty ? json['AbstractURL'] as String : Uri.https('duckduckgo.com', '/', <String, String>{ 'q': query }).toString();
      results.add(Web_Result(title: heading.isEmpty ? query : heading, url: url, snippet: answer, source: 'DuckDuckGo', kind: Web_Result_Kind.instant));
    }
    final String abstractText = cleanHtml(json['AbstractText'] as String? ?? '');
    final String abstractUrl = json['AbstractURL'] as String? ?? '';
    if (abstractText.isNotEmpty && abstractUrl.startsWith('http')) {
      results.add(Web_Result(title: heading.isEmpty ? query : heading, url: abstractUrl, snippet: abstractText,
          source: json['AbstractSource'] as String? ?? '', kind: Web_Result_Kind.instant));
    }
    final String definition = cleanHtml(json['Definition'] as String? ?? '');
    final String definitionUrl = json['DefinitionURL'] as String? ?? '';
    if (definition.isNotEmpty && definitionUrl.startsWith('http')) {
      results.add(Web_Result(title: heading.isEmpty ? query : heading, url: definitionUrl, snippet: definition,
          source: json['DefinitionSource'] as String? ?? '', kind: Web_Result_Kind.instant));
    }
    void addTopic(Map topic) {
      final String text = cleanHtml(topic['Text'] as String? ?? '');
      final String url = topic['FirstURL'] as String? ?? '';
      if (text.isEmpty || !url.startsWith('http')) return;
      final int dash = text.indexOf(' - ');
      results.add(Web_Result(title: (dash > 0) ? text.substring(0, dash) : _shorten(text, 80), url: url,
          snippet: (dash > 0) ? text.substring(dash + 3) : text, source: 'DuckDuckGo', kind: Web_Result_Kind.encyclopedia));
    }
    for (final Map topic in ((json['RelatedTopics'] as List?) ?? const <dynamic>[]).whereType<Map>()) {
      if (topic['Topics'] is List) {
        for (final Map sub in (topic['Topics'] as List).whereType<Map>()) addTopic(sub);
      } else {
        addTopic(topic);
      }
    }
    return results;
  }

  /// Wikipedia's search API JSON (action=query&list=search).
  static List<Web_Result> parseWikipediaSearch(String body, { String language = 'en' }) {
    try {
      final Map<String, dynamic> json = jsonDecode(body) as Map<String, dynamic>;
      final List<dynamic> hits = ((json['query'] as Map?)?['search'] as List?) ?? const <dynamic>[];
      return <Web_Result>[
        for (final Map hit in hits.whereType<Map>())
          if ((hit['title'] as String? ?? '').isNotEmpty)
            Web_Result(
              title: hit['title'] as String,
              url: 'https://$language.wikipedia.org/wiki/${Uri.encodeComponent((hit['title'] as String).replaceAll(' ', '_'))}',
              snippet: cleanHtml(hit['snippet'] as String? ?? ''),
              source: 'Wikipedia',
              published: DateTime.tryParse(hit['timestamp'] as String? ?? '')?.toLocal(),
              kind: Web_Result_Kind.encyclopedia,
            ),
      ];
    } catch (_) {
      return const <Web_Result>[];
    }
  }

  static final RegExp _itemRe = RegExp(r'<(item|entry)\b[^>]*>([\s\S]*?)</\1>', caseSensitive: false);

  /// Stories from an RSS 2.0 or Atom document. Tolerant of CDATA, entities and stray HTML in summaries.
  /// Google News style titles ("Headline - Publisher") are split using the item's `<source>`.
  static List<Web_Result> parseFeed(String xml, { String source = '' }) {
    final List<Web_Result> items = <Web_Result>[];
    for (final Match m in _itemRe.allMatches(xml)) {
      final String body = m.group(2)!;
      String title = cleanHtml(_tag(body, 'title'));
      if (title.isEmpty) continue;
      String link = cleanHtml(_tag(body, 'link'));
      if (link.isEmpty) link = RegExp(r'''<link\b[^>]*href=["']([^"']+)["']''', caseSensitive: false).firstMatch(body)?.group(1) ?? ''; // Atom
      link = decodeEntities(link);
      String summary = cleanHtml(_tag(body, 'description'));
      if (summary.isEmpty) summary = cleanHtml(_tag(body, 'summary'));
      final String itemSource = cleanHtml(_tag(body, 'source'));
      if (itemSource.isNotEmpty && title.endsWith(' - $itemSource')) title = title.substring(0, title.length - itemSource.length - 3).trim();
      if (summary.startsWith(title)) summary = summary.substring(title.length).replaceFirst(RegExp(r'^[\s\-–—:]+'), '').trim();
      if (itemSource.isNotEmpty && summary == itemSource) summary = '';
      summary = _shorten(summary, 280);
      final String date = cleanHtml(_tag(body, 'pubDate').isNotEmpty ? _tag(body, 'pubDate') : (_tag(body, 'published').isNotEmpty ? _tag(body, 'published') : _tag(body, 'updated')));
      items.add(Web_Result(title: title, url: link, snippet: summary, source: itemSource.isNotEmpty ? itemSource : source,
          published: parseDate(date), kind: Web_Result_Kind.news));
    }
    return items;
  }

  static String _tag(String body, String name) {
    final Match? m = RegExp('<$name\\b[^>]*>([\\s\\S]*?)</$name>', caseSensitive: false).firstMatch(body);
    return m?.group(1) ?? '';
  }

  static final RegExp _dropBlocks = RegExp(r'<(script|style|noscript|svg|nav|header|footer|aside|form|iframe|template|button|select)\b[\s\S]*?</\1\s*>', caseSensitive: false);
  static final RegExp _comments = RegExp(r'<!--[\s\S]*?-->');
  static final RegExp _textBlocks = RegExp(r'<(p|li|h[1-4]|blockquote|pre|td|dd)\b[^>]*>([\s\S]*?)</\1\s*>', caseSensitive: false);

  /// The readable text of an HTML page: paragraphs, list items and headings from its `<article>` or `<main>`
  /// (the whole `<body>` when it has neither), without scripts, menus, headers and footers.
  static String extractPageText(String html) {
    String doc = html.replaceAll(_comments, ' ').replaceAll(_dropBlocks, ' ');
    final Match? article = RegExp(r'<article\b[^>]*>([\s\S]*)</article>', caseSensitive: false).firstMatch(doc)
        ?? RegExp(r'<main\b[^>]*>([\s\S]*)</main>', caseSensitive: false).firstMatch(doc)
        ?? RegExp(r'<body\b[^>]*>([\s\S]*)</body>', caseSensitive: false).firstMatch(doc);
    if (article != null) doc = article.group(1)!;
    final List<String> blocks = <String>[];
    for (final Match m in _textBlocks.allMatches(doc)) {
      final String text = cleanHtml(m.group(2)!);
      if (text.length < 25 && !m.group(1)!.toLowerCase().startsWith('h')) continue; // buttons, captions, crumbs
      if (blocks.isNotEmpty && blocks.last == text) continue;
      blocks.add(text);
    }
    if (blocks.isEmpty) return cleanHtml(doc);
    return blocks.join('\n');
  }

  /// Text from an HTML fragment: CDATA unwrapped, entities decoded, tags removed, whitespace collapsed.
  static String cleanHtml(String raw) {
    String s = raw.trim();
    s = s.replaceAllMapped(RegExp(r'<!\[CDATA\[([\s\S]*?)\]\]>'), (m) => m.group(1)!);
    s = decodeEntities(s); // entity-encoded HTML (&lt;p&gt;) becomes tags, removed next
    s = s.replaceAll(RegExp(r'<[^>]+>'), ' ');
    s = decodeEntities(s); // double-encoded entities (&amp;amp;)
    return s.replaceAll(RegExp(r'\s+'), ' ').replaceAllMapped(RegExp(r' ([,.;:!?])'), (m) => m.group(1)!).trim();
  }

  static const Map<String, String> _entities = <String, String>{
    'quot': '"', 'apos': "'", 'lt': '<', 'gt': '>', 'nbsp': ' ', 'amp': '&', 'ndash': '–', 'mdash': '—', 'hellip': '…',
    'lsquo': '‘', 'rsquo': '’', 'ldquo': '“', 'rdquo': '”', 'copy': '©', 'reg': '®', 'trade': '™', 'middot': '·', 'bull': '•',
    'eacute': 'é', 'egrave': 'è', 'aacute': 'á', 'iacute': 'í', 'oacute': 'ó', 'uacute': 'ú', 'ntilde': 'ñ', 'uuml': 'ü', 'ouml': 'ö', 'auml': 'ä',
  };

  /// Decodes numeric and the common named HTML entities.
  static String decodeEntities(String s) => s.replaceAllMapped(RegExp(r'&(#\d+|#[xX][0-9a-fA-F]+|[a-zA-Z]+);'), (m) {
    final String e = m.group(1)!;
    try {
      if (e.startsWith('#x') || e.startsWith('#X')) return String.fromCharCode(int.parse(e.substring(2), radix: 16));
      if (e.startsWith('#')) return String.fromCharCode(int.parse(e.substring(1)));
    } catch (_) {
      return m.group(0)!;
    }
    return _entities[e] ?? _entities[e.toLowerCase()] ?? m.group(0)!;
  });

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

  // ------------ Helpers ------------ //

  Future<List<Web_Result>> _safeSearch(Web_Search_Provider provider, String query, int limit) async {
    try {
      return await provider.search(query, _client, limit: limit, timeout: timeout).timeout(timeout + const Duration(seconds: 2));
    } catch (e) {
      print('Web_Search_Service: ${provider.name} failed: $e');
      return const <Web_Result>[];
    }
  }

  Future<List<Web_Result>> _cached(String key, Future<List<Web_Result>> Function() load) async {
    final ({DateTime at, Object? value})? hit = _cache[key];
    if (hit != null && DateTime.now().difference(hit.at) < cacheFor) return hit.value as List<Web_Result>;
    final List<Web_Result> value = await load();
    if (value.isNotEmpty) _cache[key] = (at: DateTime.now(), value: value);
    else if (hit != null) return hit.value as List<Web_Result>; // stale beats nothing
    return value;
  }

  Future<T> _cachedValue<T>(String key, Future<T> Function() load) async {
    final ({DateTime at, Object? value})? hit = _cache[key];
    if (hit != null && DateTime.now().difference(hit.at) < cacheFor) return hit.value as T;
    final T value = await load();
    if (value != null) _cache[key] = (at: DateTime.now(), value: value);
    return value;
  }

  static List<Web_Result> _interleave(List<List<Web_Result>> lists) {
    final List<Web_Result> out = <Web_Result>[];
    final int longest = lists.fold<int>(0, (n, l) => (l.length > n) ? l.length : n);
    for (int i = 0; i < longest; i++) {
      for (final List<Web_Result> l in lists) {
        if (i < l.length) out.add(l[i]);
      }
    }
    return out;
  }

  static String _normalizeUrl(String url) {
    String u = url.trim().toLowerCase();
    u = u.replaceFirst(RegExp(r'^https?://'), '').replaceFirst(RegExp(r'^www\.'), '');
    u = u.replaceFirst(RegExp(r'#.*$'), '');
    while (u.endsWith('/')) u = u.substring(0, u.length - 1);
    return u;
  }

  static List<Web_Result> _dedupe(List<Web_Result> results) {
    final Set<String> urls = <String>{};
    final Set<String> titles = <String>{};
    final List<Web_Result> out = <Web_Result>[];
    for (final Web_Result r in results) {
      final String url = _normalizeUrl(r.url);
      final String title = r.title.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
      if (url.isEmpty || urls.contains(url) || (title.length > 12 && r.kind != Web_Result_Kind.instant && titles.contains(title))) continue;
      urls.add(url);
      if (r.kind != Web_Result_Kind.instant) titles.add(title);
      out.add(r);
    }
    return out;
  }

  static List<Web_Result> _newestFirst(List<Web_Result> items) => List<Web_Result>.of(items)
    ..sort((a, b) => (b.published ?? DateTime(1970)).compareTo(a.published ?? DateTime(1970)));

  static String _shorten(String s, int max) => (s.length <= max) ? s : '${s.substring(0, max - 3).trimRight()}...';

  void clearCache() => _cache.clear();

  void dispose() => _client.close();

  final http.Client _client;
  final Map<String, ({DateTime at, Object? value})> _cache = <String, ({DateTime at, Object? value})>{};
}
