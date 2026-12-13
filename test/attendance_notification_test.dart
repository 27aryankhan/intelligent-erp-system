import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:intelligent_erp/services/hitam_scraper_service.dart';
import 'package:intelligent_erp/services/notification_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    NotificationService().setAppForeground(false);
  });

  group('Attendance Notification Engine Tests', () {
    test('First attendance check saves local snapshot without error', () async {
      final notifService = NotificationService();
      final report = StudentAttendanceReport(
        rollNo: '22KD1A0501',
        studentName: 'Test Student',
        course: 'B.Tech',
        branch: 'CSE',
        semester: 'Semester 6',
        totalHeld: 100,
        totalAttended: 85,
        overallPercentage: 85.0,
        subjects: [
          SubjectAttendance(
            subjectCode: '22CS601',
            subjectName: 'Computer Networks',
            classesHeld: 25,
            classesAttended: 22,
            percentage: 88.0,
          ),
        ],
      );

      await notifService.checkAndNotifyAttendance(report);

      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('last_attendance_snapshot_22KD1A0501');
      expect(raw, isNotNull);

      final data = jsonDecode(raw!);
      expect(data['overallPercentage'], 85.0);
      expect(data['totalHeld'], 100);
      expect(data['subjects']['22CS601']['held'], 25);
      expect(data['subjects']['22CS601']['attended'], 22);
    });

    test('Detects when student is marked PRESENT (+1 attended, +1 held)', () async {
      final notifService = NotificationService();
      final prefs = await SharedPreferences.getInstance();

      // Pre-seed snapshot
      final initialSnapshot = {
        'timestamp': DateTime.now().toIso8601String(),
        'overallPercentage': 80.0,
        'totalHeld': 50,
        'totalAttended': 40,
        'subjects': {
          '22CS601': {
            'name': 'Computer Networks',
            'held': 20,
            'attended': 16,
            'percentage': 80.0,
          }
        }
      };
      await prefs.setString(
          'last_attendance_snapshot_22KD1A0502', jsonEncode(initialSnapshot));

      // Updated report with +1 attended, +1 held (Marked PRESENT)
      final updatedReport = StudentAttendanceReport(
        rollNo: '22KD1A0502',
        studentName: 'Student Present',
        course: 'B.Tech',
        branch: 'CSE',
        semester: 'Semester 6',
        totalHeld: 51,
        totalAttended: 41,
        overallPercentage: 80.4,
        subjects: [
          SubjectAttendance(
            subjectCode: '22CS601',
            subjectName: 'Computer Networks',
            classesHeld: 21,
            classesAttended: 17,
            percentage: 81.0,
          ),
        ],
      );

      await notifService.checkAndNotifyAttendance(updatedReport);

      final updatedRaw =
          prefs.getString('last_attendance_snapshot_22KD1A0502');
      final updatedData = jsonDecode(updatedRaw!);
      expect(updatedData['subjects']['22CS601']['held'], 21);
      expect(updatedData['subjects']['22CS601']['attended'], 17);
    });

    test('Detects when student is marked ABSENT (0 attended, +1 held)', () async {
      final notifService = NotificationService();
      final prefs = await SharedPreferences.getInstance();

      // Pre-seed snapshot
      final initialSnapshot = {
        'timestamp': DateTime.now().toIso8601String(),
        'overallPercentage': 76.0,
        'totalHeld': 50,
        'totalAttended': 38,
        'subjects': {
          '22CS602': {
            'name': 'Operating Systems',
            'held': 25,
            'attended': 20,
            'percentage': 80.0,
          }
        }
      };
      await prefs.setString(
          'last_attendance_snapshot_22KD1A0503', jsonEncode(initialSnapshot));

      // Updated report with 0 attended, +1 held (Marked ABSENT)
      final updatedReport = StudentAttendanceReport(
        rollNo: '22KD1A0503',
        studentName: 'Student Absent',
        course: 'B.Tech',
        branch: 'CSE',
        semester: 'Semester 6',
        totalHeld: 51,
        totalAttended: 38,
        overallPercentage: 74.5,
        subjects: [
          SubjectAttendance(
            subjectCode: '22CS602',
            subjectName: 'Operating Systems',
            classesHeld: 26,
            classesAttended: 20,
            percentage: 76.9,
          ),
        ],
      );

      await notifService.checkAndNotifyAttendance(updatedReport);

      final updatedRaw =
          prefs.getString('last_attendance_snapshot_22KD1A0503');
      final updatedData = jsonDecode(updatedRaw!);
      expect(updatedData['subjects']['22CS602']['held'], 26);
      expect(updatedData['subjects']['22CS602']['attended'], 20);
      expect(updatedData['overallPercentage'], 74.5);
    });

    test('Automatically triggers shortage alert and records when attendance is below 75%', () async {
      final notifService = NotificationService();
      final reportBelow75 = StudentAttendanceReport(
        rollNo: '22KD1A0504',
        studentName: 'Shortage Student',
        course: 'B.Tech',
        branch: 'CSE',
        semester: 'Semester 6',
        totalHeld: 100,
        totalAttended: 70,
        overallPercentage: 70.0,
        subjects: [
          SubjectAttendance(
            subjectCode: '22CS603',
            subjectName: 'Compiler Design',
            classesHeld: 50,
            classesAttended: 35,
            percentage: 70.0,
          ),
        ],
      );

      await notifService.checkShortageWarning(reportBelow75, force: true);

      final prefs = await SharedPreferences.getInstance();
      final lastNotifMs = prefs.getInt('last_shortage_notif_time_22KD1A0504');
      final lastHeld = prefs.getInt('last_shortage_held_22KD1A0504');

      expect(lastNotifMs, isNotNull);
      expect(lastNotifMs, greaterThan(0));
      expect(lastHeld, equals(100));
    });

    test('Caches faculty allocations and resolves faculty member by subject', () async {
      final notifService = NotificationService();
      final allocations = [
        SubjectFacultyAllocation(
          code: '22CS601',
          name: 'Computer Networks',
          facultyName: 'Dr. K. Srinivas',
        ),
        SubjectFacultyAllocation(
          code: '22CS602',
          name: 'Operating Systems',
          facultyName: 'Prof. M. Rajesh',
        ),
      ];

      await notifService.cacheFacultyAllocations('22KD1A0505', allocations);

      final faculty1 = await notifService.resolveFacultyName(
          '22KD1A0505', '22CS601', 'Computer Networks');
      final faculty2 = await notifService.resolveFacultyName(
          '22KD1A0505', '22CS602', 'Operating Systems');
      final facultyUnknown = await notifService.resolveFacultyName(
          '22KD1A0505', 'UNKNOWN', 'Unknown Course');

      expect(faculty1, equals('Dr. K. Srinivas'));
      expect(faculty2, equals('Prof. M. Rajesh'));
      expect(facultyUnknown, equals('Subject Faculty'));
    });

    test('Establishes daily baseline and calculates evening attendance summary metrics', () async {
      final notifService = NotificationService();
      final prefs = await SharedPreferences.getInstance();
      final now = DateTime.now();
      final dateKey =
          '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

      // Morning baseline: 100 held, 80 attended
      final morningBaseline = {'held': 100, 'attended': 80};
      await prefs.setString(
          'day_baseline_22KD1A0506_$dateKey', jsonEncode(morningBaseline));

      // Evening report: 104 held (+4 classes conducted today), 83 attended (+3 attended, 1 missed)
      final eveningReport = StudentAttendanceReport(
        rollNo: '22KD1A0506',
        studentName: 'Evening Student',
        course: 'B.Tech',
        branch: 'CSE',
        semester: 'Semester 6',
        totalHeld: 104,
        totalAttended: 83,
        overallPercentage: 79.8,
        subjects: [
          SubjectAttendance(
            subjectCode: '22CS601',
            subjectName: 'Computer Networks',
            classesHeld: 29,
            classesAttended: 25,
            percentage: 86.2,
          ),
        ],
      );

      await notifService.checkAndPushEveningSummary(eveningReport, force: true);

      final sentFlag =
          prefs.getBool('evening_summary_sent_22KD1A0506_$dateKey');
      expect(sentFlag, isTrue);
    });

    test('Schedules timetable period reminders without error', () async {
      final notifService = NotificationService();
      final timetable = StudentTimeTableReport(
        periodHeaders: [
          'Day of week',
          'I (09:15-10:05)',
          'II (10:05-10:55)',
          'III (11:05-11:55)',
        ],
        schedules: [
          DaySchedule(
            day: 'Mon',
            subjects: ['22CS601', '22CS602', '-'],
          ),
        ],
        allocations: [
          SubjectFacultyAllocation(
            code: '22CS601',
            name: 'Computer Networks',
            facultyName: 'Dr. K. Srinivas',
          ),
          SubjectFacultyAllocation(
            code: '22CS602',
            name: 'Operating Systems',
            facultyName: 'Prof. M. Rajesh',
          ),
        ],
      );

      await notifService.scheduleTimetablePeriodReminders(
        timetable,
        rollNo: '22KD1A0507',
      );

      // Verify faculty was cached from timetable allocations
      final fac = await notifService.resolveFacultyName(
          '22KD1A0507', '22CS601', 'Computer Networks');
      expect(fac, equals('Dr. K. Srinivas'));
    });

    test('stableNotificationId is deterministic and within valid positive range', () {
      final id1 = NotificationService.stableNotificationId('shortage_22KD1A0501');
      final id2 = NotificationService.stableNotificationId('shortage_22KD1A0501');
      final id3 = NotificationService.stableNotificationId('fees_22KD1A0501');

      expect(id1, equals(id2));
      expect(id1, isNot(equals(id3)));
      expect(id1, greaterThanOrEqualTo(100000));
      expect(id1, lessThan(1000000));
    });

    test('parseWeekday matches short and full weekday formats', () {
      expect(NotificationService.parseWeekday('Mon'), DateTime.monday);
      expect(NotificationService.parseWeekday('Monday'), DateTime.monday);
      expect(NotificationService.parseWeekday('  tue '), DateTime.tuesday);
      expect(NotificationService.parseWeekday('Wednesday'), DateTime.wednesday);
      expect(NotificationService.parseWeekday('Thu'), DateTime.thursday);
      expect(NotificationService.parseWeekday('Fri'), DateTime.friday);
      expect(NotificationService.parseWeekday('Sat'), DateTime.saturday);
      expect(NotificationService.parseWeekday('Sunday'), DateTime.sunday);
      expect(NotificationService.parseWeekday(''), isNull);
      expect(NotificationService.parseWeekday('Invalid'), isNull);
    });

    test('markLocalAlertRead persists unique IDs and emits inbox change event', () async {
      final notifService = NotificationService();
      int changeEvents = 0;
      final sub = notifService.onNotificationsChanged.listen((_) {
        changeEvents++;
      });

      await notifService.markLocalAlertRead('notif_shortage_22KD1A0501');
      await notifService.markLocalAlertRead('notif_shortage_22KD1A0501');
      await notifService.markLocalAlertRead('notif_fee_due_22KD1A0501_25000');
      await Future<void>.delayed(Duration.zero);

      final ids = await notifService.getReadLocalAlertIds();
      expect(ids, containsAll([
        'notif_shortage_22KD1A0501',
        'notif_fee_due_22KD1A0501_25000',
      ]));
      expect(ids.length, equals(2));
      expect(changeEvents, greaterThanOrEqualTo(2));

      await sub.cancel();
    });

    test('checkAndNotifyCurrentPeriod matches short weekday schedule headers', () async {
      final notifService = NotificationService();
      final scraper = HitamScraperService();
      final now = DateTime.now();
      const shortDays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
      const fullDays = [
        'Monday',
        'Tuesday',
        'Wednesday',
        'Thursday',
        'Friday',
        'Saturday',
        'Sunday',
      ];
      final shortDay = shortDays[now.weekday - 1];
      final fullDay = fullDays[now.weekday - 1];
      final startHourStr = now.hour.toString().padLeft(2, '0');
      final endHourStr = ((now.hour + 1) % 24).toString().padLeft(2, '0');

      scraper.latestTimeTable = StudentTimeTableReport(
        periodHeaders: [
          'Day',
          'I ($startHourStr:00-$endHourStr:00)',
        ],
        schedules: [
          DaySchedule(day: shortDay, subjects: ['22CS601']),
        ],
        allocations: [
          SubjectFacultyAllocation(
            code: '22CS601',
            name: 'Computer Networks',
            facultyName: 'Dr. K. Srinivas',
          ),
        ],
      );

      await notifService.checkAndNotifyCurrentPeriod(force: true);

      final prefs = await SharedPreferences.getInstance();
      final recorded = prefs.getInt('last_period_notif_${fullDay}_1');
      if (now.hour >= 8) {
        expect(recorded, isNotNull);
      } else {
        // Overnight hours (< 08:00) map ambiguous 1-7 timestamps to PM class hours
        expect(recorded, isNull);
      }
      scraper.clearCache();
    });

    test('parseTimeTableHtml selects latest block and ignores wrapper tables when multiple semesters exist', () {
      const multiTableHtml = '''
      <table><tr><td>
        <table>
          <tr class="reportHeading2WithBackground"><td>Day of week</td><td>Period 1 (09:15-10:15)</td></tr>
          <tr><td>Mon</td><td>OLD101</td></tr>
          <tr><td>Tue</td><td>OLD102</td></tr>
        </table>
        <table>
          <tr class="reportHeading2WithBackground"><td>Subject Code</td><td>Subject Name</td><td>Name of Faculty</td></tr>
          <tr><td>OLD101</td><td>Old Legacy Course</td><td>Dr. Old</td></tr>
        </table>
        <table>
          <tr class="reportHeading2WithBackground"><td>Day of week</td><td>Period 1 (09:00-09:50)</td></tr>
          <tr><td>Mon</td><td>NEW601</td></tr>
          <tr><td>Tue</td><td>NEW602</td></tr>
        </table>
        <table>
          <tr class="reportHeading2WithBackground"><td>Subject Code</td><td>Subject Name</td><td>Name of Faculty</td></tr>
          <tr><td>NEW601</td><td>Deep Learning</td><td>Prof. New Faculty</td></tr>
        </table>
      </td></tr></table>
      ''';

      final report = HitamScraperService.parseTimeTableHtml(multiTableHtml);
      expect(report, isNotNull);
      expect(report!.schedules.length, equals(2));
      expect(report.schedules.first.subjects.first, equals('NEW601'));
      expect(report.periodHeaders[1], contains('09:00-09:50'));
      expect(report.allocations.length, equals(1));
      expect(report.allocations.first.code, equals('NEW601'));
      expect(report.allocations.first.facultyName, equals('Prof. New Faculty'));
    });

    test('parseTimeTableHtml prefers block matching active attendance subjects regardless of HTML order', () {
      const htmlWithCurrentFirst = '''
      <table>
        <tr class="reportHeading2WithBackground"><td>Day of week</td><td>Period 1 (09:15-10:15)</td></tr>
        <tr><td>Mon</td><td>CN</td></tr>
      </table>
      <table>
        <tr class="reportHeading2WithBackground"><td>Subject Code</td><td>Subject Name</td><td>Name of Faculty</td></tr>
        <tr><td>CN</td><td>Computer Networks</td><td>Prof. Active</td></tr>
      </table>
      <table>
        <tr class="reportHeading2WithBackground"><td>Day of week</td><td>Period 1 (09:15-10:15)</td></tr>
        <tr><td>Mon</td><td>OS</td></tr>
      </table>
      <table>
        <tr class="reportHeading2WithBackground"><td>Subject Code</td><td>Subject Name</td><td>Name of Faculty</td></tr>
        <tr><td>OS</td><td>Operating Systems</td><td>Prof. Archived</td></tr>
      </table>
      ''';

      final report = HitamScraperService.parseTimeTableHtml(
        htmlWithCurrentFirst,
        activeAttendanceSubjects: [
          SubjectAttendance(
            subjectCode: 'CS601PC',
            subjectName: 'Computer Networks',
            classesHeld: 12,
            classesAttended: 11,
            percentage: 91.7,
          ),
        ],
      );

      expect(report, isNotNull);
      expect(report!.schedules.length, equals(1));
      expect(report.schedules.first.subjects.first, equals('CN'));
      expect(report.allocations.first.facultyName, equals('Prof. Active'));
    });

    test('scheduleTimetablePeriodReminders clears stale period cooldowns when timetable changes', () async {
      final notifService = NotificationService();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt('last_period_notif_Monday_1', 999999);
      await prefs.setString('timetable_signature_22KD1A0599', 'old_semester_sig');

      final newReport = StudentTimeTableReport(
        periodHeaders: ['Day of week', 'Period 1 (09:15-10:15)'],
        schedules: [DaySchedule(day: 'Mon', subjects: ['22CS701'])],
        allocations: [
          SubjectFacultyAllocation(
            code: '22CS701',
            name: 'Distributed Systems',
            facultyName: 'Dr. Updated',
          ),
        ],
      );

      await notifService.scheduleTimetablePeriodReminders(
        newReport,
        rollNo: '22KD1A0599',
      );

      expect(prefs.getInt('last_period_notif_Monday_1'), isNull);
      expect(
        prefs.getString('timetable_signature_22KD1A0599'),
        equals(NotificationService.computeTimetableSignature(newReport)),
      );
    });

    test('isTimeTableStale detects stale vs fresh timetable fetch timestamps', () {
      final scraper = HitamScraperService();
      scraper.clearCache();
      expect(scraper.isTimeTableStale(), isTrue);

      scraper.latestTimeTable = StudentTimeTableReport(
        periodHeaders: ['Day of week', 'Period 1 (09:15-10:15)'],
        schedules: [DaySchedule(day: 'Mon', subjects: ['22CS701'])],
        allocations: [],
      );
      scraper.latestTimeTableFetchedAt =
          DateTime.now().subtract(const Duration(minutes: 20));
      expect(scraper.isTimeTableStale(), isTrue);

      scraper.latestTimeTableFetchedAt = DateTime.now();
      expect(scraper.isTimeTableStale(), isFalse);
      scraper.clearCache();
    });

    test('Foreground mode suppresses notifications while still saving attendance snapshot', () async {
      final notifService = NotificationService();
      final prefs = await SharedPreferences.getInstance();
      notifService.setAppForeground(true);

      final reportBelow75 = StudentAttendanceReport(
        rollNo: '22KD1A0588',
        studentName: 'Foreground Student',
        course: 'B.Tech',
        branch: 'CSE',
        semester: 'Semester 6',
        totalHeld: 100,
        totalAttended: 68,
        overallPercentage: 68.0,
        subjects: [
          SubjectAttendance(
            subjectCode: '22CS601',
            subjectName: 'Computer Networks',
            classesHeld: 50,
            classesAttended: 34,
            percentage: 68.0,
          ),
        ],
      );

      await notifService.checkAndNotifyAttendance(reportBelow75);
      await notifService.checkShortageWarning(reportBelow75, force: true);
      await notifService.checkAndPushEveningSummary(reportBelow75, force: true);

      // Snapshot saved silently for future diffs
      expect(prefs.getString('last_attendance_snapshot_22KD1A0588'), isNotNull);
      // No OS notifications or cooldown consumption in foreground
      expect(prefs.getInt('last_shortage_notif_time_22KD1A0588'), isNull);
      final now = DateTime.now();
      final dateKey =
          '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
      expect(prefs.getBool('evening_summary_sent_22KD1A0588_$dateKey'), isNull);

      notifService.setAppForeground(false);
    });
  });
}
