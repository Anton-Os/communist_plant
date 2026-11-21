import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

/// Local notifications: show now, schedule once, or repeat (every N minutes, daily, weekly, monthly).
/// Scheduled and repeating notifications are kept by the OS, so they fire even when the app is closed,
/// and survive reboots on Android (with the manifest entries listed in the README).
///
/// These are local notifications created by the app on the device; messages pushed from a server would
/// need Firebase Cloud Messaging on top. Android, iOS and macOS.
///
/// Every scheduling method returns the notification id, which [cancel] takes.
class Notification_Service {
  Notification_Service({
    this.channelId = 'communist_plant',
    this.channelName = 'Reminders',
    this.channelDescription = 'Reminders and updates',
    this.androidIcon = '@mipmap/ic_launcher',
    this.onTap,
  }) {
    _initFuture = init();
  }

  // ------------ Setup ------------ //

  /// Sets up time zones and the plugin. Called by the constructor; await [ready] to wait for it.
  Future<bool> init() async {
    if (!isSupported) {
      print('Notification_Service: notifications are only set up for Android, iOS and macOS');
      return false;
    }
    try {
      await setupTimeZones();
      const DarwinInitializationSettings darwin = DarwinInitializationSettings(
        requestAlertPermission: false, // asked for in requestPermission(), when the app chooses
        requestBadgePermission: false,
        requestSoundPermission: false,
      );
      final bool? ok = await _plugin.initialize(
        settings: InitializationSettings(android: AndroidInitializationSettings(androidIcon), iOS: darwin, macOS: darwin),
        onDidReceiveNotificationResponse: (NotificationResponse response) => onTap?.call(response.payload),
      );
      _isReady = ok ?? false;
    } catch (e) {
      print('Notification_Service: setup failed: $e');
      _isReady = false;
    }
    return _isReady;
  }

  Future<bool> get ready => _initFuture;

  /// Asks the user for permission to show notifications (Android 13+, iOS, macOS). Returns true when allowed.
  /// [exactAlarms] also opens Android's "Alarms & reminders" setting, for notifications at the exact minute
  /// (needs SCHEDULE_EXACT_ALARM in the manifest; without it, Android may deliver a few minutes late).
  Future<bool> requestPermission({ bool exactAlarms = false }) async {
    if (!await ready) return false;
    if (Platform.isAndroid) {
      final AndroidFlutterLocalNotificationsPlugin? android = _android;
      final bool granted = await android?.requestNotificationsPermission() ?? false;
      if (exactAlarms) await android?.requestExactAlarmsPermission();
      return granted;
    }
    if (Platform.isIOS) {
      return await _plugin.resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>()
          ?.requestPermissions(alert: true, badge: true, sound: true) ?? false;
    }
    if (Platform.isMacOS) {
      return await _plugin.resolvePlatformSpecificImplementation<MacOSFlutterLocalNotificationsPlugin>()
          ?.requestPermissions(alert: true, badge: true, sound: true) ?? false;
    }
    return false;
  }

  /// Whether notifications are currently allowed (Android; other platforms report true once set up).
  Future<bool> get areEnabled async {
    if (!await ready) return false;
    if (Platform.isAndroid) return await _android?.areNotificationsEnabled() ?? false;
    return true;
  }

  // ------------ Showing & Scheduling ------------ //

  /// Shows a notification right away.
  Future<int> show(String title, String body, { int? id, String? payload }) async {
    final int nid = id ?? _newId();
    if (!await _ensureReady()) return nid;
    await _plugin.show(id: nid, title: title, body: body, notificationDetails: details, payload: payload);
    return nid;
  }

  /// Shows a notification once at [when] (local time).
  Future<int> scheduleAt(DateTime when, String title, String body, { int? id, String? payload }) async {
    final int nid = id ?? _newId();
    if (!await _ensureReady()) return nid;
    final tz.TZDateTime at = tz.TZDateTime.from(when, tz.local);
    if (!at.isAfter(tz.TZDateTime.now(tz.local))) throw ArgumentError.value(when, 'when', 'must be in the future');
    await _zoned(nid, title, body, at, payload, null);
    return nid;
  }

  /// Every day at [hour]:[minute].
  Future<int> scheduleDaily(int hour, int minute, String title, String body, { int? id, String? payload }) async {
    final int nid = id ?? _newId();
    if (!await _ensureReady()) return nid;
    await _zoned(nid, title, body, nextDaily(tz.TZDateTime.now(tz.local), hour, minute), payload, DateTimeComponents.time);
    return nid;
  }

  /// Every week on [weekday] (DateTime.monday ... DateTime.sunday) at [hour]:[minute].
  Future<int> scheduleWeekly(int weekday, int hour, int minute, String title, String body, { int? id, String? payload }) async {
    final int nid = id ?? _newId();
    if (!await _ensureReady()) return nid;
    await _zoned(nid, title, body, nextWeekly(tz.TZDateTime.now(tz.local), weekday, hour, minute), payload, DateTimeComponents.dayOfWeekAndTime);
    return nid;
  }

  /// Every month on [day] (1 - 31) at [hour]:[minute]. Months without that day are skipped by the OS, so use 28 or less to never miss one.
  Future<int> scheduleMonthly(int day, int hour, int minute, String title, String body, { int? id, String? payload }) async {
    final int nid = id ?? _newId();
    if (!await _ensureReady()) return nid;
    await _zoned(nid, title, body, nextMonthly(tz.TZDateTime.now(tz.local), day, hour, minute), payload, DateTimeComponents.dayOfMonthAndTime);
    return nid;
  }

  /// Repeats every [interval] (at least one minute), starting one interval from now.
  Future<int> repeatEvery(Duration interval, String title, String body, { int? id, String? payload }) async {
    if (interval < const Duration(minutes: 1)) throw ArgumentError.value(interval, 'interval', 'must be at least one minute');
    final int nid = id ?? _newId();
    if (!await _ensureReady()) return nid;
    await _plugin.periodicallyShowWithDuration(
      id: nid,
      title: title,
      body: body,
      repeatDurationInterval: interval,
      notificationDetails: details,
      androidScheduleMode: await _scheduleMode(),
      payload: payload,
    );
    return nid;
  }

  Future<void> _zoned(int id, String title, String body, tz.TZDateTime at, String? payload, DateTimeComponents? repeat) async {
    await _plugin.zonedSchedule(
      id: id,
      title: title,
      body: body,
      scheduledDate: at,
      notificationDetails: details,
      androidScheduleMode: await _scheduleMode(),
      payload: payload,
      matchDateTimeComponents: repeat,
    );
  }

  /// Exact timing when Android allows it, otherwise inexact (may arrive a few minutes late) rather than failing.
  Future<AndroidScheduleMode> _scheduleMode() async {
    if (!Platform.isAndroid) return AndroidScheduleMode.inexactAllowWhileIdle;
    final bool exact = await _android?.canScheduleExactNotifications() ?? false;
    return exact ? AndroidScheduleMode.exactAllowWhileIdle : AndroidScheduleMode.inexactAllowWhileIdle;
  }

  // ------------ Managing ------------ //

  Future<void> cancel(int id) async { if (await _ensureReady()) await _plugin.cancel(id: id); }

  Future<void> cancelAll() async { if (await _ensureReady()) await _plugin.cancelAll(); }

  /// Scheduled and repeating notifications that haven't been cancelled.
  Future<List<PendingNotificationRequest>> pending() async =>
      (await _ensureReady()) ? await _plugin.pendingNotificationRequests() : const <PendingNotificationRequest>[];

  /// The payload of the notification that launched the app, if the app was opened by tapping one.
  Future<String?> launchPayload() async {
    if (!await _ensureReady()) return null;
    final NotificationAppLaunchDetails? launch = await _plugin.getNotificationAppLaunchDetails();
    return (launch?.didNotificationLaunchApp ?? false) ? launch!.notificationResponse?.payload : null;
  }

  // ------------ Time Helpers ------------ //

  /// Next [hour]:[minute] strictly after [now], in [now]'s time zone (DST-safe).
  static tz.TZDateTime nextDaily(tz.TZDateTime now, int hour, int minute) {
    _checkTime(hour, minute);
    tz.TZDateTime t = tz.TZDateTime(now.location, now.year, now.month, now.day, hour, minute);
    if (!t.isAfter(now)) t = tz.TZDateTime(now.location, now.year, now.month, now.day + 1, hour, minute);
    return t;
  }

  /// Next [weekday] at [hour]:[minute] strictly after [now].
  static tz.TZDateTime nextWeekly(tz.TZDateTime now, int weekday, int hour, int minute) {
    if (weekday < DateTime.monday || weekday > DateTime.sunday) throw RangeError.range(weekday, 1, 7, 'weekday');
    tz.TZDateTime t = nextDaily(now, hour, minute);
    while (t.weekday != weekday) t = tz.TZDateTime(t.location, t.year, t.month, t.day + 1, hour, minute);
    return t;
  }

  /// Next [day] of a month at [hour]:[minute] strictly after [now], skipping months that are too short.
  static tz.TZDateTime nextMonthly(tz.TZDateTime now, int day, int hour, int minute) {
    if (day < 1 || day > 31) throw RangeError.range(day, 1, 31, 'day');
    _checkTime(hour, minute);
    for (int add = 0; add < 24; add++) {
      final int month = now.month + add;
      final int daysInMonth = DateTime(now.year, month + 1, 0).day;
      if (day > daysInMonth) continue;
      final tz.TZDateTime t = tz.TZDateTime(now.location, now.year, month, day, hour, minute);
      if (t.isAfter(now)) return t;
    }
    throw StateError('unreachable');
  }

  static void _checkTime(int hour, int minute) {
    if (hour < 0 || hour > 23) throw RangeError.range(hour, 0, 23, 'hour');
    if (minute < 0 || minute > 59) throw RangeError.range(minute, 0, 59, 'minute');
  }

  /// Loads the time zone database and sets the device's zone as local (once per app).
  static Future<void> setupTimeZones() => _timeZones ??= _loadTimeZones();

  static Future<void> _loadTimeZones() async {
    tz_data.initializeTimeZones();
    try {
      final dynamic info = await FlutterTimezone.getLocalTimezone();
      final String name = (info is String) ? info : (info.identifier as String); // TimezoneInfo in flutter_timezone 5.x
      tz.setLocalLocation(tz.getLocation(name));
      return;
    } catch (e) {
      print('Notification_Service: could not read the device time zone ($e), matching by UTC offset instead');
    }
    final int offset = DateTime.now().timeZoneOffset.inMilliseconds;
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    for (final tz.Location location in tz.timeZoneDatabase.locations.values) {
      if (location.timeZone(nowMs).offset == offset) { tz.setLocalLocation(location); return; }
    }
  }

  // ------------ State ------------ //

  static bool get isSupported => !kIsWeb && (Platform.isAndroid || Platform.isIOS || Platform.isMacOS);

  bool get isReady => _isReady;

  Future<bool> _ensureReady() async {
    if (await ready) return true;
    print('Notification_Service: not set up, notification skipped');
    return false;
  }

  AndroidFlutterLocalNotificationsPlugin? get _android =>
      _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

  /// How notifications look (Android channel, importance...). Replace it to customize.
  NotificationDetails get details => _details ??= NotificationDetails(
    android: AndroidNotificationDetails(channelId, channelName, channelDescription: channelDescription,
        importance: Importance.high, priority: Priority.high),
    iOS: const DarwinNotificationDetails(),
    macOS: const DarwinNotificationDetails(),
  );
  set details(NotificationDetails value) => _details = value;

  int _newId() => _lastId = (_lastId == 0) ? (DateTime.now().millisecondsSinceEpoch ~/ 1000) & 0x3FFFFFFF : _lastId + 1;

  final String channelId;
  final String channelName;
  final String channelDescription;
  /// Android small icon (a drawable or mipmap resource).
  final String androidIcon;
  /// Called with the payload when the user taps a notification while the app is running.
  void Function(String? payload)? onTap;

  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  late final Future<bool> _initFuture;
  NotificationDetails? _details;
  bool _isReady = false;
  int _lastId = 0;
  static Future<void>? _timeZones;
}
