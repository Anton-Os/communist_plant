import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:communist_plant/services/text/text_search.dart';
import 'package:communist_plant/storage/file_storage.dart';

/// What kind of entry a [Note] is. Apps can use their own strings too.
abstract final class Note_Kind {
  static const String note = 'note';       // typed or dictated
  static const String photo = 'photo';     // text read from a picture, with its caption
  static const String journal = 'journal'; // free writing about the day
  static const String mood = 'mood';       // a mood check-in (see Note.mood)
  static const String session = 'session'; // a guided reflection
  static const String study = 'study';     // something to learn or review
  static const String todo = 'todo';       // a task without a schedule
}

class Note {
  Note({
    required this.id,
    required this.text,
    this.title,
    List<String>? tags,
    this.kind = Note_Kind.note,
    this.author,
    this.mood,
    this.isPinned = false,
    this.isDone = false,
    DateTime? createdAt,
    this.updatedAt,
  }) : tags = tags ?? Notes_Store.extractTags(text),
       createdAt = createdAt ?? DateTime.now();

  final String id;
  String text;
  String? title;
  List<String> tags;
  String kind;
  /// Who wrote or captured it (a companion id, "user"...).
  String? author;
  /// 1 (awful) - 5 (great), for mood check-ins and journal entries.
  int? mood;
  bool isPinned;
  /// For [Note_Kind.todo].
  bool isDone;
  final DateTime createdAt;
  DateTime? updatedAt;

  /// The title, or the first line of the text, shortened.
  String get headline {
    final String source = (title != null && title!.trim().isNotEmpty) ? title!.trim() : text.trim().split('\n').first;
    return (source.length > 60) ? '${source.substring(0, 57)}...' : source;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id, 'text': text, if (title != null) 'title': title, 'tags': tags, 'kind': kind,
    if (author != null) 'author': author, if (mood != null) 'mood': mood,
    if (isPinned) 'pinned': true, if (isDone) 'done': true,
    'createdAt': createdAt.toUtc().toIso8601String(),
    if (updatedAt != null) 'updatedAt': updatedAt!.toUtc().toIso8601String(),
  };

  factory Note.fromJson(Map<String, dynamic> json) => Note(
    id: json['id']?.toString() ?? '',
    text: json['text'] as String? ?? '',
    title: json['title'] as String?,
    tags: (json['tags'] as List?)?.whereType<String>().toList(),
    kind: json['kind'] as String? ?? Note_Kind.note,
    author: json['author'] as String?,
    mood: (json['mood'] as num?)?.toInt(),
    isPinned: json['pinned'] == true,
    isDone: json['done'] == true,
    createdAt: DateTime.tryParse(json['createdAt'] as String? ?? '')?.toLocal(),
    updatedAt: DateTime.tryParse(json['updatedAt'] as String? ?? '')?.toLocal(),
  );
}

/// A notebook on disk: notes, journal entries, mood check-ins and to-dos, searchable by keyword and #tag.
class Notes_Store extends ChangeNotifier {
  Notes_Store(this.storage, { this.fileName = 'notes' });

  final File_Storage storage;
  final String fileName;

  Future<void> load() async {
    final List<Map<String, dynamic>> raw = await storage.readEntries(fileName);
    _notes
      ..clear()
      ..addAll(raw.map(Note.fromJson));
    notifyListeners();
  }

  /// Pinned first, then newest first.
  List<Note> get notes {
    final List<Note> sorted = List<Note>.of(_notes)
      ..sort((a, b) {
        if (a.isPinned != b.isPinned) return a.isPinned ? -1 : 1;
        return b.createdAt.compareTo(a.createdAt);
      });
    return sorted;
  }

  List<Note> ofKind(String kind) => notes.where((n) => n.kind == kind).toList();

  Note? byId(String id) {
    for (final Note n in _notes) if (n.id == id) return n;
    return null;
  }

  Future<Note> add(String text, { String? title, List<String>? tags, String kind = Note_Kind.note, String? author, int? mood, DateTime? at }) async {
    final Note note = Note(id: _newId(), text: text.trim(), title: title, tags: tags, kind: kind, author: author, mood: mood, createdAt: at);
    _notes.add(note);
    await _save();
    return note;
  }

  /// Saves changes made to [note] (an object from this store).
  Future<void> update(Note note) async {
    note.updatedAt = DateTime.now();
    note.tags = <String>{ ...note.tags, ...extractTags(note.text) }.toList();
    await _save();
  }

  Future<bool> remove(String id) async {
    final int before = _notes.length;
    _notes.removeWhere((n) => n.id == id);
    if (_notes.length == before) return false;
    await _save();
    return true;
  }

  Future<void> togglePin(Note note) async { note.isPinned = !note.isPinned; await update(note); }
  Future<void> toggleDone(Note note) async { note.isDone = !note.isDone; await update(note); }

  /// Notes matching [query] (words and #tags), best first.
  List<Note> search(String query, { int limit = 10, String? kind }) {
    final String q = query.trim();
    final Iterable<Note> pool = (kind == null) ? _notes : _notes.where((n) => n.kind == kind);
    if (q.isEmpty) return notes.where((n) => kind == null || n.kind == kind).take(limit).toList();
    if (q.startsWith('#') && !q.contains(' ')) {
      final String tag = q.substring(1).toLowerCase();
      return pool.where((n) => n.tags.contains(tag)).toList()..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    }
    return Text_Search.rank<Note>(q, pool, (n) => '${n.title ?? ''} ${n.text} ${n.tags.join(' ')}', limit: limit, minScore: 0.3);
  }

  List<Note> between(DateTime from, DateTime to) =>
      notes.where((n) => !n.createdAt.isBefore(from) && n.createdAt.isBefore(to)).toList();

  List<Note> onDay(DateTime day) {
    final DateTime start = DateTime(day.year, day.month, day.day);
    return between(start, DateTime(start.year, start.month, start.day + 1));
  }

  /// Every #tag used, most used first.
  List<String> get allTags {
    final Map<String, int> counts = <String, int>{};
    for (final Note n in _notes) for (final String t in n.tags) counts[t] = (counts[t] ?? 0) + 1;
    return counts.keys.toList()..sort((a, b) => counts[b]!.compareTo(counts[a]!));
  }

  /// Average mood (1 - 5) over the last [days] days, or null without mood entries.
  double? averageMood({ int days = 7, DateTime? now }) {
    final DateTime end = now ?? DateTime.now();
    final List<int> moods = _notes
        .where((n) => n.mood != null && end.difference(n.createdAt).inDays < days && !n.createdAt.isAfter(end))
        .map((n) => n.mood!)
        .toList();
    if (moods.isEmpty) return null;
    return moods.reduce((a, b) => a + b) / moods.length;
  }

  static final RegExp _tag = RegExp(r'(?:^|\s)#([A-Za-z][\w-]{0,30})');

  /// "#Work stuff for #today" → ["work", "today"].
  static List<String> extractTags(String text) =>
      _tag.allMatches(text).map((m) => m.group(1)!.toLowerCase()).toSet().toList();

  Future<void> _save() async {
    await storage.writeJson(fileName, _notes.map((n) => n.toJson()).toList());
    notifyListeners();
  }

  String _newId() {
    _counter = (_counter + 1) % 1296;
    return 'n${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}${_counter.toRadixString(36)}';
  }

  final List<Note> _notes = <Note>[];
  int _counter = 0;
}
