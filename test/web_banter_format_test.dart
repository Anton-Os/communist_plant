import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:communist_plant/communist_plant.dart';

/// Answers with whatever [answer] returns, and keeps what it was asked.
class _Scripted_Backend extends Chat_Backend {
  _Scripted_Backend(this.answer);

  final FutureOr<String?> Function(List<Chat_Message> history, String? system) answer;
  final List<List<Chat_Message>> asked = <List<Chat_Message>>[];
  final List<String?> systems = <String?>[];

  @override
  String get name => 'scripted';
  @override
  bool get isReady => true;
  @override
  Future<bool> get ready async => true;

  @override
  Future<String?> reply(List<Chat_Message> history, { String? system }) async {
    asked.add(List<Chat_Message>.of(history));
    systems.add(system);
    return answer(history, system);
  }
}

const String _ddgHtml = '''
<div class="result results_links results_links_deep web-result">
  <h2 class="result__title"><a rel="nofollow" class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.com%2Fwillis&amp;rut=abc">Willis <b>Tower</b> - Facts</a></h2>
  <a class="result__snippet" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.com%2Fwillis">The tallest building in Chicago is 442&nbsp;m tall.</a>
</div>
<div class="result result--ad">
  <h2 class="result__title"><a rel="nofollow" class="result__a" href="https://duckduckgo.com/y.js?ad_provider=bing&amp;u3=x">Buy towers</a></h2>
  <a class="result__snippet">Sponsored</a>
</div>
<div class="result results_links web-result">
  <h2 class="result__title"><a rel="nofollow" class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fen.wikipedia.org%2Fwiki%2FWillis_Tower">Willis Tower - Wikipedia</a></h2>
  <a class="result__snippet" href="#">A 110-story skyscraper.</a>
</div>
''';

void main() {
  group('Web_Search_Service parsing', () {
    test('DuckDuckGo HTML results, without ads', () {
      final List<Web_Result> results = Web_Search_Service.parseDuckDuckGoHtml(_ddgHtml);
      expect(results.length, 2);
      expect(results.first.title, 'Willis Tower - Facts');
      expect(results.first.url, 'https://example.com/willis');
      expect(results.first.snippet, 'The tallest building in Chicago is 442 m tall.');
      expect(results.first.domain, 'example.com');
      expect(results.last.url, 'https://en.wikipedia.org/wiki/Willis_Tower');
    });

    test('DuckDuckGo instant answers come first', () {
      const String json = '{"Heading":"Willis Tower","AbstractText":"Willis Tower is a 110-story skyscraper in Chicago.",'
          '"AbstractURL":"https://en.wikipedia.org/wiki/Willis_Tower","AbstractSource":"Wikipedia","Answer":"",'
          '"RelatedTopics":[{"Text":"Sears - The former name","FirstURL":"https://duckduckgo.com/Sears"},{"Name":"More","Topics":[{"Text":"Chicago - A city","FirstURL":"https://duckduckgo.com/Chicago"}]}]}';
      final List<Web_Result> results = Web_Search_Service.parseDuckDuckGoInstant(json, query: 'willis tower');
      expect(results.first.kind, Web_Result_Kind.instant);
      expect(results.first.source, 'Wikipedia');
      expect(results.map((r) => r.title), containsAll(<String>[ 'Sears', 'Chicago' ]));
      expect(Web_Search_Service.parseDuckDuckGoInstant('not json'), isEmpty);
    });

    test('Wikipedia search', () {
      const String json = '{"query":{"search":[{"title":"Willis Tower","snippet":"a <span class=\\"searchmatch\\">skyscraper</span> in Chicago","timestamp":"2026-11-01T10:00:00Z"}]}}';
      final Web_Result r = Web_Search_Service.parseWikipediaSearch(json).single;
      expect(r.url, 'https://en.wikipedia.org/wiki/Willis_Tower');
      expect(r.snippet, 'a skyscraper in Chicago');
      expect(r.kind, Web_Result_Kind.encyclopedia);
    });

    test('Google News titles lose the publisher suffix', () {
      const String rss = '<rss><channel><item><title>Rover finds water - NASA News</title><link>https://news.google.com/a</link>'
          '<source url="https://nasa.gov">NASA News</source><pubDate>Mon, 30 Nov 2026 14:05:00 GMT</pubDate></item></channel></rss>';
      final Web_Result r = Web_Search_Service.parseFeed(rss).single;
      expect(r.title, 'Rover finds water');
      expect(r.source, 'NASA News');
    });

    test('page text skips scripts, menus and footers', () {
      const String html = '<html><body><nav><p>Home | About | A very long menu entry here</p></nav><article><h1>Title</h1>'
          '<p>This is the first real paragraph of the article text.</p><script>var x = "<p>nope</p>";</script>'
          '<p>Second paragraph with more than enough words in it.</p></article><footer><p>Copyright notice for the whole site</p></footer></body></html>';
      final String text = Web_Search_Service.extractPageText(html);
      expect(text, 'Title\nThis is the first real paragraph of the article text.\nSecond paragraph with more than enough words in it.');
    });

    test('invented links are removed from answers', () {
      const List<Web_Result> sources = <Web_Result>[ Web_Result(title: 'BBC', url: 'https://www.bbc.co.uk/news/1') ];
      final String text = Web_Search_Service.keepKnownLinks(
          'It happened ([BBC](https://bbc.co.uk/news/1)) and also [Fake](https://made.up/x). See https://made.up/y.', sources);
      expect(text, 'It happened ([BBC](https://bbc.co.uk/news/1)) and also Fake. See.');
    });

    test('fallback answers link the top results', () {
      const List<Web_Result> results = <Web_Result>[
        Web_Result(title: 'One', url: 'https://a.com', snippet: 'first'),
        Web_Result(title: 'Two', url: 'https://b.com'),
      ];
      expect(Web_Search_Service.fallbackAnswer('q', results), "Here's what I found:\n- [One](https://a.com): first\n- [Two](https://b.com)");
      expect(Web_Search_Service.fallbackAnswer('q', const <Web_Result>[ Web_Result(title: 'X', url: 'https://x.org', snippet: 'Forty-two.', source: 'Wiki', kind: Web_Result_Kind.instant) ]),
          'Forty-two. ([Wiki](https://x.org))');
    });
  });

  group('Web_Search_Service', () {
    http.Client fakeWeb({ void Function(Uri url)? onRequest }) => MockClient((http.Request request) async {
      onRequest?.call(request.url);
      switch (request.url.host) {
        case 'html.duckduckgo.com':
          return http.Response(_ddgHtml, 200, headers: <String, String>{ 'content-type': 'text/html; charset=utf-8' });
        case 'api.duckduckgo.com':
          return http.Response('{"Heading":"","AbstractText":"","Answer":"","RelatedTopics":[]}', 200);
        case 'en.wikipedia.org':
          if (request.url.path == '/w/api.php') return http.Response('{"query":{"search":[{"title":"Willis Tower","snippet":"skyscraper"}]}}', 200);
          return http.Response('<html><body><article><p>Willis Tower is 442 metres tall and was finished in 1973 in Chicago.</p></article></body></html>', 200,
              headers: <String, String>{ 'content-type': 'text/html' });
        case 'example.com':
          return http.Response('<html><body><main><p>The tallest building in Chicago is the Willis Tower at 442 metres tall.</p></main></body></html>', 200,
              headers: <String, String>{ 'content-type': 'text/html' });
        default:
          return http.Response('nope', 404);
      }
    });

    test('search merges providers without duplicates and caches', () async {
      int requests = 0;
      final Web_Search_Service web = Web_Search_Service(client: fakeWeb(onRequest: (_) => requests++));
      final List<Web_Result> results = await web.search('tallest building in chicago');
      expect(results.map((r) => r.url).toSet().length, results.length);
      expect(results.map((r) => r.url), contains('https://example.com/willis'));
      final int before = requests;
      await web.search('Tallest building in Chicago');
      expect(requests, before, reason: 'the second search comes from the cache');
    });

    test('answer: the model writes it from the sources, unknown links removed', () async {
      final _Scripted_Backend model = _Scripted_Backend((history, system) =>
          'The **Willis Tower** ([example](https://example.com/willis)), see [this](https://invented.example/z).');
      final Web_Search_Service web = Web_Search_Service(client: fakeWeb());
      final Web_Answer answer = await web.answer('What is the tallest building in Chicago?', model: model, system: 'You are a ghost.');
      expect(answer.fromModel, isTrue);
      expect(answer.text, 'The **Willis Tower** ([example](https://example.com/willis)), see this.');
      expect(answer.sources, isNotEmpty);
      expect(model.systems.single, 'You are a ghost.');
      final String prompt = model.asked.single.single.text;
      expect(prompt, contains('Question: What is the tallest building in Chicago?'));
      expect(prompt, contains('URL: https://example.com/willis'));
      expect(prompt, contains('Excerpt: The tallest building in Chicago is the Willis Tower'));
    });

    test('answer without a model, and when nothing is found', () async {
      final Web_Search_Service web = Web_Search_Service(client: fakeWeb());
      final Web_Answer answer = await web.answer('tallest building in chicago');
      expect(answer.fromModel, isFalse);
      expect(answer.text, startsWith("Here's what I found:"));
      final Web_Search_Service offline = Web_Search_Service(client: MockClient((_) async => http.Response('', 500)));
      expect((await offline.answer('anything')).isEmpty, isTrue);
    });
  });

  group('Intent_Parser web lookups', () {
    test('explicit lookups', () {
      expect(Intent_Parser.parseSearchQuery('Look up the tallest building in Chicago'), 'the tallest building in Chicago');
      expect(Intent_Parser.parseSearchQuery('can you search the web for cheap flights to Denver?'), 'cheap flights to Denver');
      expect(Intent_Parser.parseSearchQuery('google pancake recipes'), 'pancake recipes');
      expect(Intent_Parser.parseSearchQuery("what's the latest on the Mars rover?"), 'the Mars rover');
      expect(Intent_Parser.parseSearchQuery('look it up'), '');
      expect(Intent_Parser.parseSearchQuery('I work at google'), isNull);
      expect(Intent_Parser.parseSearchQuery('search my notes for the wifi password'), isNull);
    });

    test('timely questions', () {
      expect(Intent_Parser.isTimelyQuestion('Who won the game last night?'), isTrue);
      expect(Intent_Parser.isTimelyQuestion("What's the weather in Chicago today?"), isTrue);
      expect(Intent_Parser.isTimelyQuestion('What did I eat today?'), isFalse);
      expect(Intent_Parser.isTimelyQuestion('Explain photosynthesis'), isFalse);
    });
  });

  group('Banter_Service', () {
    Banter_Agent agent(String id, String name, { String knowledge = '' }) => Banter_Agent(id: id, name: name, persona: 'You are $name.', knowledge: knowledge);

    test('agents take turns and see the others as the user', () async {
      int n = 0;
      final _Scripted_Backend model = _Scripted_Backend((history, system) => 'line ${n++}');
      final Banter_Service banter = Banter_Service(model, agents: <Banter_Agent>[ agent('ghost', 'the Ghost', knowledge: 'They floss daily.'), agent('angel', 'the Angel') ],
          topic: 'the user');
      final Banter_Line? first = await banter.step();
      final Banter_Line? second = await banter.step();
      final Banter_Line? third = await banter.step();
      expect(<String?>[ first?.agentId, second?.agentId, third?.agentId ], <String>[ 'ghost', 'angel', 'ghost' ]);
      expect(model.systems.first, contains('They floss daily.'));
      expect(model.systems[1], isNot(contains('They floss daily.')), reason: 'private knowledge goes to its owner only');
      final List<Chat_Message> ghostView = model.asked[2];
      expect(ghostView.first.isUser, isTrue);
      expect(ghostView.map((m) => m.role), <Chat_Role>[ Chat_Role.user, Chat_Role.assistant, Chat_Role.user ]);
      expect(ghostView.last.text, 'the Angel: line 1');
      await banter.dispose();
    });

    test('someone addressed by name speaks next', () async {
      final _Scripted_Backend model = _Scripted_Backend((history, system) => 'ok');
      final Banter_Service banter = Banter_Service(model, agents: <Banter_Agent>[ agent('ghost', 'the Ghost'), agent('angel', 'the Angel'), agent('devil', 'the Devil') ]);
      banter.transcript.add(Banter_Line(agentId: 'ghost', name: 'the Ghost', text: 'What do you think, Devil?', at: DateTime.now(), turn: 0));
      expect(banter.nextSpeaker().id, 'devil');
      banter.transcript.add(Banter_Line(agentId: 'devil', name: 'the Devil', text: 'Nothing.', at: DateTime.now(), turn: 1));
      expect(banter.nextSpeaker().id, 'angel', reason: 'the Angel has been quiet longest');
    });

    test('runs until paused, and a line arriving after pause is dropped', () async {
      Completer<String>? slow;
      int n = 0;
      final _Scripted_Backend model = _Scripted_Backend((history, system) {
        if (n++ < 3) return 'quick $n';
        slow = Completer<String>();
        return slow!.future;
      });
      final Banter_Service banter = Banter_Service(model, agents: <Banter_Agent>[ agent('a', 'Ann'), agent('b', 'Bob') ], pauseBetween: Duration.zero);
      final List<Banter_Line> heard = <Banter_Line>[];
      banter.lines.listen(heard.add);
      expect(banter.start(), isTrue);
      while (slow == null) await Future<void>.delayed(const Duration(milliseconds: 5));
      banter.pause();
      expect(banter.isPaused, isTrue);
      slow!.complete('too late');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(heard.map((l) => l.text), <String>[ 'quick 1', 'quick 2', 'quick 3' ]);
      expect(banter.transcript.length, 3);
      await banter.dispose();
    });

    test('needs two agents; pauses itself after maxTurns', () async {
      final _Scripted_Backend model = _Scripted_Backend((history, system) => 'hi');
      expect(Banter_Service(model, agents: <Banter_Agent>[ agent('a', 'Ann') ]).start(), isFalse);
      final Banter_Service banter = Banter_Service(model, agents: <Banter_Agent>[ agent('a', 'Ann'), agent('b', 'Bob') ], pauseBetween: Duration.zero, maxTurns: 4);
      banter.start();
      await banter.states.firstWhere((s) => s == Banter_State.paused);
      expect(banter.transcript.length, 4);
    });

    test('cleans lines', () {
      final Banter_Agent ghost = agent('ghost', 'the Ghost');
      final Banter_Agent angel = agent('angel', 'the Angel');
      expect(Banter_Service.cleanLine('<think>hmm</think>Ghost: *floats* "They flossed twice!"\nAngel: Wow!', speaker: ghost, others: <Banter_Agent>[ angel ]),
          'They flossed twice!');
      expect(Banter_Service.cleanLine('One two three. Four five six seven eight', speaker: ghost, maxWords: 6), 'One two three.');
      expect(Banter_Service.cleanLine('a b c d e f g h', speaker: ghost, maxWords: 4), 'a b c d…');
    });
  });

  group('Rich_Text_Format', () {
    test('bullets, numbers, headings and paragraphs', () {
      final List<Rich_Block> blocks = Rich_Text_Format.parse('# Plan\nHere is **the** plan:\n\n- first\n  - nested\n* second\n1. one\n2) two\n> quoted');
      expect(blocks.map((b) => b.kind), <Rich_Block_Kind>[
        Rich_Block_Kind.heading, Rich_Block_Kind.paragraph, Rich_Block_Kind.bullet, Rich_Block_Kind.bullet,
        Rich_Block_Kind.bullet, Rich_Block_Kind.numbered, Rich_Block_Kind.numbered, Rich_Block_Kind.quote,
      ]);
      expect(blocks[3].depth, 1);
      expect(blocks[6].number, 2);
      expect(blocks[1].spans, const <Rich_Span>[ Rich_Span('Here is '), Rich_Span('the', bold: true), Rich_Span(' plan:') ]);
    });

    test('inline styles and links', () {
      expect(Rich_Text_Format.parseInline('*so* good and _very_ __bold__ `code` ~~gone~~'), const <Rich_Span>[
        Rich_Span('so', italic: true), Rich_Span(' good and '), Rich_Span('very', italic: true), Rich_Span(' '),
        Rich_Span('bold', bold: true), Rich_Span(' '), Rich_Span('code', code: true), Rich_Span(' '), Rich_Span('gone', strike: true),
      ]);
      expect(Rich_Text_Format.parseInline('See [the **BBC**](https://bbc.co.uk/news) now'), const <Rich_Span>[
        Rich_Span('See '), Rich_Span('the ', link: 'https://bbc.co.uk/news'), Rich_Span('BBC', bold: true, link: 'https://bbc.co.uk/news'), Rich_Span(' now'),
      ]);
      expect(Rich_Text_Format.parseInline('Go to https://example.com/a_b. Or www.x.org!'), const <Rich_Span>[
        Rich_Span('Go to '), Rich_Span('https://example.com/a_b', link: 'https://example.com/a_b'), Rich_Span('. Or '),
        Rich_Span('www.x.org', link: 'https://www.x.org'), Rich_Span('!'),
      ]);
      expect(Rich_Text_Format.parseInline('[Wiki](https://en.wikipedia.org/wiki/Mercury_(planet))').single.link, 'https://en.wikipedia.org/wiki/Mercury_(planet)');
    });

    test('leaves ordinary text alone', () {
      expect(Rich_Text_Format.parseInline('snake_case_name and 2 * 3 * 4 🎉'), const <Rich_Span>[ Rich_Span('snake_case_name and 2 * 3 * 4 🎉') ]);
      expect(Rich_Text_Format.parseInline('[click](javascript:alert(1))').every((s) => s.link == null), isTrue);
      expect(Rich_Text_Format.parseInline(r'\*not italic\*'), const <Rich_Span>[ Rich_Span('*not italic*') ]);
      expect(Rich_Text_Format.hasFormatting('Just a sentence 😀'), isFalse);
      expect(Rich_Text_Format.hasFormatting('- a list'), isTrue);
    });

    test('plain and condensed text', () {
      const String reply = 'Great **news**! Here is why:\n- it is fast\n- see [docs](https://d.io)\n\nThird sentence here. Fourth one.';
      expect(Rich_Text_Format.toPlain(reply), 'Great news! Here is why:\n• it is fast\n• see docs\nThird sentence here. Fourth one.');
      expect(Rich_Text_Format.condense(reply, maxSentences: 1), 'Great news!');
      expect(Rich_Text_Format.condense('word ' * 60, maxChars: 30), 'word word word word word word…');
      expect(Rich_Text_Format.links(reply).single.url, 'https://d.io');
    });
  });
}
