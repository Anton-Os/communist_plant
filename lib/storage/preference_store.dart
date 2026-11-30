import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:communist_plant/rem/sleep_schedule.dart';
import 'package:communist_plant/storage/file_storage.dart';

/// User preferences and settings as one JSON document: typed getters with fallbacks, writes saved right away.
/// Listen to it (it's a [ChangeNotifier]) or to [changes] for the keys that changed.
///
/// Values must be JSON-encodable (String, num, bool, null, List and Map of those). Times of day are stored as
/// "HH:mm" (see [getClock] / [setClock]) and dates as ISO-8601 (see [getDate] / [setDate]).
class Preference_Store extends ChangeNotifier {
  Preference_Store(this.storage, { this.fileName = 'preferences' });

  final File_Storage storage;
  final String fileName;

  /// Reads the saved preferences. Safe to call again to reload.
  Future<void> load() async {
    final Map<String, dynamic>? saved = await storage.readJsonMap(fileName);
    _values
      ..clear()
      ..addAll(saved ?? const <String, dynamic>{});
    _isLoaded = true;
    notifyListeners();
  }

  bool get isLoaded => _isLoaded;

  /// A copy of everything stored.
  Map<String, dynamic> get all => Map<String, dynamic>.unmodifiable(_values);

  bool has(String key) => _values.containsKey(key);

  // ------------ Reading ------------ //

  Object? get(String key) => _values[key];

  String getString(String key, [ String fallback = '' ]) {
    final Object? v = _values[key];
    return (v is String) ? v : fallback;
  }

  String? getStringOrNull(String key) {
    final Object? v = _values[key];
    return (v is String && v.isNotEmpty) ? v : null;
  }

  int getInt(String key, [ int fallback = 0 ]) {
    final Object? v = _values[key];
    return (v is num) ? v.toInt() : fallback;
  }

  double getDouble(String key, [ double fallback = 0.0 ]) {
    final Object? v = _values[key];
    return (v is num) ? v.toDouble() : fallback;
  }

  bool getBool(String key, [ bool fallback = false ]) {
    final Object? v = _values[key];
    return (v is bool) ? v : fallback;
  }

  List<String> getStringList(String key) {
    final Object? v = _values[key];
    return (v is List) ? v.whereType<String>().toList() : <String>[];
  }

  Map<String, dynamic> getMap(String key) {
    final Object? v = _values[key];
    return (v is Map) ? Map<String, dynamic>.from(v) : <String, dynamic>{};
  }

  DateTime? getDate(String key) {
    final Object? v = _values[key];
    return (v is String) ? DateTime.tryParse(v)?.toLocal() : null;
  }

  Clock_Time? getClock(String key) => Clock_Time.tryParse(getStringOrNull(key));

  // ------------ Writing ------------ //

  /// Stores [value] under [key] (null removes it) and saves.
  Future<void> set(String key, Object? value) async {
    if (value == null) return remove(key);
    if (_values[key] == value) return;
    _values[key] = value;
    await _save(<String>{ key });
  }

  /// Stores several values in one write.
  Future<void> setAll(Map<String, Object?> values) async {
    final Set<String> changed = <String>{};
    values.forEach((key, value) {
      if (value == null) {
        if (_values.remove(key) != null) changed.add(key);
      } else if (_values[key] != value) {
        _values[key] = value;
        changed.add(key);
      }
    });
    if (changed.isNotEmpty) await _save(changed);
  }

  Future<void> setDate(String key, DateTime? value) => set(key, value?.toUtc().toIso8601String());
  Future<void> setClock(String key, Clock_Time? value) => set(key, value?.format());

  /// Adds [value] to the string list under [key] (no duplicates, case-insensitive). Returns false if it was there.
  Future<bool> addToList(String key, String value, { int? maxLength }) async {
    final String v = value.trim();
    if (v.isEmpty) return false;
    final List<String> list = getStringList(key);
    if (list.any((e) => e.toLowerCase() == v.toLowerCase())) return false;
    list.add(v);
    if (maxLength != null && list.length > maxLength) list.removeRange(0, list.length - maxLength);
    await set(key, list);
    return true;
  }

  Future<bool> removeFromList(String key, String value) async {
    final List<String> list = getStringList(key);
    final int before = list.length;
    list.removeWhere((e) => e.toLowerCase() == value.trim().toLowerCase());
    if (list.length == before) return false;
    await set(key, list);
    return true;
  }

  Future<void> remove(String key) async {
    if (!_values.containsKey(key)) return;
    _values.remove(key);
    await _save(<String>{ key });
  }

  Future<void> clear() async {
    final Set<String> keys = _values.keys.toSet();
    _values.clear();
    await _save(keys);
  }

  /// Keys whose values changed, after each save.
  Stream<Set<String>> get changes => _changes.stream;

  Future<void> _save(Set<String> keys) async {
    await storage.writeJson(fileName, _values);
    if (!_changes.isClosed) _changes.add(keys);
    notifyListeners();
  }

  @override
  void dispose() {
    _changes.close();
    super.dispose();
  }

  final Map<String, dynamic> _values = <String, dynamic>{};
  final StreamController<Set<String>> _changes = StreamController<Set<String>>.broadcast();
  bool _isLoaded = false;
}
