import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:communist_plant/services/text/text_search.dart';
import 'package:communist_plant/storage/file_storage.dart';

/// Something an app has learned about its user: "Works night shifts", "Learning Spanish", "Has a dog named Biscuit".
class Memory_Fact {
  Memory_Fact({
    required this.id,
    required this.text,
    this.category = 'general',
    this.key,
    this.source = 'chat',
    this.confidence = 0.7,
    DateTime? createdAt,
    this.updatedAt,
  }) : createdAt = createdAt ?? DateTime.now();

  final String id;
  String text;
  /// e.g. "identity", "routine", "learning", "likes", "struggles", "goals", "people".
  String category;
  /// Facts with a key replace each other ("name", "occupation"); facts without one accumulate.
  final String? key;
  /// Where it came from: "onboarding", "chat", "model", "camera"...
  String source;
  /// 0.0 - 1.0: how sure the app is (user-stated facts are 1.0).
  double confidence;
  final DateTime createdAt;
  DateTime? updatedAt;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id, 'text': text, 'category': category, if (key != null) 'key': key, 'source': source,
    'confidence': confidence, 'createdAt': createdAt.toUtc().toIso8601String(),
    if (updatedAt != null) 'updatedAt': updatedAt!.toUtc().toIso8601String(),
  };

  factory Memory_Fact.fromJson(Map<String, dynamic> json) => Memory_Fact(
    id: json['id']?.toString() ?? '',
    text: json['text'] as String? ?? '',
    category: json['category'] as String? ?? 'general',
    key: json['key'] as String?,
    source: json['source'] as String? ?? 'chat',
    confidence: (json['confidence'] as num?)?.toDouble() ?? 0.7,
    createdAt: DateTime.tryParse(json['createdAt'] as String? ?? '')?.toLocal(),
    updatedAt: DateTime.tryParse(json['updatedAt'] as String? ?? '')?.toLocal(),
  );

  @override
  String toString() => text;
}

/// Long-term memory about the user, kept on disk, searchable by keyword and summarized for system prompts,
/// so every companion (or model backend) knows the same things about the person it's talking to.
class Memory_Store extends ChangeNotifier {
  Memory_Store(this.storage, { this.fileName = 'memories', this.maxFacts = 500 });

  final File_Storage storage;
  final String fileName;
  /// Oldest low-confidence facts are dropped past this.
  final int maxFacts;

  Future<void> load() async {
    final List<Map<String, dynamic>> raw = await storage.readEntries(fileName);
    _facts
      ..clear()
      ..addAll(raw.map(Memory_Fact.fromJson).where((f) => f.text.trim().isNotEmpty));
    notifyListeners();
  }

  /// Every fact, newest first.
  List<Memory_Fact> get facts => List<Memory_Fact>.unmodifiable(_facts.reversed);

  bool get isEmpty => _facts.isEmpty;

  Memory_Fact? byKey(String key) {
    for (final Memory_Fact f in _facts) if (f.key == key) return f;
    return null;
  }

  List<Memory_Fact> inCategory(String category) => facts.where((f) => f.category == category).toList();

  /// Saves a fact. With a [key], replaces the fact that had that key. Identical text (ignoring case) isn't
  /// stored twice: the existing fact is refreshed instead. Returns the stored fact.
  Future<Memory_Fact> remember(String text, { String category = 'general', String? key, String source = 'chat', double confidence = 0.7 }) async {
    final String clean = text.trim();
    Memory_Fact? existing = (key != null) ? byKey(key) : null;
    existing ??= _facts.cast<Memory_Fact?>().firstWhere((f) => f!.text.toLowerCase() == clean.toLowerCase(), orElse: () => null);
    if (existing != null) {
      existing
        ..text = clean
        ..category = category
        ..source = source
        ..confidence = (confidence > existing.confidence) ? confidence : existing.confidence
        ..updatedAt = DateTime.now();
      _facts..remove(existing)..add(existing); // most recent last
      await _save();
      return existing;
    }
    final Memory_Fact fact = Memory_Fact(id: _newId(), text: clean, category: category, key: key, source: source, confidence: confidence);
    _facts.add(fact);
    _trim();
    await _save();
    return fact;
  }

  Future<bool> forget(String id) async {
    final int before = _facts.length;
    _facts.removeWhere((f) => f.id == id);
    if (_facts.length == before) return false;
    await _save();
    return true;
  }

  Future<void> forgetKey(String key) async {
    _facts.removeWhere((f) => f.key == key);
    await _save();
  }

  Future<void> clear() async {
    _facts.clear();
    await _save();
  }

  /// Facts most relevant to [query], best first.
  List<Memory_Fact> recall(String query, { int limit = 5, String? category }) => Text_Search.rank<Memory_Fact>(
    query,
    (category == null) ? _facts : _facts.where((f) => f.category == category),
    (f) => '${f.category} ${f.text}',
    limit: limit,
  );

  /// A bullet list for a system prompt: keyed facts first (they describe who the user is), then the
  /// [limit] most recent others, optionally only from [categories]; plus anything relevant to [query].
  String summary({ int limit = 12, Set<String>? categories, String? query }) {
    final Iterable<Memory_Fact> pool = (categories == null) ? _facts : _facts.where((f) => categories.contains(f.category));
    final List<Memory_Fact> keyed = pool.where((f) => f.key != null).toList();
    final List<Memory_Fact> recent = pool.where((f) => f.key == null).toList().reversed.take(limit).toList();
    final List<Memory_Fact> relevant = (query == null) ? const <Memory_Fact>[] : recall(query, limit: 4);
    final List<Memory_Fact> chosen = <Memory_Fact>[];
    for (final Memory_Fact f in <Memory_Fact>[ ...keyed, ...relevant, ...recent ]) {
      if (!chosen.contains(f)) chosen.add(f);
    }
    return chosen.map((f) => '- ${f.text}').join('\n');
  }

  void _trim() {
    if (_facts.length <= maxFacts) return;
    // drop the oldest unkeyed, least confident facts first
    final List<Memory_Fact> candidates = _facts.where((f) => f.key == null).toList()
      ..sort((a, b) {
        final int byConfidence = a.confidence.compareTo(b.confidence);
        return (byConfidence != 0) ? byConfidence : a.createdAt.compareTo(b.createdAt);
      });
    for (final Memory_Fact f in candidates) {
      if (_facts.length <= maxFacts) break;
      _facts.remove(f);
    }
  }

  Future<void> _save() async {
    await storage.writeJson(fileName, _facts.map((f) => f.toJson()).toList());
    notifyListeners();
  }

  String _newId() {
    _counter = (_counter + 1) % 1296;
    return 'm${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}${_counter.toRadixString(36)}';
  }

  final List<Memory_Fact> _facts = <Memory_Fact>[];
  int _counter = 0;
}
