import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show TimeOfDay;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;
import '../config/api_config.dart';
import 'hitam_auth_service.dart';
import 'hitam_scraper_service.dart';

/// Enterprise-grade Notification Service for Intelligent ERP.
/// Handles native local notifications, OS system tray banners,
/// background triggers, sound/vibration channels, exact period alarms,
/// and evening daily summaries that work even when the app is closed or killed.
class NotificationService {
  static final NotificationService _instance = NotificationService._internal();
  factory NotificationService() => _instance;
  NotificationService._internal();

  final FlutterLocalNotificationsPlugin _localNotifications =
      FlutterLocalNotificationsPlugin();

  bool _isInitialized = false;
  bool _isAppInForeground = false;

  bool get isAppInForeground => _isAppInForeground;

  /// Tracks whether the Flutter UI is currently open in the foreground so
  /// routine notifications stay quiet while the user is actively using the app.
  void setAppForeground(bool value) {
    _isAppInForeground = value;
  }

  // Stream controller to broadcast notification taps for deep linking
  final StreamController<String?> _payloadStreamController =
      StreamController<String?>.broadcast();
  Stream<String?> get onNotificationTap => _payloadStreamController.stream;

  // Stream controller to broadcast real-time attendance updates to active screens
  final StreamController<StudentAttendanceReport> _attendanceUpdateController =
      StreamController<StudentAttendanceReport>.broadcast();
  Stream<StudentAttendanceReport> get onAttendanceUpdated =>
      _attendanceUpdateController.stream;

  // Stream controller to refresh in-app unread notification badges
  final StreamController<void> _notificationsChangedController =
      StreamController<void>.broadcast();
  Stream<void> get onNotificationsChanged =>
      _notificationsChangedController.stream;

  String? _pendingLaunchPayload;

  /// Returns and clears any notification payload that cold-launched the app.
  String? consumePendingLaunchPayload() {
    final p = _pendingLaunchPayload;
    _pendingLaunchPayload = null;
    return p;
  }

  void notifyInboxChanged() {
    if (!_notificationsChangedController.isClosed) {
      _notificationsChangedController.add(null);
    }
  }

  /// Deterministic FNV-1a 32-bit hash so notification & alarm IDs stay identical
  /// across app restarts and WorkManager background isolates.
  static int stableNotificationId(String key) {
    int hash = 0x811c9dc5;
    for (int i = 0; i < key.length; i++) {
      hash ^= key.codeUnitAt(i);
      hash = (hash * 0x01000193) & 0x7fffffff;
    }
    return (hash % 899999) + 100000;
  }

  /// Matches either short ('Mon') or full ('Monday') weekday strings.
  static int? parseWeekday(String rawDay) {
    final clean = rawDay.toLowerCase().trim();
    if (clean.length < 3) return null;
    switch (clean.substring(0, 3)) {
      case 'mon':
        return DateTime.monday;
      case 'tue':
        return DateTime.tuesday;
      case 'wed':
        return DateTime.wednesday;
      case 'thu':
        return DateTime.thursday;
      case 'fri':
        return DateTime.friday;
      case 'sat':
        return DateTime.saturday;
      case 'sun':
        return DateTime.sunday;
      default:
        return null;
    }
  }

  static const String _readLocalIdsKey = 'read_local_notification_ids';
  static const String _scheduledTimetableIdsKey = 'scheduled_timetable_notif_ids';
  static const String _timetableSignaturePrefix = 'timetable_signature_';

  /// Canonical fingerprint of a timetable so semester or period updates trigger
  /// alarm rescheduling and clear stale cooldowns.
  static String computeTimetableSignature(StudentTimeTableReport report) {
    final headers = report.periodHeaders.map((h) => h.trim()).join('|');
    final days = report.schedules
        .map((d) =>
            '${parseWeekday(d.day) ?? d.day.trim()}:${d.subjects.map((s) => s.trim().toUpperCase()).join(',')}')
        .join(';');
    final allocs = report.allocations
        .map((a) =>
            '${a.code.trim().toUpperCase()}=${a.name.trim()}|${a.facultyName.trim()}')
        .toList()
      ..sort();
    return '$headers#$days#${allocs.join(';')}';
  }

  /// Marks a locally generated notification ID (e.g. shortage/fee alert) as read.
  Future<void> markLocalAlertRead(String id) async {
    if (id.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = prefs.getStringList(_readLocalIdsKey) ?? <String>[];
      if (!list.contains(id)) {
        list.add(id);
        // Keep list bounded to recent 50 IDs
        if (list.length > 50) {
          list.removeRange(0, list.length - 50);
        }
        await prefs.setStringList(_readLocalIdsKey, list);
      }
      notifyInboxChanged();
    } catch (_) {}
  }

  Future<Set<String>> getReadLocalAlertIds() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return (prefs.getStringList(_readLocalIdsKey) ?? <String>[]).toSet();
    } catch (_) {
      return <String>{};
    }
  }

  static const String channelId = 'intelligent_erp_urgent_channel';
  static const String channelName = 'HITAM Campus Alerts & Deadlines';
  static const String channelDescription =
      'Notifications for assignments, exams, fees, and official announcements.';

  static const String attendanceChannelId = 'intelligent_erp_attendance_channel_v2';
  static const String attendanceChannelName = 'HITAM Attendance & Academic Alerts';
  static const String attendanceChannelDescription =
      'Real-time notifications for subject attendance (Present/Absent) with faculty and subject details.';

  static const String timetableChannelId = 'intelligent_erp_timetable_channel';
  static const String timetableChannelName = 'HITAM Period & Class Reminders';
  static const String timetableChannelDescription =
      'Timetable period alerts with class schedule, subject, and faculty details.';

  static const String summaryChannelId = 'intelligent_erp_daily_summary_channel';
  static const String summaryChannelName = 'HITAM Daily Attendance Summary';
  static const String summaryChannelDescription =
      'Evening overview of classes conducted, attended, missed, and daily attendance percentage.';

  /// Initialize local and background notification handling
  Future<void> initialize() async {
    if (_isInitialized) return;

    // 1. Initialize timezone database for exact period and evening alarms
    try {
      tz.initializeTimeZones();
      tz.setLocalLocation(tz.getLocation('Asia/Kolkata'));
    } catch (e) {
      debugPrint('Timezone initialization note: $e');
    }

    // Android Setup: use default launcher icon
    const AndroidInitializationSettings androidSettings =
        AndroidInitializationSettings('@mipmap/ic_launcher');

    // iOS / macOS Setup
    const DarwinInitializationSettings darwinSettings =
        DarwinInitializationSettings(
      requestAlertPermission: true,
      requestBadgePermission: true,
      requestSoundPermission: true,
    );

    // Linux Setup
    final LinuxInitializationSettings linuxSettings =
        LinuxInitializationSettings(
      defaultActionName: 'Open Notification',
    );

    final InitializationSettings initSettings = InitializationSettings(
      android: androidSettings,
      iOS: darwinSettings,
      macOS: darwinSettings,
      linux: linuxSettings,
    );

    try {
      await _localNotifications.initialize(
        settings: initSettings,
        onDidReceiveNotificationResponse: (NotificationResponse response) {
          debugPrint('Notification clicked with payload: ${response.payload}');
          if (response.payload != null && response.payload!.isNotEmpty) {
            _payloadStreamController.add(response.payload);
          }
        },
      );

      // Capture cold-start notification tap when app was terminated
      try {
        final launchDetails =
            await _localNotifications.getNotificationAppLaunchDetails();
        if (launchDetails != null &&
            launchDetails.didNotificationLaunchApp &&
            (launchDetails.notificationResponse?.payload?.isNotEmpty ?? false)) {
          _pendingLaunchPayload = launchDetails.notificationResponse!.payload;
        }
      } catch (_) {}

      // Create Android Notification Channels with maximum priority
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        final AndroidFlutterLocalNotificationsPlugin? androidImplementation =
            _localNotifications.resolvePlatformSpecificImplementation<
                AndroidFlutterLocalNotificationsPlugin>();

        await androidImplementation?.createNotificationChannel(
          const AndroidNotificationChannel(
            channelId,
            channelName,
            description: channelDescription,
            importance: Importance.max,
            enableVibration: true,
            playSound: true,
          ),
        );

        await androidImplementation?.createNotificationChannel(
          const AndroidNotificationChannel(
            attendanceChannelId,
            attendanceChannelName,
            description: attendanceChannelDescription,
            importance: Importance.max,
            enableVibration: true,
            playSound: true,
          ),
        );

        await androidImplementation?.createNotificationChannel(
          const AndroidNotificationChannel(
            timetableChannelId,
            timetableChannelName,
            description: timetableChannelDescription,
            importance: Importance.max,
            enableVibration: true,
            playSound: true,
          ),
        );

        await androidImplementation?.createNotificationChannel(
          const AndroidNotificationChannel(
            summaryChannelId,
            summaryChannelName,
            description: summaryChannelDescription,
            importance: Importance.max,
            enableVibration: true,
            playSound: true,
          ),
        );
      }

      _isInitialized = true;
      debugPrint('NotificationService initialized successfully with all channels.');
    } catch (e) {
      debugPrint('NotificationService initialization failed: $e');
    }
  }

  /// Request runtime notification permissions on Android 13+ and iOS
  Future<bool> requestPermissions() async {
    if (kIsWeb) return true;

    try {
      if (defaultTargetPlatform == TargetPlatform.android) {
        final AndroidFlutterLocalNotificationsPlugin? androidImplementation =
            _localNotifications.resolvePlatformSpecificImplementation<
                AndroidFlutterLocalNotificationsPlugin>();
        final bool? granted =
            await androidImplementation?.requestNotificationsPermission();
        debugPrint('Android notification permission status: $granted');
        return granted ?? false;
      } else if (defaultTargetPlatform == TargetPlatform.iOS) {
        final IOSFlutterLocalNotificationsPlugin? iosImplementation =
            _localNotifications.resolvePlatformSpecificImplementation<
                IOSFlutterLocalNotificationsPlugin>();
        final bool? granted = await iosImplementation?.requestPermissions(
          alert: true,
          badge: true,
          sound: true,
        );
        return granted ?? false;
      } else if (defaultTargetPlatform == TargetPlatform.macOS) {
        final MacOSFlutterLocalNotificationsPlugin? macOSImplementation =
            _localNotifications.resolvePlatformSpecificImplementation<
                MacOSFlutterLocalNotificationsPlugin>();
        final bool? granted = await macOSImplementation?.requestPermissions(
          alert: true,
          badge: true,
          sound: true,
        );
        return granted ?? false;
      }
    } catch (e) {
      debugPrint('Error requesting notification permissions: $e');
    }
    return true;
  }

  /// Trigger an immediate native heads-up system banner
  Future<void> showNotification({
    int id = 0,
    required String title,
    required String body,
    String? payload,
    String type = 'general',
    bool allowInForeground = false,
  }) async {
    if (_isAppInForeground && !allowInForeground) {
      notifyInboxChanged();
      debugPrint('Notification suppressed while app is open: $title');
      return;
    }

    if (!_isInitialized) {
      await initialize();
    }

    final tLower = type.toLowerCase();
    final isAttendance = tLower == 'attendance';
    final isTimetable = tLower == 'timetable' || tLower == 'period';
    final isSummary = tLower == 'summary' || tLower == 'evening';

    String targetChannelId = channelId;
    String targetChannelName = channelName;
    String targetChannelDesc = channelDescription;
    String summaryHeader = 'HITAM ERP • ${type.toUpperCase()}';
    AndroidNotificationCategory category = AndroidNotificationCategory.event;

    if (isAttendance) {
      targetChannelId = attendanceChannelId;
      targetChannelName = attendanceChannelName;
      targetChannelDesc = attendanceChannelDescription;
      summaryHeader = 'HITAM ERP • ATTENDANCE';
      category = AndroidNotificationCategory.status;
    } else if (isTimetable) {
      targetChannelId = timetableChannelId;
      targetChannelName = timetableChannelName;
      targetChannelDesc = timetableChannelDescription;
      summaryHeader = 'HITAM ERP • TIMETABLE';
      category = AndroidNotificationCategory.reminder;
    } else if (isSummary) {
      targetChannelId = summaryChannelId;
      targetChannelName = summaryChannelName;
      targetChannelDesc = summaryChannelDescription;
      summaryHeader = 'HITAM ERP • DAILY SUMMARY';
      category = AndroidNotificationCategory.status;
    }

    final cleanTitle = title.replaceAll('⚠️', '').trim();

    final AndroidNotificationDetails androidDetails =
        AndroidNotificationDetails(
      targetChannelId,
      targetChannelName,
      channelDescription: targetChannelDesc,
      importance: Importance.max,
      priority: Priority.max,
      showWhen: true,
      enableVibration: true,
      playSound: true,
      visibility: NotificationVisibility.public,
      category: category,
      styleInformation: BigTextStyleInformation(
        body,
        contentTitle: cleanTitle,
        summaryText: summaryHeader,
      ),
    );

    const DarwinNotificationDetails darwinDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
      interruptionLevel: InterruptionLevel.timeSensitive,
    );

    final NotificationDetails platformDetails = NotificationDetails(
      android: androidDetails,
      iOS: darwinDetails,
      macOS: darwinDetails,
    );

    try {
      await _localNotifications.show(
        id: id == 0
            ? DateTime.now().millisecondsSinceEpoch.remainder(100000)
            : id,
        title: cleanTitle,
        body: body,
        notificationDetails: platformDetails,
        payload: payload ?? (isAttendance ? 'attendance' : type),
      );
      notifyInboxChanged();
      debugPrint('Notification displayed: $cleanTitle');
    } catch (e) {
      debugPrint('Failed to show notification: $e');
    }
  }

  /// Simulate / trigger a delayed background notification.
  /// Allows the user to minimize the app, wait [delaySeconds], and see the native
  /// system banner appear in the OS notification shade / lock screen!
  Future<void> triggerBackgroundSimulation({
    required String title,
    required String body,
    int delaySeconds = 5,
    String? payload,
    String type = 'urgent',
  }) async {
    debugPrint(
        'Triggering background notification in $delaySeconds seconds. Minimize app now to see notification!');

    Timer(Duration(seconds: delaySeconds), () async {
      await showNotification(
        id: DateTime.now().millisecondsSinceEpoch.remainder(100000),
        title: title,
        body: body,
        payload: payload,
        type: type,
      );
    });
  }

  // Active User Session State for Role-Based Targeting
  String _currentRole = 'student';
  String _currentUserId = '';
  String _currentEmail = '';

  String get currentRole => _currentRole;
  String get currentUserId => _currentUserId;
  String get currentEmail => _currentEmail;

  Timer? _realtimeTimer;
  final Set<String> _presentedNotifIds = <String>{};
  DateTime _lastPollTimestamp =
      DateTime.now().subtract(const Duration(seconds: 15));

  /// Update the active user session for role-targeted notifications
  void setUserSession({
    required String role,
    required String userId,
    String? email,
  }) {
    _currentRole = role.toLowerCase();
    _currentUserId = userId;
    if (email != null && email.isNotEmpty) {
      _currentEmail = email.toLowerCase();
    }
    debugPrint(
        'NotificationService: Session updated -> Role: $_currentRole, User: $_currentUserId');

    // Register stable device token with backend
    _registerStableDeviceToken();

    // If student session, launch real-time attendance watcher
    if (_currentRole == 'student' && _currentUserId.isNotEmpty) {
      startAttendanceWatcher(_currentUserId);
    } else {
      stopAttendanceWatcher();
    }

    // Restart real-time monitoring for the updated role
    startRealtimePulse();
  }

  Future<void> _registerStableDeviceToken() async {
    String token;
    try {
      final prefs = await SharedPreferences.getInstance();
      const tokenKey = 'notification_device_token';
      token = prefs.getString(tokenKey) ?? '';
      if (token.isEmpty) {
        token = 'device_${DateTime.now().millisecondsSinceEpoch}';
        await prefs.setString(tokenKey, token);
      }
    } catch (_) {
      token = 'token_${_currentRole}_${_currentUserId.isNotEmpty ? _currentUserId : 'anon'}';
    }
    await registerDeviceToken(
      userId: _currentUserId,
      role: _currentRole,
      email: _currentEmail,
      token: token,
    );
  }

  /// Clears active notification watchers, pulse, and scheduled alarms on logout.
  Future<void> clearSession() async {
    stopAttendanceWatcher();
    stopRealtimePulse();
    _activeWatchingRoll = '';
    _currentUserId = '';
    _currentEmail = '';
    _currentRole = 'student';
    _presentedNotifIds.clear();
    _lastMinimizeSyncAt = null;
    try {
      await _localNotifications.cancelAll();
    } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_scheduledTimetableIdsKey);
      for (final k in prefs.getKeys().toList()) {
        if (k.startsWith(_timetableSignaturePrefix) ||
            k.startsWith('last_period_notif_')) {
          await prefs.remove(k);
        }
      }
    } catch (_) {}
    notifyInboxChanged();
  }

  // ===========================================================================
  // REAL-TIME STUDENT ATTENDANCE MONITORING & DIFF ENGINE
  // ===========================================================================
  Timer? _attendanceWatcherTimer;
  String _activeWatchingRoll = '';
  DateTime? _lastMinimizeSyncAt;

  /// Start periodic background watcher for student attendance updates.
  /// Runs periodically while app is running, fetching the latest attendance
  /// from WebPros and notifying the student of new Present/Absent marks.
  void startAttendanceWatcher(String rollNo) {
    if (rollNo.isEmpty) return;
    _activeWatchingRoll = rollNo;
    _attendanceWatcherTimer?.cancel();

    // Trigger an immediate background sync on startup
    Future.microtask(() async {
      await syncAttendanceNow();
      await syncTimetableAndReminders();
    });

    // Check periodically every 2 minutes for real-time live attendance updates
    _attendanceWatcherTimer =
        Timer.periodic(const Duration(minutes: 2), (_) async {
      await syncAttendanceNow();
    });
    debugPrint('NotificationService: Real-time attendance watcher active for roll: $rollNo');
  }

  /// Stop attendance watcher
  void stopAttendanceWatcher() {
    _attendanceWatcherTimer?.cancel();
    _attendanceWatcherTimer = null;
  }

  /// Trigger an immediate silent sync and diff of attendance from live WebPros portal
  Future<void> syncAttendanceNow() async {
    String roll = _activeWatchingRoll.isNotEmpty
        ? _activeWatchingRoll
        : (HitamAuthService().activeUserId ?? '');

    if (roll.isEmpty) {
      try {
        final prefs = await SharedPreferences.getInstance();
        roll = prefs.getString('hitam_user_id') ?? '';
        if (roll.isNotEmpty) {
          _activeWatchingRoll = roll;
        }
      } catch (_) {}
    }

    if (roll.isEmpty) return;

    try {
      // Ensure authenticated with stored credentials before scraping
      await HitamAuthService().ensureAuthenticated();

      final scraper = HitamScraperService();
      final report = await scraper.fetchStudentAttendanceReport(roll);
      if (report != null && report.subjects.isNotEmpty) {
        // Broadcast real-time live report immediately so UI screens update with 0ms delay
        _attendanceUpdateController.add(report);
        if (_isAppInForeground) {
          await checkAndNotifyAttendance(report, suppressOsNotification: true);
          notifyInboxChanged();
          return;
        }
        await checkAndNotifyAttendance(report);
        // Check shortage warning (<75% attendance)
        await checkShortageWarning(report);
        // Automatically check if evening attendance summary should be pushed
        await checkAndPushEveningSummary(report);
      } else if (_isAppInForeground) {
        return;
      }
      // Check unpaid fees and current period reminders independently (background only)
      await checkAndNotifyFees(roll);
      await checkAndNotifyCurrentPeriod();
    } catch (e) {
      debugPrint('Background attendance sync error: $e');
    }
  }

  /// Triggers an immediate silent real-time refresh of all student modules from WebPros
  Future<void> syncAllStudentDataNow([String? rollNo]) async {
    final roll = (rollNo != null && rollNo.isNotEmpty)
        ? rollNo
        : (_activeWatchingRoll.isNotEmpty
            ? _activeWatchingRoll
            : (HitamAuthService().activeUserId ?? ''));
    if (roll.isEmpty) return;

    await syncAttendanceNow();
    try {
      final scraper = HitamScraperService();
      final results = await Future.wait([
        scraper.fetchStudentFees(roll),
        scraper.fetchStudentMarks(roll),
        scraper.fetchStudentTimeTable(),
        scraper.fetchStudentBacklogs(roll),
        scraper.fetchStudentAcademicRegister(roll),
      ]);
      final ttReport = results[2] as StudentTimeTableReport?;
      if (ttReport != null && ttReport.schedules.isNotEmpty) {
        await syncTimetableIfChanged(ttReport, rollNo: roll);
      }
      if (!_isAppInForeground) {
        await checkAndNotifyAllStudentAlerts(roll);
      } else {
        notifyInboxChanged();
      }
    } catch (_) {}
  }

  /// Formats attendance percentage safely avoiding rounding up to 75.00% when below cutoff
  static String formatReportPercentage(double pct) {
    if (pct < 75.0 && pct.toStringAsFixed(2) == '75.00') {
      return '74.99';
    }
    return pct.toStringAsFixed(2);
  }

  /// Checks whether overall attendance is below the mandatory 75% cutoff
  /// and automatically pushes an urgent notification to the student's status bar.
  Future<void> checkShortageWarning(
    StudentAttendanceReport report, {
    bool force = false,
  }) async {
    if (_isAppInForeground) return;
    // Only warn if classes have actually been held (>0) and attendance is below 75%
    if (report.totalHeld <= 0 || report.overallPercentage >= 75.0) {
      return;
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      final lastNotifKey = 'last_shortage_notif_time_${report.rollNo}';
      final lastHeldKey = 'last_shortage_held_${report.rollNo}';

      final lastNotifMs = prefs.getInt(lastNotifKey) ?? 0;
      final lastHeld = prefs.getInt(lastHeldKey) ?? -1;
      final nowMs = DateTime.now().millisecondsSinceEpoch;

      // Throttle rapid duplicates within 15 seconds
      if (nowMs - lastNotifMs < 15 * 1000) {
        return;
      }

      // Notify if: forced (e.g. on minimize), OR classes held changed, OR more than 2 hours since last shortage alert
      final bool shouldNotify = force ||
          (report.totalHeld != lastHeld) ||
          (nowMs - lastNotifMs > 2 * 3600 * 1000);

      if (shouldNotify) {
        await prefs.setInt(lastNotifKey, nowMs);
        await prefs.setInt(lastHeldKey, report.totalHeld);

        final int notifId = stableNotificationId('shortage_${report.rollNo}');

        final classesNeeded = report.classesNeeded > 0
            ? 'Need to attend ${report.classesNeeded} consecutive classes to reach 75%.'
            : 'Attend upcoming classes to reach 75%.';

        final pctFormatted = formatReportPercentage(report.overallPercentage);

        await showNotification(
          id: notifId,
          title: 'Attendance Shortage: $pctFormatted%',
          body: 'Your attendance is $pctFormatted%, which is below the mandatory 75% cutoff (${report.totalAttended}/${report.totalHeld} classes).\n'
              '$classesNeeded Tap to view subject-wise breakdown.',
          payload: 'attendance',
          type: 'attendance',
        );
        debugPrint('Shortage warning notification pushed for ${report.rollNo}: ${report.overallPercentage}%');

        // Persist to backend notifications feed for student and parent
        try {
          await http.post(
            Uri.parse('${ApiConfig.baseUrl}/api/notifications'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'title': 'Attendance Shortage: $pctFormatted%',
              'body': 'Your aggregate attendance is $pctFormatted%, which is below the mandatory 75% cutoff (${report.totalAttended}/${report.totalHeld} classes).\n$classesNeeded',
              'targetRole': 'student',
              'senderRole': 'admin',
              'senderName': 'HITAM Academic Cell',
              'type': 'attendance',
              'priority': 'urgent',
              'targetScreen': 'attendance',
              'userId': report.rollNo,
            }),
          ).timeout(const Duration(seconds: 4));

          await http.post(
            Uri.parse('${ApiConfig.baseUrl}/api/notifications'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'title': 'Ward Attendance Shortage Alert: $pctFormatted%',
              'body': 'Your ward (${report.studentName.isNotEmpty ? report.studentName : report.rollNo}) is at $pctFormatted% attendance (${report.totalAttended}/${report.totalHeld} classes), below the mandatory 75% cutoff.',
              'targetRole': 'parent',
              'senderRole': 'admin',
              'senderName': 'HITAM Administration',
              'type': 'attendance',
              'priority': 'urgent',
              'targetScreen': 'attendance',
              'userId': report.rollNo,
            }),
          ).timeout(const Duration(seconds: 4));
          notifyInboxChanged();
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('Error in checkShortageWarning: $e');
    }
  }

  /// Checks real-time fee dues and pushes an urgent notification if unpaid.
  /// If fees are fully paid and no due, no notification is pushed.
  Future<void> checkAndNotifyFees(String rollNo, {bool force = false}) async {
    if (_isAppInForeground || rollNo.isEmpty) return;
    try {
      final scraper = HitamScraperService();
      StudentFeeReport? feeReport = scraper.latestFeeReport;
      if (feeReport == null) {
        try {
          feeReport = await scraper.fetchStudentFees(rollNo);
        } catch (_) {}
      }

      if (feeReport == null) return;

      // If fees are paid and no due, do NOT push notification
      if (feeReport.totalDue <= 0) {
        debugPrint('NotificationService: Fees are fully paid (Due: ₹${feeReport.totalDue}). No notification required.');
        return;
      }

      final prefs = await SharedPreferences.getInstance();
      final lastFeeNotifKey = 'last_fee_notif_time_$rollNo';
      final lastFeeDueKey = 'last_fee_notif_due_$rollNo';

      final lastNotifMs = prefs.getInt(lastFeeNotifKey) ?? 0;
      final lastDue = prefs.getDouble(lastFeeDueKey) ?? -1.0;
      final nowMs = DateTime.now().millisecondsSinceEpoch;

      // Throttle rapid duplicates within 15 seconds
      if (nowMs - lastNotifMs < 15 * 1000) {
        return;
      }

      final bool shouldNotify = force ||
          (feeReport.totalDue != lastDue) ||
          (nowMs - lastNotifMs > 3 * 3600 * 1000);

      if (shouldNotify) {
        await prefs.setInt(lastFeeNotifKey, nowMs);
        await prefs.setDouble(lastFeeDueKey, feeReport.totalDue);

        final int notifId = stableNotificationId('fees_$rollNo');
        final dueStr = feeReport.totalDue.toStringAsFixed(0);

        final unpaidItems = feeReport.items.where((i) => i.due > 0).toList();
        final detailStr = unpaidItems.isNotEmpty
            ? unpaidItems.map((i) => '${i.feeName}: ₹${i.due.toStringAsFixed(0)}').join(', ')
            : 'Total Due: ₹$dueStr';

        await showNotification(
          id: notifId,
          title: 'Pending College Fees: ₹$dueStr Due',
          body: 'You have unpaid college fees totaling ₹$dueStr ($detailStr).\nPlease complete payment to avoid late registration charges.',
          payload: 'fees',
          type: 'fee',
        );

        try {
          await http.post(
            Uri.parse('${ApiConfig.baseUrl}/api/notifications'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'title': 'Pending College Fees: ₹$dueStr Due',
              'body': 'You have unpaid college fees totaling ₹$dueStr ($detailStr).\nPlease complete payment to avoid registration holds.',
              'targetRole': 'student',
              'senderRole': 'admin',
              'senderName': 'HITAM Accounts Department',
              'type': 'fee',
              'priority': 'urgent',
              'targetScreen': 'fees',
              'userId': rollNo,
            }),
          ).timeout(const Duration(seconds: 4));
          notifyInboxChanged();
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('Error in checkAndNotifyFees: $e');
    }
  }

  static const List<TimeOfDay> _defaultPeriodTimes = [
    TimeOfDay(hour: 9, minute: 15), // Period 1 (09:15 - 10:15 AM)
    TimeOfDay(hour: 10, minute: 15), // Period 2 (10:15 - 11:15 AM)
    TimeOfDay(hour: 11, minute: 15), // Period 3 (11:15 AM - 12:15 PM)
    TimeOfDay(hour: 13, minute: 0), // Period 4 (01:00 - 02:00 PM)
    TimeOfDay(hour: 14, minute: 0), // Period 5 (02:00 - 03:00 PM)
    TimeOfDay(hour: 15, minute: 0), // Period 6 (03:00 - 04:00 PM)
  ];

  /// Extracts period start time, duration, and label from timetable headers
  /// with fallback to standard HITAM period timings.
  ({TimeOfDay start, int durationMinutes, String timingLabel})
      _parsePeriodTiming(List<String> periodHeaders, int periodIndex) {
    final fallback = periodIndex < _defaultPeriodTimes.length
        ? _defaultPeriodTimes[periodIndex]
        : TimeOfDay(hour: (9 + periodIndex).clamp(0, 23), minute: 0);

    int startHour = fallback.hour;
    int startMin = fallback.minute;
    int durationMins = 60;

    if (periodIndex + 1 < periodHeaders.length) {
      final hText = periodHeaders[periodIndex + 1];
      final matches =
          RegExp(r'(\d{1,2})[:.](\d{2})').allMatches(hText).toList();
      if (matches.isNotEmpty) {
        int h1 = int.parse(matches[0].group(1)!);
        final m1 = int.parse(matches[0].group(2)!);
        if (h1 < 8) h1 += 12; // 1:00 PM -> 13:00
        startHour = h1.clamp(0, 23);
        startMin = m1.clamp(0, 59);
        if (matches.length > 1) {
          int h2 = int.parse(matches[1].group(1)!);
          final m2 = int.parse(matches[1].group(2)!);
          if (h2 < 8) h2 += 12;
          durationMins = (h2 * 60 + m2) - (startHour * 60 + startMin);
          if (durationMins <= 0) durationMins = 60;
        }
      }
    }

    final headerLabel = (periodIndex + 1 < periodHeaders.length)
        ? periodHeaders[periodIndex + 1].trim()
        : '';
    final timingLabel = headerLabel.isNotEmpty
        ? headerLabel
        : '${startHour.toString().padLeft(2, '0')}:${startMin.toString().padLeft(2, '0')}';

    return (
      start: TimeOfDay(hour: startHour, minute: startMin),
      durationMinutes: durationMins,
      timingLabel: timingLabel,
    );
  }

  ({String subjectName, String facultyName}) _resolveSubjectAndFaculty(
    StudentTimeTableReport report,
    String code,
  ) {
    final cleanCode = code.trim();
    final upperCode = cleanCode.toUpperCase();
    String subName = '';
    String facName = '';

    for (final alloc in report.allocations) {
      if (alloc.code.trim().toUpperCase() == upperCode) {
        subName = alloc.name.trim();
        facName = alloc.facultyName.trim();
        break;
      }
    }

    if (subName.isEmpty || subName.toUpperCase() == upperCode) {
      final attSubjects =
          HitamScraperService().latestAttendanceReport?.subjects ?? const [];
      for (final s in attSubjects) {
        if (s.subjectCode.trim().toUpperCase() == upperCode &&
            s.subjectName.trim().isNotEmpty) {
          subName = s.subjectName.trim();
          break;
        }
      }
    }

    return (
      subjectName: subName.isNotEmpty ? subName : cleanCode,
      facultyName: facName.isNotEmpty ? facName : 'Department Faculty',
    );
  }

  /// Checks today's timetable period and pushes a reminder with subject and faculty name
  Future<void> checkAndNotifyCurrentPeriod({bool force = false}) async {
    if (_isAppInForeground) return;
    try {
      final scraper = HitamScraperService();
      StudentTimeTableReport? ttReport = scraper.latestTimeTable;
      if (ttReport == null || force || scraper.isTimeTableStale()) {
        try {
          final fresh = await scraper
              .fetchStudentTimeTable()
              .timeout(const Duration(seconds: 10));
          if (fresh != null && fresh.schedules.isNotEmpty) {
            ttReport = fresh;
            unawaited(syncTimetableIfChanged(fresh));
          }
        } catch (_) {}
      }

      if (ttReport == null || ttReport.schedules.isEmpty) return;

      final now = DateTime.now();
      const dayNames = [
        'Monday',
        'Tuesday',
        'Wednesday',
        'Thursday',
        'Friday',
        'Saturday',
        'Sunday',
      ];
      final currentDayName = dayNames[now.weekday - 1];

      // Match either short ('Mon') or full ('Monday') day labels from the scraper
      final matchingDays = ttReport.schedules.where(
        (s) => parseWeekday(s.day) == now.weekday,
      );

      if (matchingDays.isEmpty) {
        // Today is not a scheduled timetable lecture day (e.g. Sunday)
        return;
      }

      final todaySchedule = matchingDays.first;
      if (todaySchedule.subjects.isEmpty) return;

      int targetPeriodIndex = -1;
      String targetSubjectCode = '';
      String targetTiming = '';

      final currentMinutes = now.hour * 60 + now.minute;

      for (int i = 0; i < todaySchedule.subjects.length; i++) {
        final code = todaySchedule.subjects[i].trim();
        final upper = code.toUpperCase();
        if (code.isEmpty ||
            code == '-' ||
            code == '&nbsp;' ||
            upper.contains('LUNCH') ||
            upper == 'BREAK') {
          continue;
        }

        final timing = _parsePeriodTiming(ttReport.periodHeaders, i);
        final periodStartMins = timing.start.hour * 60 + timing.start.minute;
        final periodEndMins = periodStartMins + timing.durationMinutes;

        // Strictly check if current real time falls inside this period window (from 5 mins before start up to end)
        if (currentMinutes >= (periodStartMins - 5) &&
            currentMinutes < periodEndMins) {
          targetPeriodIndex = i;
          targetSubjectCode = code;
          targetTiming = timing.timingLabel;
          break;
        }
      }

      // If no period is currently active in real time (e.g. at night or outside college hours), do NOT push
      if (targetPeriodIndex == -1 || targetSubjectCode.isEmpty) {
        return;
      }

      final resolved = _resolveSubjectAndFaculty(ttReport, targetSubjectCode);
      final periodNum = targetPeriodIndex + 1;
      final faculty = resolved.facultyName;
      final subName = resolved.subjectName;

      final prefs = await SharedPreferences.getInstance();
      final lastPeriodKey = 'last_period_notif_${currentDayName}_$periodNum';
      final lastPeriodMs = prefs.getInt(lastPeriodKey) ?? 0;
      final nowMs = DateTime.now().millisecondsSinceEpoch;

      // Throttle rapid duplicates within 15 seconds
      if (nowMs - lastPeriodMs < 15 * 1000) {
        return;
      }

      final bool shouldNotify = force || (nowMs - lastPeriodMs > 3 * 3600 * 1000);

      if (shouldNotify) {
        await prefs.setInt(lastPeriodKey, nowMs);

        final notifId = stableNotificationId('period_${now.weekday}_$periodNum');

        // Native push notification only — do not persist or store in notifications feed
        await showNotification(
          id: notifId,
          title: 'Period $periodNum ($targetTiming): $subName',
          body: 'Faculty: $faculty\nDay: $currentDayName • Scheduled timetable lecture.',
          payload: 'timetable',
          type: 'timetable',
        );
      }
    } catch (e) {
      debugPrint('Error in checkAndNotifyCurrentPeriod: $e');
    }
  }

  /// Evaluates and triggers real-time student alerts for:
  /// 1. Low attendance (0 - 74.99%)
  /// 2. Pending college fees (if totalDue > 0)
  /// 3. Today's current/upcoming timetable period with faculty name
  Future<void> checkAndNotifyAllStudentAlerts(String rollNo, {bool force = false}) async {
    final effectiveRoll = rollNo.isNotEmpty
        ? rollNo
        : (_activeWatchingRoll.isNotEmpty
            ? _activeWatchingRoll
            : (HitamAuthService().activeUserId ?? ''));
    if (effectiveRoll.isEmpty) return;

    try {
      final scraper = HitamScraperService();

      // 1. Attendance Check (0 - 74.99%)
      StudentAttendanceReport? attReport = scraper.latestAttendanceReport;
      if (attReport == null) {
        try {
          attReport = await scraper.fetchStudentAttendanceReport(effectiveRoll);
        } catch (_) {}
      }
      if (attReport == null) {
        try {
          final prefs = await SharedPreferences.getInstance();
          final cachedPct = prefs.getDouble('hitam_student_percentage');
          final cachedHeld = prefs.getInt('hitam_student_held') ?? 0;
          final cachedAttended = prefs.getInt('hitam_student_attended') ?? 0;
          final cachedBranch = prefs.getString('hitam_student_branch') ?? '';
          final cachedName = prefs.getString('hitam_student_name') ?? '';
          if (cachedHeld > 0 && cachedPct != null) {
            attReport = StudentAttendanceReport(
              rollNo: effectiveRoll,
              studentName: cachedName,
              course: 'B.Tech',
              branch: cachedBranch,
              semester: '',
              totalHeld: cachedHeld,
              totalAttended: cachedAttended,
              overallPercentage: cachedPct,
              subjects: [],
            );
          }
        } catch (_) {}
      }
      if (attReport != null) {
        await checkShortageWarning(attReport, force: force);
      }

      // 2. Fee Check (Unpaid college fees)
      await checkAndNotifyFees(effectiveRoll, force: force);

      // 3. Timetable Period with Faculty Name
      await checkAndNotifyCurrentPeriod(force: force);
    } catch (e) {
      debugPrint('Error in checkAndNotifyAllStudentAlerts: $e');
    }
  }

  /// Immediately evaluates and pushes notifications upon app minimize or being sent to background
  Future<void> pushImmediateMinimizeAlerts() async {
    final now = DateTime.now();
    if (_lastMinimizeSyncAt != null &&
        now.difference(_lastMinimizeSyncAt!) < const Duration(seconds: 60)) {
      return;
    }

    String roll = _activeWatchingRoll.isNotEmpty
        ? _activeWatchingRoll
        : (HitamAuthService().activeUserId ?? '');

    if (roll.isEmpty) {
      try {
        final prefs = await SharedPreferences.getInstance();
        roll = prefs.getString('hitam_user_id') ?? '';
        if (roll.isNotEmpty) {
          _activeWatchingRoll = roll;
        }
      } catch (_) {}
    }

    if (roll.isEmpty) return;

    _lastMinimizeSyncAt = now;
    debugPrint('NotificationService: App minimized -> Triggering alerts evaluation for $roll');

    // 1. Respect cooldowns so brief app switches do not spam duplicate alerts
    await checkAndNotifyAllStudentAlerts(roll, force: false);

    // 2. Ensure upcoming period reminders stay synced if timetable changed
    unawaited(syncTimetableAndReminders(onlyIfChanged: true));
  }

  // ===========================================================================
  // FACULTY ALLOCATION CACHING & RESOLUTION
  // ===========================================================================

  /// Cache faculty allocations mapping for a student
  Future<void> cacheFacultyAllocations(
    String rollNo,
    List<SubjectFacultyAllocation> allocations,
  ) async {
    if (rollNo.isEmpty || allocations.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final Map<String, dynamic> cacheMap = {};
      for (var a in allocations) {
        if (a.code.isNotEmpty) {
          cacheMap[a.code.toLowerCase().trim()] = {
            'code': a.code,
            'name': a.name,
            'faculty': a.facultyName,
          };
        }
        if (a.name.isNotEmpty) {
          cacheMap[a.name.toLowerCase().trim()] = {
            'code': a.code,
            'name': a.name,
            'faculty': a.facultyName,
          };
        }
      }
      await prefs.setString('faculty_allocations_$rollNo', jsonEncode(cacheMap));
      debugPrint('Cached ${allocations.length} faculty allocations for $rollNo');
    } catch (e) {
      debugPrint('Error caching faculty allocations: $e');
    }
  }

  /// Resolves the faculty member assigned to a specific subject code or name
  Future<String> resolveFacultyName(String rollNo, String code, String name) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('faculty_allocations_$rollNo');
      if (raw != null) {
        final Map<String, dynamic> cacheMap = jsonDecode(raw);
        final cKey = code.toLowerCase().trim();
        final nKey = name.toLowerCase().trim();
        if (cacheMap.containsKey(cKey)) {
          final f = cacheMap[cKey]['faculty']?.toString();
          if (f != null && f.trim().isNotEmpty) return f.trim();
        }
        if (cacheMap.containsKey(nKey)) {
          final f = cacheMap[nKey]['faculty']?.toString();
          if (f != null && f.trim().isNotEmpty) return f.trim();
        }
      }
    } catch (_) {}

    // Check memory cache from HitamScraperService
    final tt = HitamScraperService().latestTimeTable;
    if (tt != null && tt.allocations.isNotEmpty) {
      for (var a in tt.allocations) {
        if (a.code.toLowerCase().trim() == code.toLowerCase().trim() ||
            a.name.toLowerCase().trim() == name.toLowerCase().trim()) {
          if (a.facultyName.trim().isNotEmpty) return a.facultyName.trim();
        }
      }
    }

    return 'Subject Faculty';
  }

  // ===========================================================================
  // DAILY ATTENDANCE BASELINE & EVENING SUMMARY ENGINE
  // ===========================================================================

  /// Get or record today's morning baseline for attendance
  /// (used to compute classes conducted today, attended today, missed today)
  Future<Map<String, int>> getOrSetTodayBaseline(
    String rollNo,
    int currentTotalHeld,
    int currentTotalAttended,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final now = DateTime.now();
    final dateKey = '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    final baselineKey = 'day_baseline_${rollNo}_$dateKey';

    final raw = prefs.getString(baselineKey);
    if (raw != null) {
      try {
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        return {
          'held': (decoded['held'] as num?)?.toInt() ?? currentTotalHeld,
          'attended': (decoded['attended'] as num?)?.toInt() ?? currentTotalAttended,
        };
      } catch (_) {}
    }

    // First snapshot recorded today: establish morning baseline
    final baseline = {
      'held': currentTotalHeld,
      'attended': currentTotalAttended,
    };
    await prefs.setString(baselineKey, jsonEncode(baseline));
    return baseline;
  }

  /// Checks and pushes the daily evening attendance summary.
  /// Shows total classes conducted today, attended today, missed today,
  /// and overall attendance percentage.
  Future<void> checkAndPushEveningSummary(
    StudentAttendanceReport report, {
    bool force = false,
  }) async {
    if (_isAppInForeground) return;
    final rollNo = report.rollNo.isNotEmpty
        ? report.rollNo
        : (HitamAuthService().activeUserId ?? 'student');
    if (rollNo.isEmpty) return;

    final now = DateTime.now();
    final dateKey = '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    final sentKey = 'evening_summary_sent_${rollNo}_$dateKey';

    final prefs = await SharedPreferences.getInstance();
    final alreadySent = prefs.getBool(sentKey) ?? false;
    if (!force && alreadySent) return;

    // Evening delivery window: 4:00 PM to 10:00 PM (16:00 to 22:00)
    if (!force && (now.hour < 16 || now.hour >= 22)) return;

    final baseline = await getOrSetTodayBaseline(
      rollNo,
      report.totalHeld,
      report.totalAttended,
    );

    final baselineHeld = baseline['held'] ?? report.totalHeld;
    final baselineAttended = baseline['attended'] ?? report.totalAttended;

    int conductedToday = report.totalHeld - baselineHeld;
    int attendedToday = report.totalAttended - baselineAttended;
    if (conductedToday < 0) conductedToday = 0;
    if (attendedToday < 0) attendedToday = 0;
    int missedToday = conductedToday - attendedToday;
    if (missedToday < 0) missedToday = 0;

    final int notifId =
        stableNotificationId('evening_summary_${rollNo}_$dateKey');

    String title;
    String body;

    if (conductedToday > 0) {
      title = 'Daily Attendance Summary: $attendedToday/$conductedToday Attended';
      body = 'Classes Today: $conductedToday conducted • $attendedToday attended • $missedToday missed.\n'
          'Overall Attendance: ${report.totalAttended}/${report.totalHeld} (${report.overallPercentage.toStringAsFixed(1)}%) • ${report.academicStatus}';
    } else {
      title = 'Evening Attendance Summary: ${report.overallPercentage.toStringAsFixed(1)}%';
      body = 'No additional lectures conducted today.\n'
          'Overall Attendance: ${report.totalAttended}/${report.totalHeld} (${report.overallPercentage.toStringAsFixed(1)}%) • ${report.academicStatus}';
    }

    await showNotification(
      id: notifId,
      title: title,
      body: body,
      payload: 'attendance',
      type: 'summary',
    );

    await prefs.setBool(sentKey, true);
    debugPrint(
        'Daily evening attendance summary delivered for $rollNo: $attendedToday/$conductedToday attended.');
  }

  /// Background helper for WorkManager to check evening summary
  Future<void> checkEveningSummaryNow() async {
    final now = DateTime.now();
    if (now.hour < 16 || now.hour >= 22) return;

    String roll = _activeWatchingRoll.isNotEmpty
        ? _activeWatchingRoll
        : (HitamAuthService().activeUserId ?? '');
    if (roll.isEmpty) {
      try {
        final prefs = await SharedPreferences.getInstance();
        roll = prefs.getString('hitam_user_id') ?? '';
      } catch (_) {}
    }
    if (roll.isEmpty) return;

    try {
      await HitamAuthService().ensureAuthenticated();
      final scraper = HitamScraperService();
      final report = await scraper.fetchStudentAttendanceReport(roll);
      if (report != null && report.subjects.isNotEmpty) {
        await checkAndPushEveningSummary(report);
      }
    } catch (_) {}
  }

  /// Simulate an Evening Attendance Summary Notification
  Future<void> simulateEveningAttendanceSummary({
    int conducted = 6,
    int attended = 5,
    double overall = 84.5,
  }) async {
    final missed = conducted - attended;
    await showNotification(
      id: DateTime.now().millisecondsSinceEpoch.remainder(100000),
      title: 'Daily Attendance Summary: $attended/$conducted Attended',
      body: 'Classes Today: $conducted conducted • $attended attended • $missed missed.\n'
          'Overall Attendance: 142/168 (${overall.toStringAsFixed(1)}%) • GOOD STANDING',
      payload: 'attendance',
      type: 'summary',
    );
  }

  // ===========================================================================
  // TIMETABLE PERIOD & CLASS NOTIFICATIONS ENGINE
  // ===========================================================================

  /// Schedules repeating exact alarms for all timetable periods in the week.
  /// Works even when the app is completely closed or killed!
  Future<void> scheduleTimetablePeriodReminders(
    StudentTimeTableReport report, {
    String? rollNo,
  }) async {
    if (kIsWeb) return;
    if (report.schedules.isEmpty) return;

    final studentId = rollNo ?? HitamAuthService().activeUserId ?? 'student';

    // Cache faculty allocations
    if (report.allocations.isNotEmpty) {
      await cacheFacultyAllocations(studentId, report.allocations);
    }

    // Cancel previously scheduled timetable & summary alarms (including legacy IDs
    // from older app builds or previous 6-month semesters) before re-registering.
    try {
      final pending = await _localNotifications.pendingNotificationRequests();
      for (final req in pending) {
        if (req.payload == 'timetable' || req.id == 88888) {
          try {
            await _localNotifications.cancel(id: req.id);
          } catch (_) {}
        }
      }
    } catch (_) {}

    SharedPreferences? prefs;
    try {
      prefs = await SharedPreferences.getInstance();
      final oldIds = prefs.getStringList(_scheduledTimetableIdsKey) ?? <String>[];
      for (final rawId in oldIds) {
        final parsed = int.tryParse(rawId);
        if (parsed != null) {
          try {
            await _localNotifications.cancel(id: parsed);
          } catch (_) {}
        }
      }

      // Reset stale period cooldowns whenever the timetable changes across semesters
      final sigKey = '$_timetableSignaturePrefix$studentId';
      final newSig = computeTimetableSignature(report);
      if (prefs.getString(sigKey) != newSig) {
        final periodKeys = prefs
            .getKeys()
            .where((k) => k.startsWith('last_period_notif_'))
            .toList();
        for (final k in periodKeys) {
          await prefs.remove(k);
        }
        await prefs.setString(sigKey, newSig);
      }
    } catch (_) {}

    // Determine Android schedule mode safely (Android 13/14/15+ exact alarm gate)
    AndroidScheduleMode androidMode = AndroidScheduleMode.exactAllowWhileIdle;
    if (defaultTargetPlatform == TargetPlatform.android) {
      try {
        final androidImpl = _localNotifications.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
        final bool? canExact = await androidImpl?.canScheduleExactNotifications();
        if (canExact == false) {
          androidMode = AndroidScheduleMode.inexactAllowWhileIdle;
        }
      } catch (_) {
        androidMode = AndroidScheduleMode.inexactAllowWhileIdle;
      }
    }

    int scheduledCount = 0;
    final List<String> newScheduledIds = <String>[];

    for (var daySchedule in report.schedules) {
      final targetWeekday = parseWeekday(daySchedule.day);
      if (targetWeekday == null || targetWeekday == DateTime.sunday) continue;

      for (int i = 0; i < daySchedule.subjects.length; i++) {
        final code = daySchedule.subjects[i].trim();
        final upperCode = code.toUpperCase();
        if (code.isEmpty ||
            code == '-' ||
            code == '&nbsp;' ||
            upperCode.contains('LUNCH') ||
            upperCode == 'BREAK') {
          continue;
        }

        final resolved = _resolveSubjectAndFaculty(report, code);
        final subName = resolved.subjectName;
        final facName = resolved.facultyName;

        final timing = _parsePeriodTiming(report.periodHeaders, i);
        final periodTime = timing.start;
        final timingStr =
            '${periodTime.hour.toString().padLeft(2, '0')}:${periodTime.minute.toString().padLeft(2, '0')}';
        final periodNum = i + 1;
        final notifId =
            stableNotificationId('period_${targetWeekday}_${periodNum}_$code');

        try {
          final now = tz.TZDateTime.now(tz.local);
          var scheduledDate = tz.TZDateTime(
            tz.local,
            now.year,
            now.month,
            now.day,
            periodTime.hour,
            periodTime.minute,
          );

          // Adjust to matching weekday
          while (scheduledDate.weekday != targetWeekday ||
              scheduledDate.isBefore(now)) {
            scheduledDate = scheduledDate.add(const Duration(days: 1));
          }

          const details = NotificationDetails(
            android: AndroidNotificationDetails(
              timetableChannelId,
              timetableChannelName,
              channelDescription: timetableChannelDescription,
              importance: Importance.max,
              priority: Priority.high,
              enableVibration: true,
              playSound: true,
              category: AndroidNotificationCategory.reminder,
            ),
            iOS: DarwinNotificationDetails(
              presentAlert: true,
              presentSound: true,
            ),
            macOS: DarwinNotificationDetails(
              presentAlert: true,
              presentSound: true,
            ),
          );

          try {
            await _localNotifications.zonedSchedule(
              id: notifId,
              title: 'Period $periodNum: $subName',
              body: 'Faculty: $facName • Time: $timingStr\nYour scheduled class is starting. Tap to open timetable.',
              scheduledDate: scheduledDate,
              notificationDetails: details,
              androidScheduleMode: androidMode,
              matchDateTimeComponents: DateTimeComponents.dayOfWeekAndTime,
              payload: 'timetable',
            );
          } catch (_) {
            if (androidMode == AndroidScheduleMode.exactAllowWhileIdle) {
              androidMode = AndroidScheduleMode.inexactAllowWhileIdle;
              await _localNotifications.zonedSchedule(
                id: notifId,
                title: 'Period $periodNum: $subName',
                body: 'Faculty: $facName • Time: $timingStr\nYour scheduled class is starting. Tap to open timetable.',
                scheduledDate: scheduledDate,
                notificationDetails: details,
                androidScheduleMode: androidMode,
                matchDateTimeComponents: DateTimeComponents.dayOfWeekAndTime,
                payload: 'timetable',
              );
            } else {
              rethrow;
            }
          }
          newScheduledIds.add(notifId.toString());
          scheduledCount++;
        } catch (e) {
          debugPrint('Could not schedule period $periodNum for ${daySchedule.day}: $e');
        }
      }
    }

    // Persist newly scheduled IDs for clean cancellation on logout/refresh
    if (prefs != null) {
      try {
        await prefs.setStringList(_scheduledTimetableIdsKey, newScheduledIds);
      } catch (_) {}
    }

    // Also schedule daily evening summary alarm at 16:45 (4:45 PM)
    try {
      final now = tz.TZDateTime.now(tz.local);
      var eveningTime =
          tz.TZDateTime(tz.local, now.year, now.month, now.day, 16, 45);
      if (eveningTime.isBefore(now)) {
        eveningTime = eveningTime.add(const Duration(days: 1));
      }
      const summaryDetails = NotificationDetails(
        android: AndroidNotificationDetails(
          summaryChannelId,
          summaryChannelName,
          channelDescription: summaryChannelDescription,
          importance: Importance.max,
          priority: Priority.high,
          enableVibration: true,
          playSound: true,
          category: AndroidNotificationCategory.status,
        ),
        iOS: DarwinNotificationDetails(
          presentAlert: true,
          presentSound: true,
        ),
        macOS: DarwinNotificationDetails(
          presentAlert: true,
          presentSound: true,
        ),
      );
      try {
        await _localNotifications.zonedSchedule(
          id: 88888,
          title: 'Daily Attendance Summary',
          body: 'Today\'s lectures are concluded. Tap to see classes attended, missed, and overall percentage.',
          scheduledDate: eveningTime,
          notificationDetails: summaryDetails,
          androidScheduleMode: androidMode,
          matchDateTimeComponents: DateTimeComponents.time,
          payload: 'attendance',
        );
      } catch (_) {
        if (androidMode == AndroidScheduleMode.exactAllowWhileIdle) {
          androidMode = AndroidScheduleMode.inexactAllowWhileIdle;
          await _localNotifications.zonedSchedule(
            id: 88888,
            title: 'Daily Attendance Summary',
            body: 'Today\'s lectures are concluded. Tap to see classes attended, missed, and overall percentage.',
            scheduledDate: eveningTime,
            notificationDetails: summaryDetails,
            androidScheduleMode: androidMode,
            matchDateTimeComponents: DateTimeComponents.time,
            payload: 'attendance',
          );
        } else {
          rethrow;
        }
      }
    } catch (e) {
      debugPrint('Error scheduling evening summary alarm: $e');
    }

    debugPrint(
        'Scheduled $scheduledCount timetable period reminders + evening summary alarm ($androidMode).');
  }

  /// Re-schedules timetable alarms only if the fetched timetable differs from
  /// the last scheduled snapshot (or if legacy alarms haven't been migrated).
  Future<void> syncTimetableIfChanged(
    StudentTimeTableReport report, {
    String? rollNo,
  }) async {
    if (report.schedules.isEmpty) return;
    final studentId = (rollNo != null && rollNo.isNotEmpty)
        ? rollNo
        : (_activeWatchingRoll.isNotEmpty
            ? _activeWatchingRoll
            : (HitamAuthService().activeUserId ?? 'student'));
    try {
      final prefs = await SharedPreferences.getInstance();
      final hasMigratedIds = prefs.containsKey(_scheduledTimetableIdsKey);
      final savedSig = prefs.getString('$_timetableSignaturePrefix$studentId');
      final currentSig = computeTimetableSignature(report);
      if (hasMigratedIds && savedSig == currentSig) {
        return;
      }
    } catch (_) {}
    await scheduleTimetablePeriodReminders(report, rollNo: studentId);
  }

  /// Syncs student timetable from WebPros and registers period alarms.
  Future<void> syncTimetableAndReminders({bool onlyIfChanged = false}) async {
    try {
      await HitamAuthService().ensureAuthenticated();
      final scraper = HitamScraperService();
      final ttReport =
          await scraper.fetchStudentTimeTable() ?? scraper.latestTimeTable;
      if (ttReport != null && ttReport.schedules.isNotEmpty) {
        if (onlyIfChanged) {
          await syncTimetableIfChanged(ttReport);
        } else {
          await scheduleTimetablePeriodReminders(ttReport);
        }
      }
    } catch (e) {
      debugPrint('Error syncing timetable and reminders: $e');
    }
  }

  /// Simulate a period / class reminder notification
  Future<void> simulatePeriodReminder({
    String? periodNum,
    String? subject,
    String? faculty,
    String? timing,
  }) async {
    final pNum = periodNum ?? '2';
    final sub = subject ?? 'Compiler Design';
    final fac = faculty ?? 'Dr. P. Anitha (CSE)';
    final tStr = timing ?? '10:05 AM';

    await showNotification(
      id: DateTime.now().millisecondsSinceEpoch.remainder(100000),
      title: '🔔 Period $pNum ($tStr): $sub',
      body: 'Faculty: $fac\nYour lecture is starting now. Tap to view today\'s timetable.',
      payload: 'timetable',
      type: 'timetable',
    );
  }

  // ===========================================================================
  // ATTENDANCE DIFFING ENGINE WITH FACULTY MAPPING
  // ===========================================================================

  /// Compare fresh attendance report against previously stored local snapshot.
  /// Detects whether student was marked PRESENT or ABSENT in any subject,
  /// resolves faculty member name, and pushes heads-up notifications!
  Future<void> checkAndNotifyAttendance(
    StudentAttendanceReport currentReport, {
    bool forceNotifySummary = false,
    bool suppressOsNotification = false,
  }) async {
    if (currentReport.subjects.isEmpty) return;
    final bool silent = suppressOsNotification || _isAppInForeground;
    final rollNo = currentReport.rollNo.isNotEmpty
        ? currentReport.rollNo
        : (HitamAuthService().activeUserId ?? 'student');

    try {
      final prefs = await SharedPreferences.getInstance();
      final key = 'last_attendance_snapshot_$rollNo';
      final prevRaw = prefs.getString(key);

      // Record / maintain daily morning baseline for evening summary
      await getOrSetTodayBaseline(
        rollNo,
        currentReport.totalHeld,
        currentReport.totalAttended,
      );

      // Build new snapshot map for saving
      final Map<String, dynamic> newSnapshot = {
        'timestamp': DateTime.now().toIso8601String(),
        'overallPercentage': currentReport.overallPercentage,
        'totalHeld': currentReport.totalHeld,
        'totalAttended': currentReport.totalAttended,
        'safeBunks': currentReport.safeBunks,
        'classesNeeded': currentReport.classesNeeded,
        'status': currentReport.academicStatus,
        'subjects': <String, dynamic>{},
      };

      for (var s in currentReport.subjects) {
        (newSnapshot['subjects'] as Map<String, dynamic>)[s.subjectCode] = {
          'name': s.subjectName,
          'held': s.classesHeld,
          'attended': s.classesAttended,
          'percentage': s.percentage,
          'safe_bunks': s.safeBunks,
          'classes_needed': s.classesNeeded,
          'status': s.status,
        };
      }

      if (prevRaw == null) {
        // First time seeing attendance: save snapshot silently when foregrounded
        await prefs.setString(key, jsonEncode(newSnapshot));

        if (!silent) {
          await pushAttendanceSummaryNotification(currentReport);
          if (currentReport.overallPercentage < 75.0) {
            await checkShortageWarning(currentReport, force: true);
          }
        } else {
          notifyInboxChanged();
        }
        return;
      }

      if (silent) {
        await prefs.setString(key, jsonEncode(newSnapshot));
        notifyInboxChanged();
        return;
      }

      // We have previous snapshot - perform diffing!
      final Map<String, dynamic> prev = jsonDecode(prevRaw);
      final Map<String, dynamic> prevSubjects =
          (prev['subjects'] as Map<String, dynamic>?) ?? {};
      final int prevTotalHeld = (prev['totalHeld'] as num?)?.toInt() ?? 0;

      int presentDetected = 0;
      int absentDetected = 0;

      for (var s in currentReport.subjects) {
        final prevSubjectData =
            prevSubjects[s.subjectCode] ?? prevSubjects[s.subjectName];
        if (prevSubjectData != null) {
          final int prevHeld =
              (prevSubjectData['held'] as num?)?.toInt() ?? 0;
          final int prevAttended =
              (prevSubjectData['attended'] as num?)?.toInt() ?? 0;

          final int heldDiff = s.classesHeld - prevHeld;
          final int attendedDiff = s.classesAttended - prevAttended;

          if (heldDiff > 0) {
            // Resolve the faculty member who marked attendance
            final faculty =
                await resolveFacultyName(rollNo, s.subjectCode, s.subjectName);

            if (attendedDiff > 0) {
              // Student was marked PRESENT in this subject
              presentDetected++;
              final int notifId = stableNotificationId(
                  'present_${s.subjectCode}_${s.classesHeld}');
              await showNotification(
                id: notifId,
                title: '🟢 Marked Present: ${s.subjectName}',
                body: 'You were marked PRESENT by $faculty (+$attendedDiff class).\n'
                    'Subject: ${s.classesAttended}/${s.classesHeld} (${s.percentage.toStringAsFixed(1)}%) • Overall: ${currentReport.overallPercentage.toStringAsFixed(1)}%',
                payload: 'attendance',
                type: 'attendance',
              );
            } else {
              // Student was marked ABSENT in this subject
              absentDetected++;
              final int notifId = stableNotificationId(
                  'absent_${s.subjectCode}_${s.classesHeld}');
              await showNotification(
                id: notifId,
                title: '🔴 Marked ABSENT: ${s.subjectName}',
                body: 'You were marked ABSENT by $faculty ($heldDiff missed class).\n'
                    'Subject: ${s.classesAttended}/${s.classesHeld} (${s.percentage.toStringAsFixed(1)}%) • Overall: ${currentReport.overallPercentage.toStringAsFixed(1)}%',
                payload: 'attendance',
                type: 'attendance',
              );
            }
          }
        }
      }

      debugPrint(
          'Attendance check complete for $rollNo: present=$presentDetected, absent=$absentDetected');

      // Check if attendance is below 75%
      if (currentReport.overallPercentage < 75.0) {
        await checkShortageWarning(currentReport);
      }

      // If user explicitly forced a summary notification, or if changes happened and no individual alerts were fired
      if (forceNotifySummary || (presentDetected == 0 && absentDetected == 0 && currentReport.totalHeld > prevTotalHeld)) {
        await pushAttendanceSummaryNotification(currentReport);
      }

      // Update stored snapshot
      await prefs.setString(key, jsonEncode(newSnapshot));
    } catch (e) {
      debugPrint('Error during checkAndNotifyAttendance: $e');
    }
  }

  /// Push an immediate comprehensive attendance status notification to the notification shade.
  Future<void> pushAttendanceSummaryNotification(
    StudentAttendanceReport report,
  ) async {
    final standingAdvice = report.safeBunks > 0
        ? 'Safe Bunks Margin: ${report.safeBunks} classes remaining'
        : (report.classesNeeded > 0
            ? 'Need ${report.classesNeeded} consecutive classes to reach 75%'
            : 'Maintain current attendance');

    final int notifId = stableNotificationId('summary_${report.rollNo}');

    final pctFormatted = formatReportPercentage(report.overallPercentage);

    await showNotification(
      id: notifId,
      title: 'Total Attendance: $pctFormatted% (${report.academicStatus})',
      body: 'Classes Attended: ${report.totalAttended} / ${report.totalHeld} ($pctFormatted%)\n'
          '$standingAdvice across ${report.subjects.length} subjects.\n'
          'Tap to view subject-wise breakdown.',
      payload: 'attendance',
      type: 'attendance',
    );
  }

  /// Starts the continuous real-time pulse monitor
  void startRealtimePulse() {
    _realtimeTimer?.cancel();
    _lastPollTimestamp = DateTime.now().subtract(const Duration(seconds: 15));

    // Poll every 15 seconds for responsive notification arrival without battery drain
    _realtimeTimer = Timer.periodic(const Duration(seconds: 15), (timer) async {
      await _checkRealtimeUpdates();
    });
    debugPrint(
        'NotificationService: Real-time notification pulse active for role: $_currentRole');
  }

  /// Stops real-time pulse
  void stopRealtimePulse() {
    _realtimeTimer?.cancel();
    _realtimeTimer = null;
  }

  Future<void> _checkRealtimeUpdates() async {
    try {
      final uri = Uri.parse(
          '${ApiConfig.baseUrl}/api/notifications/poll?role=$_currentRole&userId=$_currentUserId&since=${_lastPollTimestamp.toIso8601String()}');
      final response = await http.get(uri).timeout(const Duration(seconds: 4));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final List newAlerts = data['newAlerts'] ?? [];

        if (newAlerts.isNotEmpty) {
          for (var alert in newAlerts) {
            final String id = alert['id']?.toString() ?? '';
            final targetRole = (alert['targetRole'] ?? 'all').toString().toLowerCase();
            final bool matchesCurrent = targetRole == 'all' ||
                targetRole == _currentRole ||
                ((targetRole == 'students_parents' || targetRole == 'students_and_parents') &&
                    (_currentRole == 'student' || _currentRole == 'parent'));
            if (!matchesCurrent) continue;

            if (!_presentedNotifIds.contains(id)) {
              _presentedNotifIds.add(id);

              final String title = alert['title']?.toString() ?? 'ERP Alert';
              final String body = alert['body']?.toString() ?? '';
              final String type = alert['type']?.toString() ?? 'general';
              final String screen =
                  alert['targetScreen']?.toString() ?? 'dashboard';

              if (!_isAppInForeground) {
                await showNotification(
                  id: stableNotificationId('remote_$id'),
                  title: title,
                  body: body,
                  payload: screen,
                  type: type,
                );
                debugPrint('Real-time notification presented: $title ($type)');
              }
            }
          }
          notifyInboxChanged();
        }
        if (data['timestamp'] != null) {
          _lastPollTimestamp = DateTime.parse(data['timestamp']);
        }
      }
    } catch (e) {
      // Background pulse fails silently without breaking app execution
    }
  }

  /// Simulate a role-specific scenario update with sound and vibration.
  /// If [delaySeconds] > 0, fires after the delay so user can test by minimizing the app!
  Future<void> simulateRoleNotification({
    required String role,
    required String scenario,
    int delaySeconds = 0,
  }) async {
    String title = '';
    String body = '';
    String type = 'general';
    String screen = 'dashboard';

    final normalizedRole = role.toLowerCase();

    if (normalizedRole == 'student') {
      switch (scenario) {
        case 'attendance_present':
          title = '🟢 Marked Present: Computer Networks';
          body =
              'You were marked PRESENT by Dr. K. Srinivas (CSE) for today\'s lecture (+1 class).\nSubject: 24/28 (85.7%) • Overall Attendance: 84.6% (SAFE)';
          type = 'attendance';
          screen = 'attendance';
          break;
        case 'attendance_absent':
          title = '🔴 Marked ABSENT: Operating Systems';
          body =
              'You were marked ABSENT by Prof. M. Rajesh for today\'s lecture (1 missed lecture).\nSubject: 18/26 (69.2%) • Overall Attendance: 74.2% (WARNING)';
          type = 'attendance';
          screen = 'attendance';
          break;
        case 'attendance_summary':
        case 'evening_summary':
          title = 'Daily Attendance Summary: 5/6 Classes Attended';
          body =
              'Classes Today: 6 conducted • 5 attended • 1 missed.\nOverall Attendance: 142/168 (84.5%) • GOOD STANDING';
          type = 'summary';
          screen = 'attendance';
          break;
        case 'period_reminder':
        case 'period':
          title = '🔔 Period 2 (10:05 AM): Compiler Design';
          body =
              'Faculty: Dr. P. Anitha (CSE) • Room: LH-204\nNext lecture starting soon. Tap to view today\'s timetable.';
          type = 'timetable';
          screen = 'timetable';
          break;
        case 'attendance':
          title = 'Total Attendance: 84.6% (GOOD STANDING)';
          body =
              'Classes Attended: 142/168 (84.6%)\nSafe Bunks Margin: 12 classes remaining across 8 subjects.';
          type = 'attendance';
          screen = 'attendance';
          break;
        case 'fee':
          title = 'Tuition Fee Due Reminder';
          body =
              'Second installment of ₹25,000 is due by 30th September without late fee.';
          type = 'fee';
          screen = 'fees';
          break;
        case 'assignment':
          title = 'Assignment Due in 24 Hours';
          body =
              'Perceptron Implementation in Neural Networks is due tomorrow at 11:59 PM.';
          type = 'assignment';
          screen = 'assignments';
          break;
        case 'exam':
        default:
          title = 'Semester 6 Hall Tickets Released';
          body =
              'Odd semester mid-term examination timetable is published. Check your room allocation.';
          type = 'exam';
          screen = 'exams';
          break;
      }
    } else if (normalizedRole == 'parent') {
      switch (scenario) {
        case 'attendance':
          title = 'Ward Attendance: Present in All Lectures';
          body =
              'Your ward was marked Present for all scheduled classes today. Overall: 85%.';
          type = 'attendance';
          screen = 'attendance';
          break;
        case 'fee':
          title = 'Fee Invoice Reminder: ₹25,000 Pending';
          body =
              'Tuition installment of ₹25,000 for academic year 2025-2026 is due on 30th September.';
          type = 'fee';
          screen = 'fees';
          break;
        case 'ptm':
          title = 'Parent-Teacher Meeting (PTM) Scheduled';
          body =
              'PTM session is scheduled for Saturday 20th September at 10:00 AM in the CSE Block.';
          type = 'announcement';
          screen = 'announcements';
          break;
        case 'progress':
        default:
          title = 'Mid-Term Academic Progress: 8.65 SGPA';
          body =
              'Your ward secured 8.65 SGPA with grade A+ in Data Structures in Semester 6.';
          type = 'academic';
          screen = 'academic';
          break;
      }
    } else if (normalizedRole == 'faculty') {
      switch (scenario) {
        case 'submissions':
          title = '35 New Student Submissions';
          body =
              '35 students submitted "Perceptron Implementation" for Neural Networks awaiting evaluation.';
          type = 'assignment';
          screen = 'assignments';
          break;
        case 'attendance':
          title = 'Attendance Submission Reminder';
          body =
              'Please lock Section-A attendance roster for Computer Networks before 4:30 PM today.';
          type = 'attendance';
          screen = 'attendance';
          break;
        case 'leave':
          title = 'Student Medical Leave Request';
          body =
              'A student submitted a medical leave application for 3 days awaiting review.';
          type = 'system';
          screen = 'dashboard';
          break;
        case 'meeting':
        default:
          title = 'Department Council Meeting';
          body =
              'Board of Studies curriculum revision meeting tomorrow at 3:00 PM in Conference Hall A.';
          type = 'announcement';
          screen = 'announcements';
          break;
      }
    } else {
      // Administrator
      switch (scenario) {
        case 'finance':
          title = 'Daily Fee Collection Milestone';
          body =
              '₹4,85,000 collected today across semester fee installments. 82% collection achieved.';
          type = 'fee';
          screen = 'fees';
          break;
        case 'staff':
          title = 'Faculty Leave Queue Pending';
          body =
              '2 faculty leave applications from CSE department are pending administrative review.';
          type = 'system';
          screen = 'dashboard';
          break;
        case 'security':
          title = 'Biometric Campus Gate Sync Complete';
          body =
              'All 6 campus turnstile gate scanners synced with the central cloud ERP.';
          type = 'system';
          screen = 'dashboard';
          break;
        case 'broadcast':
        default:
          title = 'Administrative Notice Ready for Dispatch';
          body =
              'Annual National Technical Symposium circular is drafted and ready for campus release.';
          type = 'announcement';
          screen = 'announcements';
          break;
      }
    }

    if (delaySeconds > 0) {
      await triggerBackgroundSimulation(
        title: title,
        body: body,
        delaySeconds: delaySeconds,
        payload: screen,
        type: type,
      );
    } else {
      await showNotification(
        id: DateTime.now().millisecondsSinceEpoch.remainder(100000),
        title: title,
        body: body,
        payload: screen,
        type: type,
      );
    }
  }

  /// Send a real-time broadcast notification from Admin/Faculty to any role
  Future<bool> sendRealtimeNotification({
    required String title,
    required String body,
    required String targetRole,
    String type = 'announcement',
    String priority = 'high',
    String targetScreen = 'announcements',
    String? userId,
    String? senderRole,
    String? senderName,
  }) async {
    try {
      final sRole = senderRole ?? (_currentRole == 'admin' ? 'admin' : 'faculty');
      final sName = senderName ??
          (sRole == 'admin'
              ? 'HITAM Administration'
              : 'Dr. Ramesh Kumar (Faculty)');

      final response = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/notifications'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'title': title,
          'body': body,
          'targetRole': targetRole.toLowerCase(),
          'senderRole': sRole,
          'senderName': sName,
          'type': type,
          'priority': priority,
          'targetScreen': targetScreen,
          'userId': userId,
        }),
      );

      if (response.statusCode == 200 || response.statusCode == 201) {
        // Also show local notification immediately if targeting current role or all
        final normTarget = targetRole.toLowerCase();
        final bool shouldNotifyCurrent = normTarget == 'all' ||
            normTarget == _currentRole ||
            (normTarget.contains('student') && _currentRole == 'student') ||
            (normTarget.contains('parent') && _currentRole == 'parent') ||
            (normTarget.contains('faculty') && _currentRole == 'faculty') ||
            (normTarget.contains('admin') && _currentRole == 'admin');

        if (shouldNotifyCurrent) {
          await showNotification(
            id: DateTime.now().millisecondsSinceEpoch.remainder(100000),
            title: title,
            body: body,
            payload: targetScreen,
            type: type,
          );
        }
        return true;
      }
    } catch (e) {
      debugPrint('Failed to send real-time notification: $e');
    }
    return false;
  }

  /// Register device token with backend API including role and email
  Future<void> registerDeviceToken({
    required String userId,
    required String token,
    String? role,
    String? email,
  }) async {
    try {
      final String platform = kIsWeb
          ? 'web'
          : defaultTargetPlatform == TargetPlatform.iOS
              ? 'ios'
              : defaultTargetPlatform == TargetPlatform.macOS
                  ? 'macos'
                  : 'android';

      await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/notifications/register-token'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'userId': userId,
          'role': (role ?? _currentRole).toLowerCase(),
          'email': email ?? _currentEmail,
          'token': token,
          'platform': platform,
        }),
      );
      debugPrint('Device token registered with backend for role: $role.');
    } catch (e) {
      debugPrint('Failed to register device token: $e');
    }
  }

  void dispose() {
    stopAttendanceWatcher();
    stopRealtimePulse();
    _payloadStreamController.close();
    _attendanceUpdateController.close();
    _notificationsChangedController.close();
  }
}
