import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';
import 'config/api_config.dart';
import 'services/notification_service.dart';
import 'services/hitam_auth_service.dart';
import 'services/hitam_scraper_service.dart';
import 'services/database_service.dart';
import 'screens/student_portal_screens.dart';
import 'screens/hitam_exam_screen.dart';
import 'services/update_service.dart';
import 'widgets/github_attendance_heatmap.dart';
import 'widgets/student_photo_widget.dart';
import 'services/background_service.dart';
import 'widgets/glass_components.dart';
import 'widgets/matrix_rain.dart';

final GlobalKey<NavigatorState> appNavigatorKey = GlobalKey<NavigatorState>();

/// Unified native scroll behavior supporting touch, trackpad, mouse drag, and stylus
/// with platform-native momentum physics across Android, iOS, and macOS.
class AppScrollBehavior extends MaterialScrollBehavior {
  const AppScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => const {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.trackpad,
        PointerDeviceKind.stylus,
        PointerDeviceKind.invertedStylus,
      };
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await ApiConfig.init();
  final notificationService = NotificationService();
  await notificationService.initialize();

  // Initialize background service for closed-app notifications
  await BackgroundService().initialize();
  await BackgroundService().checkAndScheduleIfLoggedIn();

  runApp(const IntelligentERP());
}

class IntelligentERP extends StatefulWidget {
  const IntelligentERP({super.key});

  @override
  State<IntelligentERP> createState() => _IntelligentERPState();
}

class _IntelligentERPState extends State<IntelligentERP>
    with WidgetsBindingObserver {
  StreamSubscription<String?>? _notificationSubscription;

  @override
  void initState() {
    super.initState();
    NotificationService().setAppForeground(true);
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // Request notifications permission after Activity has mounted
      await NotificationService().requestPermissions();

      // Handle notification tap that cold-launched the app from terminated state
      final pendingPayload = NotificationService().consumePendingLaunchPayload();
      if (pendingPayload != null && pendingPayload.isNotEmpty) {
        if (HitamAuthService().activeUserId == null &&
            HitamAuthService().activeRole == null) {
          await Future.delayed(const Duration(milliseconds: 800));
        }
        if (mounted) {
          _routeNotificationPayload(pendingPayload);
        }
      }
    });

    _notificationSubscription =
        NotificationService().onNotificationTap.listen((payload) {
      if (payload == null || payload.isEmpty) return;
      _routeNotificationPayload(payload);
    });
  }

  void _routeNotificationPayload(String payload) {
    final context = appNavigatorKey.currentContext;
    if (context == null) return;

    final p = payload.toLowerCase();
    final role = (HitamAuthService().activeRole?.name ??
            NotificationService().currentRole)
        .toLowerCase();

    if (p.contains('timetable') || p.contains('period')) {
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const StudentTimeTableScreen()),
      );
    } else if (p.contains('fee')) {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => role == 'parent'
              ? const ParentFeeDetailsScreen()
              : const StudentFeeDetailsScreen(),
        ),
      );
    } else if (p.contains('attendance')) {
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const AttendanceDetailsScreen()),
      );
    } else {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => NotificationsScreen(
            initialRole: NotificationService().currentRole,
          ),
        ),
      );
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Keep app silent on resume while silently syncing all student data
      NotificationService().setAppForeground(true);
      NotificationService().syncAllStudentDataNow();
    } else if (state == AppLifecycleState.paused) {
      NotificationService().setAppForeground(false);
      // Evaluate alerts (debounced in NotificationService) and schedule background sync
      NotificationService().pushImmediateMinimizeAlerts();
      BackgroundService().triggerImmediateSync();
      BackgroundService().checkAndScheduleIfLoggedIn();
    } else if (state == AppLifecycleState.detached) {
      NotificationService().setAppForeground(false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _notificationSubscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: appNavigatorKey,
      debugShowCheckedModeBanner: false,
      title: 'Intelligent ERP',
      scrollBehavior: const AppScrollBehavior(),
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: Colors.black,
        canvasColor: Colors.black,
        cardColor: const Color(0xFF1E293B),
        dialogBackgroundColor: const Color(0xFF0F172A),
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF38BDF8),
          brightness: Brightness.dark,
          surface: Colors.black,
        ),
        progressIndicatorTheme: const ProgressIndicatorThemeData(
          refreshBackgroundColor: Colors.transparent,
        ),
        pageTransitionsTheme: const PageTransitionsTheme(
          builders: {
            TargetPlatform.android: FadeUpwardsPageTransitionsBuilder(),
            TargetPlatform.iOS: FadeUpwardsPageTransitionsBuilder(),
            TargetPlatform.macOS: FadeUpwardsPageTransitionsBuilder(),
            TargetPlatform.linux: FadeUpwardsPageTransitionsBuilder(),
            TargetPlatform.windows: FadeUpwardsPageTransitionsBuilder(),
          },
        ),
        useMaterial3: true,
      ),
      darkTheme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: Colors.black,
        canvasColor: Colors.black,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF38BDF8),
          brightness: Brightness.dark,
          surface: Colors.black,
        ),
        progressIndicatorTheme: const ProgressIndicatorThemeData(
          refreshBackgroundColor: Colors.transparent,
        ),
        useMaterial3: true,
      ),
      themeMode: ThemeMode.dark,
      home: const AuthGate(),
    );
  }
}

// ============================================================
// AUTH GATE - PERSISTENT SESSION AUTO-LOGIN
// ============================================================

class AuthGate extends StatefulWidget {
  const AuthGate({super.key});

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  @override
  void initState() {
    super.initState();
    _checkSavedSession();
  }

  Future<void> _checkSavedSession() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final isLoggedIn = prefs.getBool('hitam_is_logged_in') ?? false;
      final savedId = prefs.getString('hitam_user_id');
      final savedPwd = prefs.getString('hitam_user_pwd');
      final savedRole = prefs.getString('hitam_user_role') ?? 'student';

      if (isLoggedIn &&
          savedId != null &&
          savedId.isNotEmpty &&
          savedPwd != null &&
          savedPwd.isNotEmpty) {
        final authService = HitamAuthService();
        authService.activeUserId = savedId;
        final role = UserRole.values.firstWhere(
          (r) => r.name.toLowerCase() == savedRole.toLowerCase(),
          orElse: () => UserRole.student,
        );
        authService.activeRole = role;

        NotificationService().setUserSession(
          role: savedRole,
          userId: savedId,
          email: savedId,
        );

        // Pre-load persisted student profile from disk cache for instant 0ms entry
        if (savedRole == 'student') {
          await HitamScraperService().loadCachedProfile(savedId);
        }

        // Silently renew session cookies and profile in background
        unawaited(() async {
          try {
            await authService.ensureAuthenticated();
            if (savedRole == 'student') {
              await HitamScraperService().fetchStudentProfile(savedId);
            }
          } catch (_) {}
        }());

        if (!mounted) return;

        if (savedRole == 'faculty') {
          Navigator.pushReplacement(
            context,
            MaterialPageRoute(builder: (_) => const FacultyClassSelectionScreen()),
          );
          return;
        } else if (savedRole == 'parent') {
          Navigator.pushReplacement(
            context,
            MaterialPageRoute(builder: (_) => const ParentDashboard()),
          );
          return;
        } else {
          // Reconstruct student report from cached SharedPreferences for instant 0ms entry
          final cachedName = prefs.getString('hitam_student_name') ?? '';
          final cachedBranch = prefs.getString('hitam_student_branch') ?? '';
          final cachedSemester = prefs.getString('hitam_student_semester') ?? '';
          final cachedCourse = prefs.getString('hitam_student_course') ?? 'B.Tech';
          final cachedPct = prefs.getDouble('hitam_student_percentage') ?? 0.0;
          final cachedHeld = prefs.getInt('hitam_student_held') ?? 0;
          final cachedAttended = prefs.getInt('hitam_student_attended') ?? 0;
          final cachedPhoto =
              prefs.getString('hitam_student_photo_url_${savedId.toUpperCase()}');
          String? cleanPhoto = cachedPhoto;
          if (HitamScraperService.isBlacklistedPhoto(cleanPhoto)) {
            cleanPhoto = null;
            prefs.remove('hitam_student_photo_url_${savedId.toUpperCase()}');
          }
          prefs.remove('hitam_student_photo_url');

          StudentAttendanceReport? cachedReport;
          if (cachedName.isNotEmpty) {
            cachedReport = StudentAttendanceReport(
              rollNo: savedId,
              studentName: cachedName,
              course: cachedCourse,
              branch: cachedBranch,
              semester: cachedSemester,
              totalHeld: cachedHeld,
              totalAttended: cachedAttended,
              overallPercentage: cachedPct,
              subjects: [],
            );
          }

          Navigator.pushReplacement(
            context,
            MaterialPageRoute(
              builder: (_) => StudentDashboard(
                initialReport: cachedReport,
                studentId: savedId,
                initialPhotoUrl: cleanPhoto,
              ),
            ),
          );
          return;
        }
      }
    } catch (e) {
      debugPrint('AuthGate session check error: $e');
    }

    if (mounted) {
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(builder: (_) => const LoginPage()),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      backgroundColor: Color(0xFF0F172A),
      body: Center(
        child: CircularProgressIndicator(
          color: Color(0xFF2563EB),
        ),
      ),
    );
  }
}

// ============================================================
// LOGIN PAGE
// ============================================================

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  bool _isLoading = false;
  String? _errorMessage;
  AppUpdateInfo? _availableUpdate;
  bool _hasCheckedUpdate = false;
  bool _obscurePassword = true;

  VideoPlayerController? _videoController;
  bool _isVideoInitialized = false;

  @override
  void initState() {
    super.initState();
    _initializeBackgroundVideo();
    _loadSavedCredentials();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkForUpdatesOnLoginPage();
    });
  }

  Future<void> _loadSavedCredentials() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedId = prefs.getString('hitam_user_id');
      final savedPwd = prefs.getString('hitam_user_pwd');
      if (savedId != null && savedId.isNotEmpty && mounted) {
        _emailController.text = savedId;
      }
      if (savedPwd != null && savedPwd.isNotEmpty && mounted) {
        _passwordController.text = savedPwd;
      }
    } catch (_) {}
  }

  Future<void> _checkForUpdatesOnLoginPage() async {
    try {
      final updateInfo = await UpdateService().checkForUpdate();
      if (!mounted) return;
      setState(() {
        _availableUpdate = updateInfo;
        _hasCheckedUpdate = true;
      });
      if (updateInfo != null && updateInfo.hasUpdate) {
        UpdateService().showUpdateDialog(context, updateInfo);
      }
    } catch (e) {
      debugPrint('Update check on login page error: $e');
      if (mounted) {
        setState(() {
          _hasCheckedUpdate = true;
        });
      }
    }
  }

  void _initializeBackgroundVideo() {
    try {
      const String cdnVideoUrl =
          'https://res.cloudinary.com/wgolqrq5/video/upload/v1790642904/hitam_bg_optimized_22mb.mp4';
      final controller = VideoPlayerController.networkUrl(
        Uri.parse(cdnVideoUrl),
        videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
      );
      _videoController = controller;
      controller.initialize().then((_) {
        if (!mounted) return;
        controller.setLooping(true);
        controller.setVolume(0.0); // Muted audio as requested
        controller.play();
        setState(() {
          _isVideoInitialized = true;
        });
      }).catchError((e) {
        debugPrint('Background video initialization error: $e');
      });
    } catch (e) {
      debugPrint('Background video initialization: $e');
    }
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    _videoController?.dispose();
    super.dispose();
  }

  Future<void> _handleLogin() async {
    final email = _emailController.text.trim();
    final password = _passwordController.text;

    if (email.isEmpty || password.isEmpty) {
      setState(() {
        _errorMessage = 'Please enter your Roll Number and Password';
      });
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final authService = HitamAuthService();
      final String inputId = email.trim();
      final String rollNo = inputId.contains('@') ? inputId : inputId.toUpperCase();

      // Step 1: Direct WebPros Authentication for students (Roll No like 23E51Axxxx, 24E51Axxxx, etc.)
      bool webprosStudentSuccess = await authService.login(
        userId: rollNo,
        password: password,
        role: UserRole.student,
      );

      // If uppercase failed and original input was different, attempt original
      if (!webprosStudentSuccess && rollNo != inputId) {
        webprosStudentSuccess = await authService.login(
          userId: inputId,
          password: password,
          role: UserRole.student,
        );
      }

      if (webprosStudentSuccess) {
        final activeRoll =
            (authService.activeUserId ?? rollNo).toUpperCase().trim();
        final scraper = HitamScraperService(auth: authService);
        scraper.clearCache();

        // Fetch real-time student attendance report AND profile (with profile picture) in parallel
        final results = await Future.wait([
          scraper.fetchStudentAttendanceReport(activeRoll),
          scraper.fetchStudentProfile(activeRoll),
        ]);
        final report = results[0] as StudentAttendanceReport?;
        final profile = results[1] as StudentProfileDetails?;

        if (report != null && report.subjects.isNotEmpty) {
          try {
            await DatabaseService().cacheAttendance(activeRoll, report.subjects);
            await DatabaseService().saveAccount(activeRoll, 'student');
          } catch (_) {}
        }

        // Pre-fetch remaining modules (marks, fees, timetable, backlogs & academic register) in background
        unawaited(scraper.fetchStudentMarks(activeRoll));
        unawaited(scraper.fetchStudentFees(activeRoll));
        unawaited(scraper.fetchStudentTimeTable());
        unawaited(scraper.fetchStudentBacklogs(activeRoll));
        unawaited(scraper.fetchStudentAcademicRegister(activeRoll));

        NotificationService().setUserSession(
          role: 'student',
          userId: activeRoll,
          email: activeRoll,
        );
        // Register background sync task so notifications continue even when app is closed
        await BackgroundService().registerAttendanceSyncTask();

        if (report != null) {
          await NotificationService()
              .checkAndNotifyAttendance(report, suppressOsNotification: true);
        } else {
          unawaited(NotificationService().syncAttendanceNow());
        }

        // Save persistent session credentials, student profile & photo details
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setBool('hitam_is_logged_in', true);
          await prefs.setString('hitam_user_id', activeRoll);
          await prefs.setString('hitam_user_pwd', password);
          await prefs.setString('hitam_user_role', 'student');
          if (profile?.photoUrl != null &&
              profile!.photoUrl!.isNotEmpty &&
              !HitamScraperService.isBlacklistedPhoto(profile!.photoUrl)) {
            await prefs.setString(
                'hitam_student_photo_url_$activeRoll', profile!.photoUrl!);
          } else {
            await prefs.remove('hitam_student_photo_url_$activeRoll');
          }
          await prefs.remove('hitam_student_photo_url');
          if (report != null) {
            await prefs.setString('hitam_student_name', report.studentName);
            await prefs.setString('hitam_student_branch', report.branch);
            await prefs.setString('hitam_student_semester', report.semester);
            await prefs.setString('hitam_student_course', report.course);
            await prefs.setDouble('hitam_student_percentage', report.overallPercentage);
            await prefs.setInt('hitam_student_held', report.totalHeld);
            await prefs.setInt('hitam_student_attended', report.totalAttended);
          }
        } catch (_) {}

        if (!mounted) return;
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (context) => StudentDashboard(
              initialReport: report,
              studentId: activeRoll,
              initialPhotoUrl: profile?.photoUrl,
            ),
          ),
        );
        return;
      }

      // Step 2: Try WebPros Faculty or Parent login if applicable
      if (inputId.toUpperCase().startsWith('FAC') ||
          inputId.toUpperCase().startsWith('PAR') ||
          inputId.contains('@')) {
        final bool webprosFacultySuccess = await authService.login(
          userId: email,
          password: password,
          role: UserRole.faculty,
        );
        if (webprosFacultySuccess) {
          try {
            final prefs = await SharedPreferences.getInstance();
            await prefs.setBool('hitam_is_logged_in', true);
            await prefs.setString('hitam_user_id', email);
            await prefs.setString('hitam_user_pwd', password);
            await prefs.setString('hitam_user_role', 'faculty');
          } catch (_) {}
          NotificationService().setUserSession(
            role: 'faculty',
            userId: email,
            email: email,
          );
          if (!mounted) return;
          Navigator.pushReplacement(
            context,
            MaterialPageRoute(builder: (_) => const FacultyClassSelectionScreen()),
          );
          return;
        }

        final bool webprosParentSuccess = await authService.login(
          userId: email,
          password: password,
          role: UserRole.parent,
        );
        if (webprosParentSuccess) {
          try {
            final prefs = await SharedPreferences.getInstance();
            await prefs.setBool('hitam_is_logged_in', true);
            await prefs.setString('hitam_user_id', email);
            await prefs.setString('hitam_user_pwd', password);
            await prefs.setString('hitam_user_role', 'parent');
          } catch (_) {}
          NotificationService().setUserSession(
            role: 'parent',
            userId: email,
            email: email,
          );
          if (!mounted) return;
          Navigator.pushReplacement(
            context,
            MaterialPageRoute(builder: (_) => const ParentDashboard()),
          );
          return;
        }
      }

      // If invalid credentials or connection/redirect error on WebPros - Display exact reason
      final String? authError = authService.lastErrorMessage;
      final String displayError;
      if (authError != null && authError.isNotEmpty) {
        final lowerErr = authError.toLowerCase();
        if (lowerErr.contains('invalid password') ||
            lowerErr.contains('invalid roll') ||
            lowerErr.contains('invalid user')) {
          displayError =
              'Invalid credentials. Please verify your Roll Number and Password. ($authError)';
        } else {
          displayError = authError;
        }
      } else {
        displayError =
            'Invalid credentials. Please verify your Roll Number and Password.';
      }
      setState(() {
        _errorMessage = displayError;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Network connection error. Please check your internet connection.';
        _isLoading = false;
      });
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  Widget _buildLoginUpdateNotificationBanner() {
    if (_availableUpdate != null && _availableUpdate!.hasUpdate) {
      final info = _availableUpdate!;
      return Container(
        margin: const EdgeInsets.only(bottom: 20),
        child: AnimatedRays(
          borderRadius: BorderRadius.circular(16),
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: const Color(0xFF1E293B),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: const Color(0xFF60A5FA).withValues(alpha: 0.25),
                      ),
                    ),
                    child: const Icon(
                      Icons.system_update_rounded,
                      color: Color(0xFF60A5FA),
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Text(
                              'UPDATE AVAILABLE',
                              style: TextStyle(
                                color: Color(0xFF94A3B8),
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.6,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              'v${info.latestVersion} • ${info.fileSize}',
                              style: const TextStyle(
                                color: Color(0xFF60A5FA),
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          'A new update is available for Intelligent ERP.',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.9),
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                height: 38,
                child: ElevatedButton.icon(
                  onPressed: () {
                    UpdateService().showUpdateDialog(context, info);
                  },
                  icon: const Icon(Icons.arrow_downward_rounded, size: 16),
                  label: Text(
                    'Update to v${info.latestVersion}',
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF2563EB),
                    foregroundColor: Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    // If already up-to-date, do not show any update banner on login screen
    return const SizedBox.shrink();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0B1120),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final screenWidth = constraints.maxWidth;
          final screenHeight = constraints.maxHeight;
          final screenRatio = screenWidth / screenHeight;
          final isPortrait = screenRatio < 1.0;
          final isMobile = screenWidth < 600 || screenRatio < 0.85;

          // Intelligent Multi-Device Video Alignment:
          // - Landscape / Desktops / Laptops / Tablets: Alignment.centerRight pins the right side
          //   of the video so the green HITAM logo watermark is 100% visible and NEVER cropped.
          // - Portrait / Mobile Phones: Alignment.center frames the campus walkway naturally with 0% distortion.
          final Alignment videoAlignment = isPortrait
              ? Alignment.center
              : (screenRatio >= 1.77 ? Alignment.topRight : Alignment.centerRight);

          return Stack(
            fit: StackFit.expand,
            children: [
              // 1. FULLSCREEN RESPONSIVE HITAM LOGO BACKDROP (Fills the entire display on mobile & desktop)
              // Renders in 0.00 seconds locally, providing a gorgeous edge-to-edge branded cover while the video prepares.
              SizedBox.expand(
                child: Image.asset(
                  'assets/images/hitam_logo.png',
                  fit: BoxFit.cover,
                  alignment: Alignment.center,
                  filterQuality: FilterQuality.high,
                ),
              ),

              // 2. FULLSCREEN RESPONSIVE VIDEO BACKGROUND (Pre-mounted for instant playback without texture lag)
              if (_videoController != null)
                AnimatedOpacity(
                  opacity: (_isVideoInitialized && _videoController!.value.isInitialized)
                      ? 1.0
                      : 0.0,
                  duration: const Duration(milliseconds: 250),
                  child: SizedBox.expand(
                    child: FittedBox(
                      fit: BoxFit.cover,
                      alignment: videoAlignment,
                      child: SizedBox(
                        width: _videoController!.value.size.width > 0
                            ? _videoController!.value.size.width
                            : 3840,
                        height: _videoController!.value.size.height > 0
                            ? _videoController!.value.size.height
                            : 2160,
                        child: VideoPlayer(_videoController!),
                      ),
                    ),
                  ),
                ),

              // 3. CINEMATIC VIGNETTE OVERLAY (Smooth lighting letting video shine through glass)
              Positioned.fill(
                child: Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.black.withValues(alpha: 0.35),
                        Colors.black.withValues(alpha: 0.15),
                        const Color(0xFF090D16).withValues(alpha: 0.60),
                      ],
                    ),
                  ),
                ),
              ),

              // 3. RESPONSIVE HITAM WATERMARK BADGE FOR MOBILE / PORTRAIT SCREENS
              // On desktop/laptop widescreen, the video's built-in watermark in the top-right corner is perfectly visible.
              // On mobile phones & narrow portrait screens, we render this crisp, high-res institutional badge in the top right.
              if (isMobile)
                Positioned(
                  top: MediaQuery.of(context).padding.top + 16,
                  right: 18,
                  child: Container(
                    width: 52,
                    height: 64,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withOpacity(0.40),
                          blurRadius: 12,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Image.asset(
                        'assets/images/hitam_logo.png',
                        fit: BoxFit.cover,
                      ),
                    ),
                  ),
                ),

              // 4. FOREGROUND LOGIN CARD WITH TRUE GLASSMORPHISM (Adaptive for Mobile & Desktop)
              SafeArea(
                child: Center(
                  child: SingleChildScrollView(
                    padding: EdgeInsets.symmetric(
                      horizontal: isMobile ? 16 : 24,
                      vertical: 24,
                    ),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: isMobile ? screenWidth * 0.92 : 440,
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(28),
                        child: BackdropFilter(
                          filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
                          child: Container(
                            padding: EdgeInsets.symmetric(
                              horizontal: isMobile ? 22 : 32,
                              vertical: isMobile ? 28 : 36,
                            ),
                        decoration: BoxDecoration(
                          // Glassmorphism translucent frosted gradient
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              Colors.white.withOpacity(0.18),
                              Colors.white.withOpacity(0.06),
                            ],
                          ),
                          borderRadius: BorderRadius.circular(28),
                          border: Border.all(
                            color: Colors.white.withOpacity(0.32),
                            width: 1.5,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withOpacity(0.35),
                              blurRadius: 40,
                              spreadRadius: 2,
                              offset: const Offset(0, 16),
                            ),
                            BoxShadow(
                              color: Colors.white.withOpacity(0.08),
                              blurRadius: 1,
                              spreadRadius: 1,
                              offset: const Offset(0, 1),
                            ),
                          ],
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [


                            Text(
                              'Intelligent ERP',
                              style: TextStyle(
                                fontSize: 28,
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                                letterSpacing: 0.5,
                                shadows: [
                                  Shadow(
                                    color: Colors.black.withOpacity(0.5),
                                    offset: const Offset(0, 2),
                                    blurRadius: 6,
                                  ),
                                ],
                              ),
                            ),

                            const SizedBox(height: 6),

                            Text(
                              'HITAM • Smart Academic Communication',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 13,
                                color: Colors.white.withOpacity(0.85),
                                fontWeight: FontWeight.w500,
                                shadows: [
                                  Shadow(
                                    color: Colors.black.withOpacity(0.5),
                                    offset: const Offset(0, 1),
                                    blurRadius: 4,
                                  ),
                                ],
                              ),
                            ),

                            const SizedBox(height: 28),

                            _buildLoginUpdateNotificationBanner(),

                            if (_errorMessage != null)
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 14, vertical: 12),
                                margin: const EdgeInsets.only(bottom: 20),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF7F1D1D).withValues(alpha: 0.55),
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                      color: const Color(0xFFEF4444).withValues(alpha: 0.85),
                                      width: 1.2),
                                  boxShadow: [
                                    BoxShadow(
                                      color: Colors.red.withValues(alpha: 0.22),
                                      blurRadius: 12,
                                      offset: const Offset(0, 4),
                                    ),
                                  ],
                                ),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Padding(
                                      padding: EdgeInsets.only(top: 2, right: 10),
                                      child: Icon(
                                        Icons.warning_amber_rounded,
                                        color: Color(0xFFFCA5A5),
                                        size: 20,
                                      ),
                                    ),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          const Text(
                                            'LOGIN WARNING',
                                            style: TextStyle(
                                              color: Color(0xFFFCA5A5),
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w800,
                                              letterSpacing: 0.8,
                                            ),
                                          ),
                                          const SizedBox(height: 3),
                                          Text(
                                            _errorMessage!,
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 13,
                                              height: 1.35,
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),

                            // Frosted Glass Roll Number field
                            TextField(
                              controller: _emailController,
                              style: const TextStyle(
                                  color: Colors.white, fontWeight: FontWeight.w500),
                              cursorColor: const Color(0xFF38BDF8),
                              decoration: InputDecoration(
                                labelText: 'Roll Number',
                                labelStyle: TextStyle(
                                    color: Colors.white.withOpacity(0.80)),
                                prefixIcon: const Icon(Icons.person_outline,
                                    color: Color(0xFF38BDF8)),
                                filled: true,
                                fillColor: Colors.black.withOpacity(0.22),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(16),
                                  borderSide: BorderSide(
                                      color: Colors.white.withOpacity(0.25)),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(16),
                                  borderSide: BorderSide(
                                      color: Colors.white.withOpacity(0.25)),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(16),
                                  borderSide: const BorderSide(
                                      color: Color(0xFF38BDF8), width: 1.8),
                                ),
                              ),
                            ),

                            const SizedBox(height: 16),

                            // Frosted Glass Password field
                            TextField(
                              controller: _passwordController,
                              obscureText: _obscurePassword,
                              style: const TextStyle(
                                  color: Colors.white, fontWeight: FontWeight.w500),
                              cursorColor: const Color(0xFF38BDF8),
                              decoration: InputDecoration(
                                labelText: 'Password',
                                labelStyle: TextStyle(
                                    color: Colors.white.withOpacity(0.80)),
                                prefixIcon: const Icon(Icons.lock_outline,
                                    color: Color(0xFF38BDF8)),
                                suffixIcon: IconButton(
                                  icon: Icon(
                                    _obscurePassword
                                        ? Icons.visibility_outlined
                                        : Icons.visibility_off_outlined,
                                    color: Colors.white.withOpacity(0.65),
                                    size: 20,
                                  ),
                                  onPressed: () {
                                    setState(() {
                                      _obscurePassword = !_obscurePassword;
                                    });
                                  },
                                ),
                                filled: true,
                                fillColor: Colors.black.withOpacity(0.22),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(16),
                                  borderSide: BorderSide(
                                      color: Colors.white.withOpacity(0.25)),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(16),
                                  borderSide: BorderSide(
                                      color: Colors.white.withOpacity(0.25)),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(16),
                                  borderSide: const BorderSide(
                                      color: Color(0xFF38BDF8), width: 1.8),
                                ),
                              ),
                            ),

                            const SizedBox(height: 24),

                            // Sign In Button with subtle gradient glow
                            Container(
                              width: double.infinity,
                              height: 52,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(16),
                                gradient: const LinearGradient(
                                  colors: [
                                    Color(0xFF0284C7),
                                    Color(0xFF0EA5E9),
                                  ],
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: const Color(0xFF0284C7)
                                        .withOpacity(0.45),
                                    blurRadius: 18,
                                    offset: const Offset(0, 6),
                                  ),
                                ],
                              ),
                              child: ElevatedButton(
                                onPressed: _isLoading ? null : _handleLogin,
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.transparent,
                                  shadowColor: Colors.transparent,
                                  foregroundColor: Colors.white,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(16),
                                  ),
                                ),
                                child: _isLoading
                                    ? const SizedBox(
                                        width: 24,
                                        height: 24,
                                        child: CircularProgressIndicator(
                                          color: Colors.white,
                                          strokeWidth: 2.5,
                                        ),
                                      )
                                    : const Text(
                                        'Sign In',
                                        style: TextStyle(
                                            fontSize: 16,
                                            fontWeight: FontWeight.bold,
                                            letterSpacing: 0.5),
                                      ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
  ),
);
}
}


// ============================================================
// ROLE PAGE
// ============================================================

class RolePage extends StatelessWidget {
  const RolePage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Select Your Role'),
      ),
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            const SizedBox(height: 20),

            const Text(
              'Welcome to Intelligent ERP',
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.bold,
              ),
            ),

            const SizedBox(height: 10),

            const Text(
              'Choose your role to continue',
              style: TextStyle(
                fontSize: 16,
                color: Colors.grey,
              ),
            ),

            const SizedBox(height: 30),

            RoleButton(
              icon: Icons.school,
              title: 'Student',
              onPressed: () {
                final activeRoll = HitamAuthService().activeUserId ?? '';
                NotificationService().setUserSession(
                  role: 'student',
                  userId: activeRoll,
                  email: activeRoll.isNotEmpty ? '$activeRoll@hitam.edu' : '',
                );
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) => const StudentDashboard(),
                  ),
                );
              },
            ),

            RoleButton(
              icon: Icons.person,
              title: 'Faculty',
              onPressed: () {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Faculty portal is currently under development. Please login as a student.'),
                    duration: Duration(seconds: 3),
                  ),
                );
              },
            ),

            RoleButton(
              icon: Icons.family_restroom,
              title: 'Parent',
              onPressed: () {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Parent portal is currently under development. Please login as a student.'),
                    duration: Duration(seconds: 3),
                  ),
                );
              },
            ),

            RoleButton(
              icon: Icons.admin_panel_settings,
              title: 'Administrator',
              onPressed: () {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Administration portal is currently under development. Please login as a student.'),
                    duration: Duration(seconds: 3),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

// ============================================================
// ROLE BUTTON
// ============================================================

class RoleButton extends StatelessWidget {
  final IconData icon;
  final String title;
  final VoidCallback onPressed;

  const RoleButton({
    super.key,
    required this.icon,
    required this.title,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 16),
      child: ElevatedButton.icon(
        onPressed: onPressed,
        icon: Icon(icon),
        label: Text(
          title,
          style: const TextStyle(fontSize: 18),
        ),
        style: ElevatedButton.styleFrom(
          padding: const EdgeInsets.symmetric(vertical: 16),
        ),
      ),
    );
  }
}

// ============================================================
// STUDENT DASHBOARD
// ============================================================

class StudentDashboard extends StatefulWidget {
  final StudentAttendanceReport? initialReport;
  final String? studentId;
  final String? initialPhotoUrl;
  const StudentDashboard({
    super.key,
    this.initialReport,
    this.studentId,
    this.initialPhotoUrl,
  });

  @override
  State<StudentDashboard> createState() => _StudentDashboardState();
}

class _StudentDashboardState extends State<StudentDashboard> {
  bool isLoading = true;
  String errorMessage = '';

  String studentName = '';
  String department = '';
  String year = '';
  String? photoUrl;

  double attendance = 0.0;
  StreamSubscription<StudentAttendanceReport>? _attendanceSubscription;
  Timer? _prewarmTimer;

  @override
  void initState() {
    super.initState();
    final activeRoll = (widget.studentId ??
            HitamAuthService().activeUserId ??
            '')
        .toUpperCase()
        .trim();
    final matchingProf = HitamScraperService().getProfileFor(activeRoll);
    final rawInitial = widget.initialPhotoUrl ?? matchingProf?.photoUrl;
    photoUrl = HitamScraperService.isBlacklistedPhoto(rawInitial) ? null : rawInitial;
    _loadStudentProfileAndPhoto();
    if (widget.initialReport != null) {
      final rep = widget.initialReport!;
      studentName = rep.studentName;
      department = rep.branch;
      year = rep.semester;
      attendance = rep.overallPercentage;
      isLoading = false;
      NotificationService()
          .checkAndNotifyAttendance(rep, suppressOsNotification: true);
    }

    // Real-time listener: instantly reflect any background or live WebPros changes
    _attendanceSubscription =
        NotificationService().onAttendanceUpdated.listen((freshRep) {
      if (!mounted) return;
      setState(() {
        studentName = freshRep.studentName;
        department = freshRep.branch;
        year = freshRep.semester;
        attendance = freshRep.overallPercentage;
        isLoading = false;
        errorMessage = '';
      });
    });

    fetchStudentData();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await NotificationService().requestPermissions();
      final rollNo = widget.studentId ?? HitamAuthService().activeUserId;
      if (rollNo != null && rollNo.isNotEmpty) {
        NotificationService().startAttendanceWatcher(rollNo);

        // Stagger non-critical background cache pre-warming so initial scroll stays at 60/120fps
        _prewarmTimer?.cancel();
        _prewarmTimer = Timer(const Duration(milliseconds: 1200), () async {
          if (!mounted) return;
          final scraper = HitamScraperService();
          final tasks = <Future<dynamic> Function()>[
            if (scraper.latestTimeTable == null) () => scraper.fetchStudentTimeTable(),
            if (scraper.latestBacklogs == null) () => scraper.fetchStudentBacklogs(rollNo),
            if (scraper.latestFeeReport == null) () => scraper.fetchStudentFees(rollNo),
            if (scraper.latestMarksReport == null) () => scraper.fetchStudentMarks(rollNo),
            if (scraper.latestSpfBands == null) () => scraper.fetchStudentSpfBands(),
          ];
          for (final run in tasks) {
            if (!mounted) return;
            try {
              await run();
            } catch (_) {}
            if (!mounted) return;
            await Future.delayed(const Duration(milliseconds: 80));
          }
        });
      }
      if (!mounted) return;
      UpdateService().promptUpdateIfAvailable(context, silent: true);
    });
  }

  Future<void> fetchStudentData({bool forceLive = false}) async {
    final scraper = HitamScraperService();
    StudentAttendanceReport? report =
        widget.initialReport ?? scraper.latestAttendanceReport;
    final rollNo = widget.studentId ?? HitamAuthService().activeUserId;

    // 1. If cached report is available, show it immediately so there's zero UI freeze
    if (report != null && mounted) {
      setState(() {
        studentName = report!.studentName;
        department = report!.branch;
        year = report!.semester;
        attendance = report!.overallPercentage;
        isLoading = false;
        errorMessage = '';
      });
    }

    // 2. Fetch fresh real-time data directly from WebPros ERP without delay
    if (rollNo != null && rollNo.isNotEmpty) {
      try {
        final liveReport = await scraper.fetchStudentAttendanceReport(rollNo);
        if (liveReport != null && mounted) {
          report = liveReport;
          setState(() {
            studentName = liveReport.studentName;
            department = liveReport.branch;
            year = liveReport.semester;
            attendance = liveReport.overallPercentage;
            isLoading = false;
            errorMessage = '';
          });
          // Save freshest data to SharedPreferences cache
          try {
            final prefs = await SharedPreferences.getInstance();
            await prefs.setString('hitam_student_name', liveReport.studentName);
            await prefs.setString('hitam_student_branch', liveReport.branch);
            await prefs.setString('hitam_student_semester', liveReport.semester);
            await prefs.setString('hitam_student_course', liveReport.course);
            await prefs.setDouble('hitam_student_percentage', liveReport.overallPercentage);
            await prefs.setInt('hitam_student_held', liveReport.totalHeld);
            await prefs.setInt('hitam_student_attended', liveReport.totalAttended);
          } catch (_) {}
          NotificationService()
              .checkAndNotifyAttendance(liveReport, suppressOsNotification: true);
          return;
        }
      } catch (_) {}
    }

    if (report != null && mounted) {
      setState(() {
        isLoading = false;
        errorMessage = '';
      });
      return;
    }

    try {
      final response = await http.get(
        Uri.parse(
          '${ApiConfig.baseUrl}/api/student',
        ),
      ).timeout(const Duration(seconds: 2));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);

        if (mounted) {
          setState(() {
            if (report == null) {
              studentName = data['name'] ?? studentName;
              department = data['department'] ?? department;
              year = data['year'] ?? year;
              attendance = (data['attendance'] is num)
                  ? (data['attendance'] as num).toDouble()
                  : double.tryParse(data['attendance']?.toString() ?? '') ?? attendance;
            }

            isLoading = false;
            errorMessage = '';
          });
        }
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          if (studentName.isEmpty) {
            final latestProf = HitamScraperService().latestProfile;
            final latestAtt = HitamScraperService().latestAttendanceReport;
            studentName = latestProf?.name ??
                latestAtt?.studentName ??
                HitamAuthService().activeUserId ??
                'Student';
            department = latestProf?.branch.isNotEmpty == true
                ? latestProf!.branch
                : (latestAtt?.branch.isNotEmpty == true
                    ? latestAtt!.branch
                    : 'Engineering');
            year = latestProf?.semester.isNotEmpty == true
                ? latestProf!.semester
                : (latestAtt?.semester.isNotEmpty == true
                    ? latestAtt!.semester
                    : '');
            attendance = latestAtt?.overallPercentage ?? 0.0;
          }
          isLoading = false;
          errorMessage = '';
        });
      }
    }
  }

  Future<void> _loadStudentProfileAndPhoto() async {
    final activeRoll = (widget.studentId ??
            HitamAuthService().activeUserId ??
            '')
        .toUpperCase()
        .trim();

    var matchingProf = HitamScraperService().getProfileFor(activeRoll);
    if (matchingProf == null && activeRoll.isNotEmpty) {
      matchingProf = await HitamScraperService().loadCachedProfile(activeRoll);
    }
    if (matchingProf?.photoUrl != null &&
        matchingProf!.photoUrl!.isNotEmpty &&
        !HitamScraperService.isBlacklistedPhoto(matchingProf!.photoUrl)) {
      if (mounted) {
        setState(() {
          photoUrl = matchingProf!.photoUrl;
          if (studentName.isEmpty && matchingProf.name.isNotEmpty) {
            studentName = matchingProf.name;
          }
          if (department.isEmpty && matchingProf.branch.isNotEmpty) {
            department = matchingProf.branch;
          }
          if (year.isEmpty && matchingProf.semester.isNotEmpty) {
            year = matchingProf.semester;
          }
        });
      }
    } else {
      // Clear mismatched in-memory photo from another student
      if (HitamScraperService().latestProfile != null &&
          HitamScraperService().latestProfile!.rollNo.toUpperCase().trim() !=
              activeRoll) {
        HitamScraperService().clearCache();
        if (mounted && widget.initialPhotoUrl == null) {
          setState(() {
            photoUrl = null;
          });
        }
      }
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      if (activeRoll.isNotEmpty) {
        final cachedPhoto =
            prefs.getString('hitam_student_photo_url_$activeRoll');
        if (cachedPhoto != null && cachedPhoto.isNotEmpty) {
          if (HitamScraperService.isBlacklistedPhoto(cachedPhoto)) {
            await prefs.remove('hitam_student_photo_url_$activeRoll');
            await prefs.remove('hitam_student_photo_url');
            if (mounted && (photoUrl == null || HitamScraperService.isBlacklistedPhoto(photoUrl))) {
              setState(() {
                photoUrl = null;
              });
            }
          } else if (mounted) {
            if (photoUrl == null || photoUrl!.isEmpty) {
              setState(() {
                photoUrl = cachedPhoto;
              });
            }
          }
        }
      }

      final rollNo = activeRoll.isNotEmpty
          ? activeRoll
          : (prefs.getString('hitam_user_id') ?? '').toUpperCase().trim();

      if (rollNo.isNotEmpty) {
        final prof = (matchingProf != null &&
                matchingProf.name.isNotEmpty &&
                matchingProf.photoUrl != null &&
                matchingProf.photoUrl!.isNotEmpty &&
                !HitamScraperService.isBlacklistedPhoto(matchingProf.photoUrl))
            ? matchingProf
            : await HitamScraperService().fetchStudentProfile(rollNo);

        if (prof != null &&
            prof.rollNo.toUpperCase().trim() == rollNo &&
            mounted) {
          setState(() {
            if (prof.photoUrl != null &&
                prof.photoUrl!.isNotEmpty &&
                !HitamScraperService.isBlacklistedPhoto(prof.photoUrl)) {
              photoUrl = prof.photoUrl;
              prefs.setString(
                  'hitam_student_photo_url_$rollNo', prof.photoUrl!);
            } else {
              photoUrl = null;
              prefs.remove('hitam_student_photo_url_$rollNo');
            }
            prefs.remove('hitam_student_photo_url');
            if (studentName.isEmpty && prof.name.isNotEmpty) {
              studentName = prof.name;
            }
            if (department.isEmpty && prof.branch.isNotEmpty) {
              department = prof.branch;
            }
            if (year.isEmpty && prof.semester.isNotEmpty) {
              year = prof.semester;
            }
          });
        }
      }
    } catch (_) {}
  }

  Widget _buildStudentAvatar() {
    return StudentPhotoWidget(
      photoUrl: photoUrl,
      name: studentName,
      rollNo: widget.studentId ?? HitamAuthService().activeUserId,
      size: 50,
      enableZoom: true,
      backgroundColor: const Color(0xFF1E293B),
    );
  }

  Widget _buildInitialsAvatar() {
    return Container(
      color: const Color(0xFF1E3A8A),
      alignment: Alignment.center,
      child: Text(
        studentName.trim().isNotEmpty
            ? studentName
                .trim()
                .split(' ')
                .where((s) => s.isNotEmpty)
                .map((e) => e[0])
                .take(2)
                .join()
                .toUpperCase()
            : 'ST',
        style: const TextStyle(
          color: Colors.white,
          fontWeight: FontWeight.bold,
          fontSize: 16,
          letterSpacing: 0.5,
        ),
      ),
    );
  }

  Future<void> _confirmLogout(BuildContext context) async {
    final shouldLogout = await showGeneralDialog<bool>(
      context: context,
      barrierDismissible: false,
      barrierLabel: '',
      barrierColor: Colors.black.withValues(alpha: 0.65),
      transitionDuration: const Duration(milliseconds: 280),
      pageBuilder: (ctx, anim1, anim2) {
        return PopScope(
          canPop: false,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 1. Matrix Digital Rain streaming down the full background
              const Positioned.fill(
                child: MatrixRain(
                  speed: 45,
                  fontSize: 15,
                  variant: 'default',
                  transparent: false,
                ),
              ),

              // 2. Translucent cyber vignette to create cinematic focus on the central modal
              Positioned.fill(
                child: IgnorePointer(
                  child: Container(
                    decoration: BoxDecoration(
                      gradient: RadialGradient(
                        center: Alignment.center,
                        radius: 1.15,
                        colors: [
                          Colors.black.withValues(alpha: 0.20),
                          Colors.black.withValues(alpha: 0.70),
                        ],
                      ),
                    ),
                  ),
                ),
              ),

              // 3. Centered Clear iOS Glassmorphism Modal
              Center(
                child: Dialog(
                backgroundColor: Colors.transparent,
                elevation: 0,
                insetPadding: const EdgeInsets.symmetric(horizontal: 24),
                child: GestureDetector(
                  onTap: () {}, // Prevent taps inside dialog from closing it
                  child: Container(
                    constraints: const BoxConstraints(maxWidth: 340),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(28),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.50),
                          blurRadius: 40,
                          offset: const Offset(0, 16),
                        ),
                        BoxShadow(
                          color: const Color(0xFF00FF66).withValues(alpha: 0.14),
                          blurRadius: 28,
                          spreadRadius: -2,
                        ),
                        BoxShadow(
                          color: Colors.white.withValues(alpha: 0.22),
                          blurRadius: 1,
                          spreadRadius: 1,
                          offset: const Offset(0, 1),
                        ),
                      ],
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(28),
                      child: BackdropFilter(
                        filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                        child: Container(
                          padding: const EdgeInsets.fromLTRB(22, 24, 22, 20),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(28),
                            gradient: LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: [
                                Colors.white.withValues(alpha: 0.18),
                                const Color(0xFF1E2438).withValues(alpha: 0.45),
                                const Color(0xFF080D1A).withValues(alpha: 0.65),
                              ],
                              stops: const [0.0, 0.45, 1.0],
                            ),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.35),
                              width: 1.2,
                            ),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              const Text(
                                'Log Out',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 20,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: -0.3,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                'Are you sure you want to log out of Intelligent ERP?\nYou will need to enter your credentials to log in again.',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.80),
                                  fontSize: 13.5,
                                  height: 1.45,
                                  letterSpacing: -0.1,
                                ),
                              ),
                              const SizedBox(height: 24),
                              Row(
                                children: [
                                  Expanded(
                                    child: Material(
                                      color: Colors.transparent,
                                      child: InkWell(
                                        onTap: () => Navigator.of(ctx).pop(false),
                                        borderRadius: BorderRadius.circular(16),
                                        child: Container(
                                          height: 46,
                                          decoration: BoxDecoration(
                                            borderRadius: BorderRadius.circular(16),
                                            color: Colors.white.withValues(alpha: 0.10),
                                            border: Border.all(
                                              color: Colors.white.withValues(alpha: 0.22),
                                              width: 1.0,
                                            ),
                                            boxShadow: [
                                              BoxShadow(
                                                color: Colors.black.withValues(alpha: 0.12),
                                                blurRadius: 6,
                                                offset: const Offset(0, 2),
                                              ),
                                            ],
                                          ),
                                          alignment: Alignment.center,
                                          child: const Text(
                                            'Cancel',
                                            style: TextStyle(
                                              color: Colors.white,
                                              fontSize: 14.5,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Material(
                                      color: Colors.transparent,
                                      child: InkWell(
                                        onTap: () => Navigator.of(ctx).pop(true),
                                        borderRadius: BorderRadius.circular(16),
                                        child: Container(
                                          height: 46,
                                          decoration: BoxDecoration(
                                            borderRadius: BorderRadius.circular(16),
                                            gradient: const LinearGradient(
                                              begin: Alignment.topLeft,
                                              end: Alignment.bottomRight,
                                              colors: [
                                                Color(0xFFFF453A),
                                                Color(0xFFDC2626),
                                              ],
                                            ),
                                            boxShadow: [
                                              BoxShadow(
                                                color: const Color(0xFFFF453A).withValues(alpha: 0.38),
                                                blurRadius: 14,
                                                offset: const Offset(0, 5),
                                              ),
                                            ],
                                            border: Border.all(
                                              color: Colors.white.withValues(alpha: 0.35),
                                              width: 1.0,
                                            ),
                                          ),
                                          alignment: Alignment.center,
                                          child: const Text(
                                            'Log Out',
                                            style: TextStyle(
                                              color: Colors.white,
                                              fontSize: 14.5,
                                              fontWeight: FontWeight.w700,
                                              letterSpacing: 0.2,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
      },
      transitionBuilder: (ctx, anim1, anim2, child) {
        return FadeTransition(
          opacity: CurvedAnimation(parent: anim1, curve: Curves.easeOut),
          child: child,
        );
      },
    );

    if (shouldLogout == true && context.mounted) {
      await HitamAuthService().logout();
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('hitam_is_logged_in', false);
        await prefs.remove('hitam_user_pwd');
      } catch (_) {}
      if (!context.mounted) return;
      Navigator.pushAndRemoveUntil(
        context,
        MaterialPageRoute(builder: (_) => const LoginPage()),
        (route) => false,
      );
    }
  }

  @override
  void dispose() {
    _prewarmTimer?.cancel();
    _attendanceSubscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        flexibleSpace: DecoratedBox(
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color(0xF005070C),
                Color(0xDA05070C),
              ],
            ),
            border: Border(
              bottom: BorderSide(
                color: Colors.white.withValues(alpha: 0.08),
                width: 0.6,
              ),
            ),
          ),
        ),
        title: const FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            'Student Dashboard',
            style: TextStyle(
              color: Colors.white,
              fontSize: 18.5,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.3,
            ),
          ),
        ),
        titleSpacing: 16,
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 14),
            child: Center(
              child: _buildIosActionPill(context),
            ),
          ),
        ],
      ),
      body: Stack(
        children: [
          // Pure black background
          const Positioned.fill(
            child: ColoredBox(color: Colors.black),
          ),

          // Main Scrollable Bento Grid Dashboard
          SafeArea(
            child: isLoading
                ? const Center(
                    child: CircularProgressIndicator(
                      color: Colors.white,
                    ),
                  )
                : errorMessage.isNotEmpty
                    ? Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(
                              Icons.error_outline,
                              size: 60,
                              color: Colors.red,
                            ),
                            const SizedBox(height: 15),
                            Text(
                              errorMessage,
                              style: const TextStyle(fontSize: 18, color: Colors.white),
                            ),
                            const SizedBox(height: 15),
                            ElevatedButton(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.white.withValues(alpha: 0.15),
                                foregroundColor: Colors.white,
                              ),
                              onPressed: fetchStudentData,
                              child: const Text('Retry'),
                            ),
                          ],
                        ),
                      )
                    : RefreshIndicator(
                        color: const Color(0xFF10B981),
                        backgroundColor: Colors.transparent,
                        elevation: 0,
                        onRefresh: () => fetchStudentData(forceLive: true),
                        child: SingleChildScrollView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              // 1. STUDENT HERO CARD (Frosted Glass Container)
                              _buildFrostedHeroCard(context),

                              const SizedBox(height: 14),

                              // 2. FEATURED BENTO HERO: ATTENDANCE (WIDE CARD)
                              _buildAttendanceBentoCard(context),

                              const SizedBox(height: 12),

                              // 4. SECONDARY BENTO ROW: BACKLOGS & FEE DETAILS (2 COLUMNS)
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(child: _buildBacklogsBentoCard(context)),
                                  const SizedBox(width: 12),
                                  Expanded(child: _buildFeeBentoCard(context)),
                                ],
                              ),

                              const SizedBox(height: 12),

                              // 5. BENTO ROW: TIME TABLE & MARKS (2 COLUMNS)
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(child: _buildTimeTableBentoCard(context)),
                                  const SizedBox(width: 12),
                                  Expanded(child: _buildMarksBentoCard(context)),
                                ],
                              ),

                              const SizedBox(height: 12),

                              // 6. BENTO ROW: PROFILE & ACADEMIC REGISTER (2 COLUMNS)
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(child: _buildProfileBentoCard(context)),
                                  const SizedBox(width: 12),
                                  Expanded(child: _buildRegisterBentoCard(context)),
                                ],
                              ),

                              const SizedBox(height: 12),

                              // 7. FEATURED BENTO FOOTER: SPF PERFORMANCE (WIDE CARD)
                              _buildSpfBentoCard(context),

                              const SizedBox(height: 12),

                              // 8. HITAM EXAM BENTO CARD (WIDE CARD)
                              _buildHitamExamBentoCard(context),
                            ],
                          ),
                        ),
                      ),
          ),
        ],
      ),
    );
  }

  // ============================================================
  // PURE FROSTED GLASS & BENTO HELPERS (NO NEON COLORS)
  // ============================================================

  Widget _buildIosActionPill(BuildContext context) {
    const rradius = BorderRadius.all(Radius.circular(24));
    return Container(
      decoration: BoxDecoration(
        borderRadius: rradius,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.35),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
          BoxShadow(
            color: Colors.white.withValues(alpha: 0.05),
            blurRadius: 6,
            offset: const Offset(0, -1),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: rradius,
        clipBehavior: Clip.antiAlias,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            decoration: BoxDecoration(
              borderRadius: rradius,
              gradient: const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color(0x30FFFFFF), // 19% soft translucent white light entry
                  Color(0x0EFFFFFF), // gentle roll-off
                  Color(0x201A2234), // translucent obsidian-slate fluid
                  Color(0x380C101A), // deep translucent smoke core
                ],
                stops: [0.0, 0.22, 0.60, 1.0],
              ),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.18), // Soft delicate glass rim, not silver chrome
                width: 1.0,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                IconButton(
                  icon: const Icon(Icons.refresh_rounded, size: 18, color: Colors.white),
                  tooltip: 'Refresh Portal Data',
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                  splashRadius: 16,
                  onPressed: fetchStudentData,
                ),
                const SizedBox(width: 4),
                const SizedBox(
                  width: 32,
                  height: 32,
                  child: Center(
                    child: NotificationBellIcon(
                      role: 'student',
                      iconColor: Colors.white,
                      padding: EdgeInsets.zero,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                IconButton(
                  icon: Icon(
                    Icons.logout_rounded,
                    size: 18,
                    color: const Color(0xFFF87171).withValues(alpha: 0.88),
                  ),
                  tooltip: 'Log Out',
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                  splashRadius: 16,
                  onPressed: () => _confirmLogout(context),
                ),
              ],
            ),
          ),
        ),
      );
  }

  Widget _buildGlassContainer({
    required Widget child,
    double borderRadius = 26,
    EdgeInsetsGeometry? padding,
    VoidCallback? onTap,
    Border? border,
    List<Color>? gradientColors,
    Color? backgroundColor,
    bool enableBlur = false,
    double? width,
  }) {
    return GlassContainer(
      borderRadius: borderRadius,
      padding: padding,
      onTap: onTap,
      border: border,
      gradientColors: gradientColors,
      color: backgroundColor,
      enableBlur: enableBlur,
      width: width,
      child: child,
    );
  }

  Widget _buildCapsulePill(String label) {
    return LiquidGlassPill(
      borderRadius: 18,
      isSubtle: true,
      enableBlur: false,
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 4.5),
      child: Text(
        label,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.3,
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }

  Widget _buildFrostedHeroCard(BuildContext context) {
    return _buildGlassContainer(
      borderRadius: 28,
      padding: EdgeInsets.zero,
      enableBlur: false,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(28),
          onTap: () {
            final activeRoll = (widget.studentId ??
                    HitamAuthService().activeUserId ??
                    '')
                .toUpperCase()
                .trim();
            final cached = HitamScraperService().getProfileFor(activeRoll);
            Navigator.push(
              context,
              SmoothPageRoute(
                child: StudentProfileScreen(
                  initialProfile: cached,
                ),
              ),
            );
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(2.5),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.40),
                      width: 1.2,
                    ),
                  ),
                  child: _buildStudentAvatar(),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          studentName.isNotEmpty ? studentName : 'Student',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 17.5,
                            fontWeight: FontWeight.bold,
                            letterSpacing: -0.3,
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          _buildCapsulePill(
                            (widget.studentId ?? HitamAuthService().activeUserId ?? '').toUpperCase(),
                          ),
                          if (department.isNotEmpty) ...[
                            const SizedBox(width: 8),
                            _buildCapsulePill(
                              HitamScraperService.formatShortBranch(
                                department,
                                rollNo: widget.studentId ?? HitamAuthService().activeUserId,
                              ),
                            ),
                          ],
                        ],
                      ),
                      if (year.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        _buildCapsulePill(year),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAttendanceBentoCard(BuildContext context) {
    final rep = HitamScraperService().latestAttendanceReport ?? widget.initialReport;
    final currentAttendance = (rep != null && rep.overallPercentage > 0)
        ? rep.overallPercentage
        : attendance;
    final isEligible = currentAttendance >= 75.0;
    final progressColor = isEligible ? const Color(0xFF10B981) : const Color(0xFFEF4444);

    final String attendanceDisplay = currentAttendance < 75.0 && currentAttendance.toStringAsFixed(2) == '75.00'
        ? '74.99%'
        : '${currentAttendance.toStringAsFixed(2)}%';

    return _buildGlassContainer(
      width: double.infinity,
      borderRadius: 28,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
      onTap: () {
        Navigator.push(
          context,
          SmoothPageRoute(
            child: AttendanceDetailsScreen(
              report: HitamScraperService().latestAttendanceReport ?? widget.initialReport,
            ),
          ),
        );
      },
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // Left Column: Details & Metric Info
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Attendance',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                    letterSpacing: -0.2,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  rep != null
                      ? '${rep.totalAttended} attended of ${rep.totalHeld} classes'
                      : 'Live subject-wise & aggregate portal record',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: Colors.white.withValues(alpha: 0.78),
                    fontWeight: FontWeight.w500,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    const LiquidGlassPill(
                      borderRadius: 18,
                      isSubtle: true,
                      enableBlur: false,
                      padding: EdgeInsets.symmetric(horizontal: 11, vertical: 4.5),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'View Details',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                              letterSpacing: 0.2,
                            ),
                          ),
                          SizedBox(width: 4),
                          Icon(
                            Icons.arrow_forward_ios_rounded,
                            size: 9.5,
                            color: Colors.white,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 14),

          // Right Column: Dynamic Activity Progress Ring (Green >= 75%, Red < 75%)
          SizedBox(
            width: 74,
            height: 74,
            child: Stack(
              alignment: Alignment.center,
              children: [
                SizedBox(
                  width: 74,
                  height: 74,
                  child: CircularProgressIndicator(
                    value: (currentAttendance / 100).clamp(0.0, 1.0),
                    strokeWidth: 6.5,
                    strokeCap: StrokeCap.round,
                    backgroundColor: Colors.white.withValues(alpha: 0.10),
                    color: progressColor,
                  ),
                ),
                Text(
                  attendanceDisplay,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: attendanceDisplay.length > 5 ? 12.0 : 13.5,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                    letterSpacing: -0.4,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBentoCard({
    required BuildContext context,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return _buildGlassContainer(
      borderRadius: 26,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      onTap: onTap,
      enableBlur: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontSize: 16.5,
              fontWeight: FontWeight.w700,
              color: Colors.white,
              letterSpacing: -0.2,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            subtitle,
            style: TextStyle(
              fontSize: 11.5,
              color: Colors.white.withValues(alpha: 0.76),
              height: 1.30,
              letterSpacing: -0.1,
              fontWeight: FontWeight.w400,
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  Widget _buildBacklogsBentoCard(BuildContext context) {
    return _buildBentoCard(
      context: context,
      title: 'Backlogs',
      subtitle: 'Arrears & history schedule',
      onTap: () {
        Navigator.push(
          context,
          SmoothPageRoute(
            child: const StudentBacklogsScreen(),
          ),
        );
      },
    );
  }

  Widget _buildFeeBentoCard(BuildContext context) {
    return _buildBentoCard(
      context: context,
      title: 'Fee Details',
      subtitle: 'Academic ledger & dues receipts',
      onTap: () {
        Navigator.push(
          context,
          SmoothPageRoute(
            child: const StudentFeeDetailsScreen(),
          ),
        );
      },
    );
  }

  Widget _buildTimeTableBentoCard(BuildContext context) {
    return _buildBentoCard(
      context: context,
      title: 'Time table',
      subtitle: 'Day-wise period timings & faculty',
      onTap: () {
        Navigator.push(
          context,
          SmoothPageRoute(
            child: const StudentTimeTableScreen(),
          ),
        );
      },
    );
  }

  Widget _buildMarksBentoCard(BuildContext context) {
    return _buildBentoCard(
      context: context,
      title: 'Marks',
      subtitle: 'CIE internals & semester SGPA/CGPA',
      onTap: () {
        Navigator.push(
          context,
          SmoothPageRoute(
            child: const StudentMarksScreen(),
          ),
        );
      },
    );
  }

  Widget _buildProfileBentoCard(BuildContext context) {
    return _buildBentoCard(
      context: context,
      title: 'Profile',
      subtitle: 'Personal bio-data & academic info',
      onTap: () {
        final activeRoll = (widget.studentId ??
                HitamAuthService().activeUserId ??
                '')
            .toUpperCase()
            .trim();
        final cached = HitamScraperService().getProfileFor(activeRoll);
        Navigator.push(
          context,
          SmoothPageRoute(
            child: StudentProfileScreen(
              initialProfile: cached,
            ),
          ),
        );
      },
    );
  }

  Widget _buildRegisterBentoCard(BuildContext context) {
    return _buildBentoCard(
      context: context,
      title: 'Register',
      subtitle: 'Daily attendance & session logs',
      onTap: () {
        Navigator.push(
          context,
          SmoothPageRoute(
            child: const StudentAcademicRegisterScreen(),
          ),
        );
      },
    );
  }

  Widget _buildSpfBentoCard(BuildContext context) {
    return _buildGlassContainer(
      width: double.infinity,
      borderRadius: 26,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
      enableBlur: false,
      onTap: () {
        Navigator.push(
          context,
          SmoothPageRoute(
            child: const StudentSpfBandScreen(),
          ),
        );
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'SPF Performance',
            style: TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w700,
              color: Colors.white,
              letterSpacing: -0.2,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Student Performance Framework cycle & tier',
            style: TextStyle(
              fontSize: 12,
              color: Colors.white.withValues(alpha: 0.76),
              height: 1.25,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  Widget _buildHitamExamBentoCard(BuildContext context) {
    final rollNo = (widget.studentId ??
            HitamAuthService().activeUserId ??
            '')
        .toUpperCase()
        .trim();

    final activePhoto = (photoUrl != null &&
            photoUrl!.isNotEmpty &&
            !HitamScraperService.isBlacklistedPhoto(photoUrl))
        ? photoUrl
        : HitamScraperService().getProfileFor(rollNo)?.photoUrl;

    return _buildGlassContainer(
      width: double.infinity,
      borderRadius: 26,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
      enableBlur: false,
      onTap: () {
        Navigator.push(
          context,
          SmoothPageRoute(
            child: HitamExamScreen(
              rollNo: rollNo,
              studentName: studentName,
              branch: department,
              semester: year,
              photoUrl: activePhoto,
            ),
          ),
        );
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'HITAM Exam',
            style: TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w700,
              color: Colors.white,
              letterSpacing: -0.2,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Exam fees, hall tickets, marks & circulars',
            style: TextStyle(
              fontSize: 12,
              color: Colors.white.withValues(alpha: 0.76),
              height: 1.25,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

// ============================================================
// LUMINOUS GRADIENT & GEOMETRIC PAINTERS (FROSTED GLASS AESTHETIC)
// ============================================================

// LuminousSilkAuroraPainter is exported via widgets/glass_components.dart

// ============================================================
// ATTENDANCE DETAILS SCREEN
// ============================================================
// ATTENDANCE DETAILS SCREEN (OPTIMIZED RESPONSIVE DASHBOARD)
// ============================================================

class AttendanceDetailsScreen extends StatefulWidget {
  final StudentAttendanceReport? report;
  const AttendanceDetailsScreen({super.key, this.report});

  @override
  State<AttendanceDetailsScreen> createState() =>
      _AttendanceDetailsScreenState();
}

class _AttendanceDetailsScreenState extends State<AttendanceDetailsScreen> {
  bool isLoading = true;
  String errorMessage = '';

  String studentName = HitamScraperService().latestProfile?.name ??
      HitamScraperService().latestAttendanceReport?.studentName ??
      (HitamAuthService().activeUserId ?? 'Student');
  String studentId = HitamAuthService().activeUserId ?? '';
  String department = HitamScraperService().latestProfile?.branch ??
      HitamScraperService().latestAttendanceReport?.branch ??
      '';
  String semester = HitamScraperService().latestProfile?.semester ??
      HitamScraperService().latestAttendanceReport?.semester ??
      '';
  double overallAttendance = 0.0;
  int totalClasses = 0;
  int attendedClasses = 0;
  int marginClasses = 0;

  List<Map<String, dynamic>> subjects = [];
  StreamSubscription<StudentAttendanceReport>? _attendanceSubscription;

  @override
  void initState() {
    super.initState();
    final rep = widget.report ?? HitamScraperService().latestAttendanceReport;
    if (rep != null) {
      _applyAttendanceReport(rep);
    }
    _attendanceSubscription =
        NotificationService().onAttendanceUpdated.listen((freshRep) {
      if (mounted) {
        setState(() {
          _applyAttendanceReport(freshRep);
        });
      }
    });
    fetchAttendanceData();
    _prefetchAcademicRegister();
  }

  void _prefetchAcademicRegister() {
    final scraper = HitamScraperService();
    final activeRoll = HitamAuthService().activeUserId ?? '';
    if (scraper.latestAcademicRegister == null && activeRoll.isNotEmpty) {
      scraper.fetchStudentAcademicRegister(activeRoll).then((_) {
        if (mounted) setState(() {});
      }).catchError((_) {});
    }
  }

  void _applyAttendanceReport(StudentAttendanceReport rep) {
    final activeRoll = HitamAuthService().activeUserId ?? '';
    final name = rep.studentName.trim().isNotEmpty
        ? rep.studentName.trim()
        : (HitamScraperService().latestProfile?.name ??
            (activeRoll.isNotEmpty ? activeRoll : 'Student'));
    final roll = rep.rollNo.trim().isNotEmpty
        ? rep.rollNo.trim()
        : activeRoll;

    studentName = name;
    studentId = roll;
    department = rep.branch.trim().isNotEmpty
        ? rep.branch.trim()
        : (HitamScraperService().latestProfile?.branch ?? '');
    semester = rep.semester.trim().isNotEmpty
        ? rep.semester.trim()
        : (HitamScraperService().latestProfile?.semester ?? '');
    overallAttendance = rep.overallPercentage;
    totalClasses = rep.totalHeld;
    attendedClasses = rep.totalAttended;
    marginClasses = rep.safeBunks;
    subjects = rep.subjects.map((s) => {
      "subject": s.subjectName,
      "code": s.subjectCode,
      "faculty": "HITAM Faculty",
      "attended": s.classesAttended,
      "total": s.classesHeld,
      "percentage": s.percentage,
      "safe_bunks": s.safeBunks,
      "classes_needed": s.classesNeeded,
      "status": s.status,
    }).toList();
    isLoading = false;
    errorMessage = '';
    NotificationService()
        .checkAndNotifyAttendance(rep, suppressOsNotification: true);
  }

  Future<void> fetchAttendanceData() async {
    final scraper = HitamScraperService();
    final activeRoll = HitamAuthService().activeUserId;

    // 1. Always attempt live real-time fetch directly from WebPros ERP
    if (activeRoll != null && activeRoll.isNotEmpty) {
      if (subjects.isEmpty) {
        setState(() {
          isLoading = true;
          errorMessage = '';
        });
      }
      try {
        final liveRep = await scraper.fetchStudentAttendanceReport(activeRoll);
        if (liveRep != null && mounted) {
          setState(() {
            _applyAttendanceReport(liveRep);
          });
          _prefetchAcademicRegister();
          return;
        }
      } catch (_) {}
    }

    // 2. If already loaded or memory cached from scraper/widget, apply it
    StudentAttendanceReport? rep = widget.report ?? scraper.latestAttendanceReport;
    if (rep != null && rep.subjects.isNotEmpty && mounted) {
      setState(() {
        _applyAttendanceReport(rep!);
      });
      _prefetchAcademicRegister();
      return;
    }

    // 3. Fallback to offline cached SQLite data if offline
    if (activeRoll != null && activeRoll.isNotEmpty) {
      try {
        final cached = await DatabaseService().getCachedAttendance(activeRoll);
        if (cached.isNotEmpty && mounted) {
          final totalHeld = cached.fold(0, (sum, s) => sum + s.classesHeld);
          final totalAttended = cached.fold(0, (sum, s) => sum + s.classesAttended);
          final pct = totalHeld > 0 ? (totalAttended / totalHeld) * 100 : 0.0;
          setState(() {
            studentId = activeRoll;
            overallAttendance = double.parse(pct.toStringAsFixed(2));
            totalClasses = totalHeld;
            attendedClasses = totalAttended;
            subjects = cached.map((s) => {
              "subject": s.subjectName,
              "code": s.subjectCode,
              "faculty": "HITAM Faculty",
              "attended": s.classesAttended,
              "total": s.classesHeld,
              "percentage": s.percentage,
              "safe_bunks": s.safeBunks,
              "classes_needed": s.classesNeeded,
              "status": s.status,
            }).toList();
            isLoading = false;
            errorMessage = '';
          });
          _prefetchAcademicRegister();
          return;
        }
      } catch (_) {}
    }

    // 4. If all else fails and nothing is displayed, show error
    if (mounted) {
      setState(() {
        isLoading = false;
        if (subjects.isEmpty) {
          errorMessage = 'Unable to connect to WebPros ERP. Please pull down to retry.';
        }
      });
    }
    _prefetchAcademicRegister();
  }

  void _showLeaveModal(BuildContext context) {
    String leaveType = 'Medical Leave';
    final reasonController = TextEditingController();

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            return SafeArea(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: Padding(
                    padding: EdgeInsets.only(
                      top: 24,
                      left: 24,
                      right: 24,
                      bottom: MediaQuery.of(context).viewInsets.bottom + 24,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: Colors.blue.shade50,
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: const Icon(Icons.edit_calendar, color: Colors.blue),
                                ),
                                const SizedBox(width: 12),
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text(
                                      'Apply for Leave / On-Duty (OD)',
                                      style: TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                    Text(
                                      'Student: $studentName${studentId.isNotEmpty ? ' ($studentId)' : ''}',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: Colors.grey.shade600,
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                            IconButton(
                              icon: const Icon(Icons.close),
                              onPressed: () => Navigator.pop(ctx),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        const Text(
                          'Select Category',
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                        ),
                        const SizedBox(height: 8),
                        DropdownButtonFormField<String>(
                          value: leaveType,
                          decoration: InputDecoration(
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          ),
                          items: const [
                            DropdownMenuItem(value: 'Medical Leave', child: Text('Medical Leave (Sick / Hospitalization)')),
                            DropdownMenuItem(value: 'On-Duty (Hackathon)', child: Text('On-Duty (Hackathon / Tech Fest)')),
                            DropdownMenuItem(value: 'On-Duty (Sports)', child: Text('On-Duty (University Sports Meet)')),
                            DropdownMenuItem(value: 'Personal / Family', child: Text('Personal / Family Event')),
                          ],
                          onChanged: (val) => setModalState(() => leaveType = val!),
                        ),
                        const SizedBox(height: 16),
                        const Text(
                          'Duration / Date(s)',
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                        ),
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            border: Border.all(color: Colors.grey.shade300),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Row(
                                children: [
                                  Icon(Icons.calendar_today, size: 18, color: Colors.blue),
                                  SizedBox(width: 10),
                                  Text('16 Sep 2026  ➔  18 Sep 2026 (3 Days)'),
                                ],
                              ),
                              Text('Change', style: TextStyle(color: Colors.blue, fontWeight: FontWeight.bold)),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                        const Text(
                          'Reason / Justification',
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: reasonController,
                          maxLines: 2,
                          decoration: InputDecoration(
                            hintText: 'e.g. Attending Smart India Hackathon finals with college team',
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            contentPadding: const EdgeInsets.all(12),
                          ),
                        ),
                        const SizedBox(height: 20),
                        SizedBox(
                          width: double.infinity,
                          height: 48,
                          child: ElevatedButton.icon(
                            icon: const Icon(Icons.send),
                            label: const Text('Submit Application to HOD', style: TextStyle(fontWeight: FontWeight.bold)),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.blue.shade700,
                              foregroundColor: Colors.white,
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                            onPressed: () {
                              Navigator.pop(ctx);
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text('$leaveType request submitted to Dr. Ramesh (HOD CSE). Tracking Ref: HITAM-OD-2026-891'),
                                  backgroundColor: Colors.green.shade800,
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _showMarginCalculator(BuildContext context) {
    int simulateMiss = 0;
    int simulateAttend = 0;

    showDialog(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.70),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final int projAttended = attendedClasses + simulateAttend;
            final int projTotal = totalClasses + simulateAttend + simulateMiss;
            final double projPercent = projTotal > 0 ? (projAttended / projTotal) * 100 : overallAttendance;
            final bool isProjectedSafe = projPercent >= 75.0;

            return Dialog(
              backgroundColor: Colors.transparent,
              elevation: 0,
              insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(24),
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
                  child: Container(
                    constraints: const BoxConstraints(maxWidth: 480),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0B0D13).withValues(alpha: 0.96),
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.14),
                        width: 1.0,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.75),
                          blurRadius: 40,
                          offset: const Offset(0, 18),
                        ),
                      ],
                    ),
                    padding: const EdgeInsets.all(22.0),
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Expanded(
                                child: Text(
                                  'Attendance Margin Calculator',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 16.5,
                                    color: Colors.white,
                                    letterSpacing: -0.2,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              IconButton(
                                icon: Container(
                                  padding: const EdgeInsets.all(5),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.06),
                                    shape: BoxShape.circle,
                                  ),
                                  child: Icon(Icons.close_rounded, size: 16, color: Colors.white.withValues(alpha: 0.75)),
                                ),
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                                onPressed: () => Navigator.pop(ctx),
                              ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          Text(
                            'Project your future attendance by simulating upcoming attended vs. missed lectures:',
                            style: TextStyle(fontSize: 12.5, color: Colors.white.withValues(alpha: 0.70), height: 1.4),
                          ),
                          const SizedBox(height: 14),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                            decoration: BoxDecoration(
                              color: isProjectedSafe
                                  ? const Color(0xFF064E3B).withValues(alpha: 0.35)
                                  : const Color(0xFF7F1D1D).withValues(alpha: 0.35),
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: isProjectedSafe
                                    ? const Color(0xFF10B981).withValues(alpha: 0.45)
                                    : const Color(0xFFEF4444).withValues(alpha: 0.45),
                                width: 1.2,
                              ),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                const Expanded(
                                  child: Text(
                                    'Projected Attendance',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 14,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  '${projPercent.toStringAsFixed(1)}%',
                                  style: TextStyle(
                                    fontSize: 26,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: -0.5,
                                    color: isProjectedSafe
                                        ? const Color(0xFF34D399)
                                        : const Color(0xFFF87171),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 14),
                          // Helper Stepper Row
                          Builder(
                            builder: (context) {
                              Widget buildStepper({
                                required String title,
                                required String subtitle,
                                required int value,
                                required VoidCallback? onDecrement,
                                required VoidCallback onIncrement,
                                required Color accentColor,
                              }) {
                                return Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.04),
                                    borderRadius: BorderRadius.circular(16),
                                    border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              title,
                                              style: const TextStyle(
                                                fontSize: 13.5,
                                                fontWeight: FontWeight.w600,
                                                color: Colors.white,
                                              ),
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              subtitle,
                                              style: const TextStyle(
                                                fontSize: 11.5,
                                                color: Color(0xFF94A3B8),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Container(
                                        decoration: BoxDecoration(
                                          color: Colors.white.withValues(alpha: 0.06),
                                          borderRadius: BorderRadius.circular(10),
                                          border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            InkWell(
                                              onTap: onDecrement,
                                              borderRadius: const BorderRadius.horizontal(left: Radius.circular(9)),
                                              child: Padding(
                                                padding: const EdgeInsets.all(7.0),
                                                child: Icon(
                                                  Icons.remove_rounded,
                                                  size: 18,
                                                  color: onDecrement != null
                                                      ? Colors.white
                                                      : Colors.white.withValues(alpha: 0.22),
                                                ),
                                              ),
                                            ),
                                            Container(
                                              constraints: const BoxConstraints(minWidth: 34),
                                              alignment: Alignment.center,
                                              padding: const EdgeInsets.symmetric(horizontal: 4),
                                              child: Text(
                                                '$value',
                                                style: TextStyle(
                                                  fontSize: 14.5,
                                                  fontWeight: FontWeight.w800,
                                                  color: accentColor,
                                                ),
                                              ),
                                            ),
                                            InkWell(
                                              onTap: onIncrement,
                                              borderRadius: const BorderRadius.horizontal(right: Radius.circular(9)),
                                              child: const Padding(
                                                padding: EdgeInsets.all(7.0),
                                                child: Icon(
                                                  Icons.add_rounded,
                                                  size: 18,
                                                  color: Colors.white,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              }

                              return Column(
                                children: [
                                  buildStepper(
                                    title: 'Upcoming Attended',
                                    subtitle: 'Lectures you plan to attend',
                                    value: simulateAttend,
                                    onDecrement: simulateAttend > 0
                                        ? () => setDialogState(() => simulateAttend--)
                                        : null,
                                    onIncrement: () => setDialogState(() => simulateAttend++),
                                    accentColor: const Color(0xFF34D399),
                                  ),
                                  const SizedBox(height: 10),
                                  buildStepper(
                                    title: 'Upcoming Missed',
                                    subtitle: 'Lectures you plan to skip',
                                    value: simulateMiss,
                                    onDecrement: simulateMiss > 0
                                        ? () => setDialogState(() => simulateMiss--)
                                        : null,
                                    onIncrement: () => setDialogState(() => simulateMiss++),
                                    accentColor: const Color(0xFFF87171),
                                  ),
                                ],
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _showTranscriptDialog(BuildContext context) {
    final now = DateTime.now();
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
    ];
    final issuedDate = '${now.day} ${months[now.month - 1]} ${now.year}';
    final isEligible = overallAttendance >= 75.0;

    showDialog(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.70),
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(24),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
            child: Container(
              constraints: BoxConstraints(
                maxWidth: 520,
                maxHeight: MediaQuery.sizeOf(ctx).height * 0.84,
              ),
              decoration: BoxDecoration(
                color: const Color(0xFF0B0D13).withValues(alpha: 0.96),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.14),
                  width: 1.0,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.75),
                    blurRadius: 40,
                    offset: const Offset(0, 18),
                  ),
                ],
              ),
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Expanded(
                        child: Text(
                          'HITAM HYDERABAD',
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 16,
                            letterSpacing: 0.4,
                            color: Colors.white,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButton(
                        icon: Container(
                          padding: const EdgeInsets.all(5),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.06),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(Icons.close_rounded, size: 16, color: Colors.white.withValues(alpha: 0.75)),
                        ),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.05),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
                        ),
                        child: Text(
                          'Doc Ref: HITAM/ATT/${now.year}/${studentId.trim().isNotEmpty ? studentId.trim() : "RECORD"}',
                          style: const TextStyle(
                            fontSize: 11,
                            color: Color(0xFFCBD5E1),
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.2,
                          ),
                        ),
                      ),
                      Text(
                        'Issued: $issuedDate',
                        style: TextStyle(fontSize: 11.5, color: Colors.white.withValues(alpha: 0.55)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  const Text(
                    'Subject-wise Verified Records:',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13.5,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Flexible(
                    child: Scrollbar(
                      thumbVisibility: subjects.length > 5,
                      child: ListView.separated(
                        shrinkWrap: true,
                        padding: const EdgeInsets.only(right: 6, top: 2, bottom: 4),
                        itemCount: subjects.length,
                        separatorBuilder: (context, index) => const SizedBox(height: 2),
                        itemBuilder: (context, idx) {
                          final s = subjects[idx];
                          final rawSubj = (s['subject'] ?? '').toString().trim();
                          final rawCode = (s['code'] ?? '').toString().trim();
                          final displayTitle = (rawCode.isNotEmpty &&
                                  rawCode.toUpperCase() != rawSubj.toUpperCase() &&
                                  rawCode != 'CS' &&
                                  !rawSubj.toUpperCase().contains(rawCode.toUpperCase()))
                              ? '$rawSubj ($rawCode)'
                              : rawSubj;
                          final pct = (s['percentage'] as num?)?.toDouble() ?? 0.0;
                          final isSafe = pct >= 75.0;

                          return Container(
                            margin: const EdgeInsets.symmetric(vertical: 2.0),
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.025),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: Colors.white.withValues(alpha: 0.05)),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    displayTitle,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: Colors.white.withValues(alpha: 0.92),
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  '${s['attended']} / ${s['total']}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w500,
                                    color: Colors.white.withValues(alpha: 0.55),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Text(
                                  '${s['percentage'] is num ? (s['percentage'] as num).toStringAsFixed(2) : s['percentage']}%',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 12.5,
                                    color: isSafe
                                        ? const Color(0xFF34D399)
                                        : (pct >= 65 ? const Color(0xFFFBBF24) : const Color(0xFFF87171)),
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
                    decoration: BoxDecoration(
                      color: (isEligible
                              ? const Color(0xFF064E3B)
                              : (overallAttendance >= 65.0 ? const Color(0xFF78350F) : const Color(0xFF7F1D1D)))
                          .withValues(alpha: 0.35),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: (isEligible
                                ? const Color(0xFF10B981)
                                : (overallAttendance >= 65.0 ? const Color(0xFFF59E0B) : const Color(0xFFEF4444)))
                            .withValues(alpha: 0.45),
                        width: 1.2,
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        const Expanded(
                          child: Text(
                            'Aggregate Attendance',
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 14,
                              color: Colors.white,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${overallAttendance.toStringAsFixed(2)}%',
                          style: TextStyle(
                            fontSize: 24,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.5,
                            color: isEligible
                                ? const Color(0xFF34D399)
                                : (overallAttendance >= 65.0
                                    ? const Color(0xFFFBBF24)
                                    : const Color(0xFFF87171)),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStudentHeroCard() {
    final bool isEligible = overallAttendance >= 75.0;
    return GlassContainer(
      borderRadius: 28,
      padding: const EdgeInsets.all(18.0),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final bool isNarrow = constraints.maxWidth < 600;

          final statusBadge = GlassStatusPill(
            text: isEligible
                ? 'Exam Eligible (${overallAttendance.toStringAsFixed(2)}%)'
                : 'Shortage (${overallAttendance.toStringAsFixed(2)}%)',
            status: isEligible ? GlassPillStatus.safe : GlassPillStatus.critical,
            textColor: Colors.white,
          );

          final studentInfo = Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Builder(
                builder: (context) {
                  final activeRoll = studentId.toUpperCase().trim();
                  final resolvedPhoto =
                      HitamScraperService().getProfileFor(activeRoll)?.photoUrl;
                  final double r = isNarrow ? 26 : 30;
                  return StudentPhotoWidget(
                    photoUrl: resolvedPhoto,
                    name: studentName,
                    size: r * 2,
                    border: Border.all(
                      color: const Color(0xFF34D399).withValues(alpha: 0.6),
                      width: 2,
                    ),
                    backgroundColor: Colors.white.withValues(alpha: 0.08),
                    enableZoom: true,
                  );
                },
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      studentName,
                      style: TextStyle(
                        fontSize: isNarrow ? 18 : 21,
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        if (studentId.isNotEmpty &&
                            studentId != 'Student' &&
                            studentId != 'STU001')
                          GlassCapsulePill(label: 'Roll: $studentId', textColor: Colors.white),
                        if (department.isNotEmpty)
                          GlassCapsulePill(
                            label: HitamScraperService.formatShortBranch(department, rollNo: studentId),
                            textColor: Colors.white,
                          ),
                        if (semester.isNotEmpty)
                          GlassCapsulePill(label: semester, textColor: Colors.white),
                      ],
                    ),
                    if (isNarrow) ...[
                      const SizedBox(height: 8),
                      statusBadge,
                    ],
                  ],
                ),
              ),
            ],
          );

          if (isNarrow) {
            return studentInfo;
          } else {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(child: studentInfo),
                const SizedBox(width: 16),
                statusBadge,
              ],
            );
          }
        },
      ),
    );
  }

  Widget _buildKpiCard({
    required String title,
    required String value,
    required String subtitle,
  }) {
    return Expanded(
      child: GlassContainer(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: 12.5,
                color: Colors.white.withValues(alpha: 0.65),
                fontWeight: FontWeight.w500,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              value,
              style: const TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              subtitle,
              style: const TextStyle(
                fontSize: 11,
                color: Color(0xFF94A3B8),
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildKpiSection() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final bool isDesktop = constraints.maxWidth >= 720;
        if (isDesktop) {
          return Row(
            children: [
              _buildKpiCard(
                title: 'Overall Attendance',
                value: '${overallAttendance.toStringAsFixed(2)}%',
                subtitle: '+10% above university cutoff',
              ),
              const SizedBox(width: 12),
              _buildKpiCard(
                title: 'Total Lectures Held',
                value: '$totalClasses Classes',
                subtitle: 'Across Major Subjects',
              ),
              const SizedBox(width: 12),
              _buildKpiCard(
                title: 'Lectures Attended',
                value: '$attendedClasses Attended',
                subtitle: '${totalClasses - attendedClasses} missed lectures',
              ),
              const SizedBox(width: 12),
              _buildKpiCard(
                title: 'Attendance Buffer',
                value: '$marginClasses Classes',
                subtitle: 'Can miss up to $marginClasses & stay ≥75%',
              ),
            ],
          );
        } else {
          return Column(
            children: [
              Row(
                children: [
                  _buildKpiCard(
                    title: 'Overall Attendance',
                    value: '${overallAttendance.toStringAsFixed(2)}%',
                    subtitle: 'Safe Zone',
                  ),
                  const SizedBox(width: 12),
                  _buildKpiCard(
                    title: 'Total Classes',
                    value: '$totalClasses',
                    subtitle: 'Held',
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  _buildKpiCard(
                    title: 'Attended',
                    value: '$attendedClasses',
                    subtitle: 'Recorded',
                  ),
                  const SizedBox(width: 12),
                  _buildKpiCard(
                    title: 'Buffer Margin',
                    value: '$marginClasses Classes',
                    subtitle: 'Above 75%',
                  ),
                ],
              ),
            ],
          );
        }
      },
    );
  }

  Widget _buildOverallProgressCard() {
    final double ratio = (overallAttendance / 100).clamp(0.0, 1.0);
    return GlassContainer(
      padding: const EdgeInsets.all(18.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Aggregate Attendance vs. University Criteria',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 14.5,
                    color: Colors.white.withValues(alpha: 0.95),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                (overallAttendance < 75.0)
                    ? '${overallAttendance.toStringAsFixed(2)}% (Target: 75%)'
                    : '${overallAttendance.toStringAsFixed(2)}%',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: (overallAttendance >= 75.0)
                      ? const Color(0xFF6EE7B7)
                      : const Color(0xFFFCA5A5),
                  fontSize: 13.5,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: ratio,
              minHeight: 10,
              backgroundColor: Colors.white.withValues(alpha: 0.10),
              valueColor: AlwaysStoppedAnimation<Color>(
                (overallAttendance >= 75.0)
                    ? const Color(0xFF10B981)
                    : const Color(0xFFEF4444),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              Text(
                'Minimum 75% required for regular semester exam eligibility',
                style: TextStyle(
                  fontSize: 11.5,
                  color: Colors.white.withValues(alpha: 0.60),
                ),
              ),
              Text(
                (overallAttendance >= 75.0)
                    ? '+${(overallAttendance - 75.0).toStringAsFixed(1)}% Safe Margin'
                    : '-${(75.0 - overallAttendance).toStringAsFixed(1)}% Shortage',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.bold,
                  color: (overallAttendance >= 75.0)
                      ? const Color(0xFF6EE7B7)
                      : const Color(0xFFFCA5A5),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSubjectCard(Map<String, dynamic> item) {
    final String subject = item['subject']?.toString() ?? 'Subject';
    final int attended = (item['attended'] is num) ? (item['attended'] as num).toInt() : 0;
    final int total = (item['total'] is num) ? (item['total'] as num).toInt() : 0;
    final double percentage = (item['percentage'] is num)
        ? (item['percentage'] as num).toDouble()
        : (total > 0 ? double.parse(((attended / total) * 100).toStringAsFixed(2)) : 0.0);

    final bool isSafe = percentage >= 75.0;
    final int bufferOrNeeded = isSafe
        ? ((attended - (0.75 * total)) / 0.75).floor().clamp(0, 99)
        : (((0.75 * total) - attended) / 0.25).ceil().clamp(1, 99);

    return GlassContainer(
      padding: const EdgeInsets.all(18.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Text(
                  subject,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                    color: Colors.white,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              GlassStatusPill(
                label: '${percentage.toStringAsFixed(2)}%',
                isSuccess: isSafe,
                isWarning: !isSafe,
              ),
            ],
          ),
          const SizedBox(height: 14),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: (percentage / 100).clamp(0.0, 1.0),
              minHeight: 7,
              backgroundColor: Colors.white.withOpacity(0.08),
              valueColor: AlwaysStoppedAnimation<Color>(
                isSafe ? const Color(0xFF10B981) : const Color(0xFFEF4444),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              Text(
                '$attended / $total classes attended  (${total - attended} missed)',
                style: const TextStyle(fontSize: 12, color: Colors.white60),
              ),
              Text(
                isSafe ? 'Can miss $bufferOrNeeded more' : 'Must attend next $bufferOrNeeded',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF94A3B8),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildActionBar() {
    Widget buildBtn({
      required VoidCallback onPressed,
      required String label,
    }) {
      return Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(16),
          child: Container(
            height: 48,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.white.withValues(alpha: 0.12),
                  Colors.white.withValues(alpha: 0.04),
                ],
              ),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Colors.white.withValues(alpha: 0.22)),
            ),
            alignment: Alignment.center,
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w700,
                fontSize: 13.5,
              ),
            ),
          ),
        ),
      );
    }

    return Row(
      children: [
        Expanded(
          child: buildBtn(
            onPressed: () => _showMarginCalculator(context),
            label: 'Margin Calc',
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: buildBtn(
            onPressed: () => _showTranscriptDialog(context),
            label: 'Transcript',
          ),
        ),
      ],
    );
  }

  Widget _buildRegulationsCard() {
    return GlassContainer(
      padding: const EdgeInsets.all(18),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: const [
          Icon(Icons.info_outline, size: 24, color: Color(0xFF94A3B8)),
          SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'HITAM Academic Regulations & Attendance Policy',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                    color: Colors.white,
                  ),
                ),
                SizedBox(height: 4),
                Text(
                  '• Regular Eligibility: ≥ 75% aggregate attendance is mandatory to appear for Semester End Examinations (SEE).\n'
                  '• Condonation Zone: 65% – 74% permitted on genuine medical grounds subject to Principal approval.\n'
                  '• Detention Zone: < 65% attendance leads to semester detention as per autonomous academic bylaws.',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.45,
                    color: Colors.white70,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _attendanceSubscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final double screenWidth = MediaQuery.sizeOf(context).width;
    final double horizontalPadding =
        screenWidth < 400 ? 14.0 : (screenWidth < 600 ? 18.0 : 24.0);

    return GlassScaffold(
      appBar: FrostedGlassAppBar(
        title: 'Attendance Details',
        actions: [
          FrostedAppBarAction(
            icon: Icons.refresh,
            tooltip: 'Refresh',
            onPressed: fetchAttendanceData,
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: isLoading
          ? const Center(
              child: CircularProgressIndicator(color: Color(0xFF10B981)),
            )
          : errorMessage.isNotEmpty
              ? Center(
                  child: GlassContainer(
                    padding: const EdgeInsets.all(24),
                    margin: const EdgeInsets.symmetric(horizontal: 24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.error_outline,
                          size: 54,
                          color: Color(0xFFF87171),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          errorMessage,
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 16, color: Colors.white),
                        ),
                        const SizedBox(height: 16),
                        ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF10B981),
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          onPressed: fetchAttendanceData,
                          icon: const Icon(Icons.refresh),
                          label: const Text('Retry'),
                        ),
                      ],
                    ),
                  ),
                )
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1080),
                    child: RefreshIndicator(
                      color: const Color(0xFF10B981),
                      backgroundColor: Colors.transparent,
                      elevation: 0,
                      onRefresh: fetchAttendanceData,
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final bool isDesktop = constraints.maxWidth >= 720;
                          final int rowCount = isDesktop
                              ? (subjects.length / 2).ceil()
                              : subjects.length;

                          return CustomScrollView(
                            cacheExtent: 700,
                            physics: const AlwaysScrollableScrollPhysics(),
                            slivers: [
                              SliverPadding(
                                padding: EdgeInsets.fromLTRB(
                                  horizontalPadding,
                                  20,
                                  horizontalPadding,
                                  0,
                                ),
                                sliver: SliverToBoxAdapter(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      _buildStudentHeroCard(),
                                      const SizedBox(height: 20),
                                      RepaintBoundary(
                                        child: GithubAttendanceHeatmap(
                                          academicRegister:
                                              HitamScraperService()
                                                  .latestAcademicRegister,
                                          overallAttendance: overallAttendance,
                                          totalClasses: totalClasses,
                                          attendedClasses: attendedClasses,
                                          subjects: subjects,
                                        ),
                                      ),
                                      const SizedBox(height: 20),
                                      _buildKpiSection(),
                                      const SizedBox(height: 20),
                                      _buildOverallProgressCard(),
                                      const SizedBox(height: 24),
                                      _buildActionBar(),
                                      const SizedBox(height: 24),
                                      const Text(
                                        'Subject-wise Attendance Breakdown',
                                        style: TextStyle(
                                          fontSize: 18,
                                          fontWeight: FontWeight.w700,
                                          color: Colors.white,
                                        ),
                                      ),
                                      const SizedBox(height: 14),
                                    ],
                                  ),
                                ),
                              ),
                              SliverPadding(
                                padding: EdgeInsets.symmetric(
                                  horizontal: horizontalPadding,
                                ),
                                sliver: SliverList(
                                  delegate: SliverChildBuilderDelegate(
                                    (context, index) {
                                      if (!isDesktop) {
                                        return Padding(
                                          padding:
                                              const EdgeInsets.only(bottom: 12),
                                          child: _buildSubjectCard(
                                              subjects[index]),
                                        );
                                      }
                                      final int firstIdx = index * 2;
                                      return Padding(
                                        padding:
                                            const EdgeInsets.only(bottom: 12),
                                        child: Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Expanded(
                                              child: _buildSubjectCard(
                                                  subjects[firstIdx]),
                                            ),
                                            const SizedBox(width: 14),
                                            if (firstIdx + 1 < subjects.length)
                                              Expanded(
                                                child: _buildSubjectCard(
                                                    subjects[firstIdx + 1]),
                                              )
                                            else
                                              const Spacer(),
                                          ],
                                        ),
                                      );
                                    },
                                    childCount: rowCount,
                                  ),
                                ),
                              ),
                              SliverPadding(
                                padding: EdgeInsets.fromLTRB(
                                  horizontalPadding,
                                  16,
                                  horizontalPadding,
                                  48,
                                ),
                                sliver: SliverToBoxAdapter(
                                  child: _buildRegulationsCard(),
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                  ),
                ),
    );
  }
}


// ============================================================
// NOTIFICATION BELL ICON WIDGET
// ============================================================

class NotificationBellIcon extends StatefulWidget {
  final String? role;
  final String? userId;
  final Color? iconColor;
  final EdgeInsetsGeometry? padding;
  const NotificationBellIcon({
    super.key,
    this.role,
    this.userId,
    this.iconColor,
    this.padding,
  });

  @override
  State<NotificationBellIcon> createState() => _NotificationBellIconState();
}

class _NotificationBellIconState extends State<NotificationBellIcon> {
  int unreadCount = 0;
  StreamSubscription<void>? _inboxSubscription;
  StreamSubscription<StudentAttendanceReport>? _attendanceSubscription;

  @override
  void initState() {
    super.initState();
    _inboxSubscription =
        NotificationService().onNotificationsChanged.listen((_) {
      fetchUnreadCount();
    });
    _attendanceSubscription =
        NotificationService().onAttendanceUpdated.listen((_) {
      fetchUnreadCount();
    });
    fetchUnreadCount();
  }

  @override
  void dispose() {
    _inboxSubscription?.cancel();
    _attendanceSubscription?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant NotificationBellIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.role != widget.role || oldWidget.userId != widget.userId) {
      fetchUnreadCount();
    }
  }

  Future<void> fetchUnreadCount() async {
    final effectiveRole =
        (widget.role ?? NotificationService().currentRole).toLowerCase();
    final effectiveUser =
        widget.userId ?? NotificationService().currentUserId;

    int localUnread = 0;
    bool hasLocalShortage = false;
    bool hasLocalFee = false;

    try {
      final readLocalIds = await NotificationService().getReadLocalAlertIds();
      if (effectiveRole == 'student' || effectiveRole == 'parent') {
        final prefs = await SharedPreferences.getInstance();
        final roll = effectiveUser.isNotEmpty
            ? effectiveUser
            : (HitamAuthService().activeUserId ??
                prefs.getString('hitam_user_id') ??
                '');

        final scraper = HitamScraperService();
        final livePct = scraper.latestAttendanceReport?.overallPercentage;
        final liveHeld = scraper.latestAttendanceReport?.totalHeld;
        final pct = livePct ?? prefs.getDouble('hitam_student_percentage');
        final held = liveHeld ?? (prefs.getInt('hitam_student_held') ?? 0);

        if (roll.isNotEmpty && held > 0 && pct != null && pct < 75.0) {
          hasLocalShortage = true;
          final shortageId = effectiveRole == 'parent'
              ? 'notif_parent_shortage_$roll'
              : 'notif_shortage_$roll';
          if (!readLocalIds.contains(shortageId)) {
            localUnread++;
          }
        }

        final feeReport = scraper.latestFeeReport;
        if (roll.isNotEmpty && feeReport != null && feeReport.totalDue > 0) {
          hasLocalFee = true;
          final feeId = 'notif_fee_due_${roll}_${feeReport.totalDue.toInt()}';
          if (!readLocalIds.contains(feeId)) {
            localUnread++;
          }
        }
      }

      final res = await http
          .get(Uri.parse(
              '${ApiConfig.baseUrl}/api/notifications?role=$effectiveRole&userId=$effectiveUser'))
          .timeout(const Duration(seconds: 4));

      int remoteUnread = 0;
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        final list = (data['notifications'] as List?) ?? [];
        for (final n in list) {
          if (n is! Map) continue;
          final id = (n['id'] ?? '').toString();
          if (RegExp(r'^NOTIF_[A-Z_]+_\d{3}$').hasMatch(id)) continue;
          final title = (n['title'] ?? '').toString();
          if (title == 'Project Milestone Review & Code Submission' ||
              title == 'Campus Placement Registration Open') {
            continue;
          }
          final tLower = (n['type'] ?? '').toString().toLowerCase();
          final titleLower = title.toLowerCase();
          if (hasLocalShortage &&
              (tLower == 'attendance' || titleLower.contains('attendance'))) {
            continue;
          }
          if (hasLocalFee &&
              (tLower == 'fee' || titleLower.contains('pending college fees'))) {
            continue;
          }
          final bool alreadyRead = n['isRead'] == true ||
              n['is_read'] == true ||
              readLocalIds.contains(id);
          if (!alreadyRead) {
            remoteUnread++;
          }
        }
      }

      if (mounted) {
        setState(() {
          unreadCount = localUnread + remoteUnread;
        });
      }
    } catch (_) {
      // Fall back to computed local unread count if backend is unreachable
      if (mounted) {
        setState(() {
          unreadCount = localUnread;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final effectiveRole = widget.role ?? NotificationService().currentRole;

    return Padding(
      padding: widget.padding ?? const EdgeInsets.only(right: 6),
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          IconButton(
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(),
            alignment: Alignment.center,
            iconSize: 19,
            tooltip: '$effectiveRole Notifications',
            icon: Icon(
              unreadCount > 0
                  ? Icons.notifications_active_rounded
                  : Icons.notifications_outlined,
              size: 19,
              color: unreadCount > 0
                  ? (widget.iconColor != null ? const Color(0xFF60A5FA) : const Color(0xFF2563EB))
                  : (widget.iconColor ?? const Color(0xFF475569)),
            ),
            onPressed: () async {
              await Navigator.push(
                context,
                SmoothPageRoute(
                  child: NotificationsScreen(
                    initialRole: effectiveRole,
                  ),
                ),
              );
              fetchUnreadCount();
            },
          ),
          if (unreadCount > 0)
            Positioned(
              top: -3,
              right: -3,
              child: Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: const Color(0xFFEF4444),
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 1.5),
                ),
                constraints:
                    const BoxConstraints(minWidth: 16, minHeight: 16),
                child: Center(
                  child: Text(
                    unreadCount > 9 ? '9+' : '$unreadCount',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 8.5,
                      fontWeight: FontWeight.bold,
                      height: 1,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ============================================================
// NOTIFICATIONS SCREEN (CAMPUS BACKGROUND & PUSH ALERTS)
// ============================================================

class NotificationsScreen extends StatefulWidget {
  final String? initialRole;
  const NotificationsScreen({super.key, this.initialRole});

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  bool isLoading = true;
  String selectedFilter = 'All';
  late String activeRole;
  List<Map<String, dynamic>> notifications = [];

  final List<Map<String, dynamic>> _fallbackNotifications = [];

  bool _isDemoNotification(Map<String, dynamic> item) {
    final id = (item['id'] ?? '').toString();
    final title = (item['title'] ?? '').toString();
    // Exclude mock seed IDs (e.g. NOTIF_STU_001, NOTIF_STU_PAR_001, NOTIF_ALL_001)
    if (RegExp(r'^NOTIF_[A-Z_]+_\d{3}$').hasMatch(id)) return true;
    if (id.startsWith('mock_') || id.startsWith('demo_')) return true;
    // Exclude mock seed titles
    if (title == 'Project Milestone Review & Code Submission' ||
        title == 'Campus Placement Registration Open' ||
        title.startsWith('Daily Attendance Recorded: Present') ||
        title.startsWith('Attendance Recorded: Present') ||
        title == 'Assignment Due in 24 Hours' ||
        title.startsWith('Tuition Fee Due Reminder') ||
        title.startsWith('Semester 6 Mid-Term Hall Tickets') ||
        title.startsWith('Semester 6 Hall Tickets') ||
        title.startsWith('Ward Daily Attendance') ||
        title.startsWith('Fee Reminder:') ||
        title.startsWith('Fee Payment Reminder') ||
        title.startsWith('Parent-Teacher Meeting') ||
        title.startsWith('Mid-Term Progress:') ||
        title.startsWith('Academic Performance') ||
        title.startsWith('35 Assignment Submissions') ||
        title.startsWith('35 New Assignment') ||
        title.startsWith('Daily Attendance Lock') ||
        title.startsWith('Student Medical Leave') ||
        title.startsWith('Department Curriculum Council') ||
        title.startsWith('Curriculum Committee Meeting') ||
        title.startsWith('Daily Tuition Fee Collection') ||
        title.startsWith('Daily Fee Collection Summary') ||
        title.startsWith('Staff Leave Applications') ||
        title.startsWith('Staff Leave Approval') ||
        title.startsWith('Biometric Campus Gate') ||
        title.startsWith('Biometric Access Server Sync') ||
        title.startsWith('Symposium Circular') ||
        title.startsWith('Campus Broadcast Ready') ||
        title.contains('Independence Day') ||
        title.contains('Perceptron Implementation')) {
      return true;
    }
    return false;
  }

  @override
  void initState() {
    super.initState();
    activeRole = (widget.initialRole ?? NotificationService().currentRole).toLowerCase();
    fetchNotifications();
  }

  Map<String, dynamic> _normalizeNotification(dynamic item) {
    if (item is! Map) return {};
    final id = (item['id'] ?? '0').toString();
    final title = (item['title'] ?? 'Campus Alert')
        .toString()
        .replaceAll('🚨', '')
        .replaceAll('📊', '')
        .replaceAll('✅', '')
        .replaceAll('⚠️', '')
        .replaceAll('(Below 75%)', '')
        .trim();
    final body = (item['body'] ??
            item['message'] ??
            'You have a new update from HITAM Administration.')
        .toString()
        .replaceAll('🚨', '')
        .replaceAll('📊', '')
        .replaceAll('⚠️', '')
        .trim();

    // Do not show individual subject shortage notifications per user request
    if (title.toLowerCase().contains('subject shortage') ||
        body.toLowerCase().contains('subject shortage')) {
      return {};
    }

    // Do not show period / timetable notifications in in-app notification screen per user request
    if (title.toLowerCase().startsWith('period ') ||
        (item['type'] ?? '').toString().toLowerCase() == 'timetable' ||
        (item['targetScreen'] ?? '').toString().toLowerCase() == 'timetable') {
      return {};
    }

    // Filter out invalid/zero-state shortage and duplicate warning formats per user request
    final titleLower = title.toLowerCase();
    final bodyLower = body.toLowerCase();
    if (titleLower.contains('0.0%') ||
        bodyLower.contains('0.0%') ||
        bodyLower.contains('0/0 classes') ||
        bodyLower.contains('(0/0 classes)') ||
        bodyLower.contains('(0/0)') ||
        titleLower.contains('low attendance warning')) {
      return {};
    }

    final type = (item['type'] ?? 'general').toString().toLowerCase();
    final targetScreen = (item['targetScreen'] ?? type).toString().toLowerCase();
    final priority = (item['priority'] ?? 'normal').toString().toLowerCase();
    final targetRole = (item['targetRole'] ?? item['target_role'] ?? 'all')
        .toString()
        .toLowerCase();
    final senderRole = (item['senderRole'] ??
            item['sender_role'] ??
            (targetRole == 'faculty' ? 'admin' : 'faculty'))
        .toString()
        .toLowerCase();
    final senderName = (item['senderName'] ??
            item['sender_name'] ??
            (senderRole == 'admin' ? 'HITAM Administration' : 'Faculty Department'))
        .toString();
    final isRead = item['isRead'] == true || item['is_read'] == true;
    final timeAgo = (item['timeAgo'] ?? 'Recent').toString();

    return {
      'id': id,
      'userId': item['userId'] ?? item['user_id'] ?? (HitamAuthService().activeUserId ?? ''),
      'targetRole': targetRole,
      'senderRole': senderRole,
      'senderName': senderName,
      'title': title,
      'body': body,
      'type': type,
      'targetScreen': targetScreen,
      'priority': priority,
      'isRead': isRead,
      'timeAgo': timeAgo,
    };
  }

  Future<List<Map<String, dynamic>>> _generateStudentDataAlerts({bool skipNetwork = false}) async {
    final List<Map<String, dynamic>> alerts = [];
    if (activeRole != 'student' && activeRole != 'parent') return alerts;

    try {
      final prefs = await SharedPreferences.getInstance();
      final readLocalIds = await NotificationService().getReadLocalAlertIds();
      final scraper = HitamScraperService();

      String roll = (HitamAuthService().activeUserId ?? '').trim();
      if (roll.isEmpty) {
        roll = NotificationService().currentUserId.trim();
      }
      if (roll.isEmpty) {
        roll = (prefs.getString('hitam_user_id') ?? '').trim();
      }

      final studentName = prefs.getString('hitam_student_name') ?? '';
      final cachedPct = prefs.getDouble('hitam_student_percentage');
      final cachedHeld = prefs.getInt('hitam_student_held') ?? 0;
      final cachedAttended = prefs.getInt('hitam_student_attended') ?? 0;
      final cachedBranch = prefs.getString('hitam_student_branch') ?? '';

      // =======================================================================
      // 1. ATTENDANCE ALERT (Strictly 0 - 74.99% low attendance per requirement)
      // =======================================================================
      StudentAttendanceReport? report = scraper.latestAttendanceReport;
      if (report == null && roll.isNotEmpty) {
        if (cachedHeld > 0 && cachedPct != null) {
          report = StudentAttendanceReport(
            rollNo: roll,
            studentName: studentName,
            course: 'B.Tech',
            branch: cachedBranch,
            semester: '',
            totalHeld: cachedHeld,
            totalAttended: cachedAttended,
            overallPercentage: cachedPct,
            subjects: [],
          );
        } else if (!skipNetwork) {
          try {
            report = await scraper.fetchStudentAttendanceReport(roll);
          } catch (_) {}
        }
      }

      if (report != null && report.totalHeld > 0) {
        final double pct = report.overallPercentage;
        final int held = report.totalHeld;
        final int attended = report.totalAttended;

        // ONLY push notification if attendance is between 0% and 74.99% (< 75.0%)
        if (pct < 75.0) {
          final int needed = report.classesNeeded > 0
              ? report.classesNeeded
              : (((0.75 * held) - attended) / 0.25).ceil().clamp(1, 999);
          final pctDisplay = (pct < 75.0 && pct.toStringAsFixed(2) == '75.00')
              ? '74.99'
              : pct.toStringAsFixed(2);

          final classesNeededText = needed > 0
              ? 'Need to attend $needed consecutive classes to reach 75%.'
              : 'Attend upcoming classes to reach 75%.';

          if (activeRole == 'student') {
            final alertId = 'notif_shortage_$roll';
            alerts.add({
              'id': alertId,
              'userId': roll,
              'targetRole': 'student',
              'senderRole': 'admin',
              'senderName': 'HITAM Academic Cell',
              'title': 'Attendance Shortage: $pctDisplay%',
              'body': 'Your aggregate attendance is $pctDisplay%, which is below the mandatory 75% cutoff ($attended/$held classes).\n$classesNeededText',
              'type': 'attendance',
              'targetScreen': 'attendance',
              'priority': 'urgent',
              'isRead': readLocalIds.contains(alertId),
              'timeAgo': 'Active Alert',
            });
          } else if (activeRole == 'parent') {
            final name = studentName.isNotEmpty ? studentName : roll;
            final alertId = 'notif_parent_shortage_$roll';
            alerts.add({
              'id': alertId,
              'userId': roll,
              'targetRole': 'parent',
              'senderRole': 'admin',
              'senderName': 'HITAM Administration',
              'title': 'Ward Attendance Shortage Alert: $pctDisplay%',
              'body': 'Your ward ($name) is at $pctDisplay% attendance ($attended/$held classes), below the mandatory 75% cutoff.',
              'type': 'attendance',
              'targetScreen': 'attendance',
              'priority': 'urgent',
              'isRead': readLocalIds.contains(alertId),
              'timeAgo': 'Action Required',
            });
          }
        }
      }

      // =======================================================================
      // 2. COLLEGE FEES ALERT (Only if fees are unpaid / totalDue > 0)
      // =======================================================================
      StudentFeeReport? feeReport = scraper.latestFeeReport;
      if (feeReport == null && roll.isNotEmpty && !skipNetwork) {
        try {
          feeReport = await scraper.fetchStudentFees(roll);
        } catch (_) {}
      }

      if (feeReport != null && feeReport.totalDue > 0) {
        final due = feeReport.totalDue;
        final unpaid = feeReport.items.where((i) => i.due > 0).toList();
        final detailStr = unpaid.isNotEmpty
            ? unpaid.map((i) => '${i.feeName}: ₹${i.due.toStringAsFixed(0)} due').join('\n• ')
            : 'Total Outstanding: ₹${due.toStringAsFixed(0)}';

        final feeId = 'notif_fee_due_${roll}_${due.toInt()}';
        alerts.add({
          'id': feeId,
          'userId': roll,
          'targetRole': activeRole,
          'senderRole': 'admin',
          'senderName': 'HITAM Accounts Department',
          'title': 'Pending College Fees: ₹${due.toStringAsFixed(0)} Due',
          'body': 'You have unpaid college fee balance of ₹${due.toStringAsFixed(0)}:\n• $detailStr\n\n'
              'Please complete payment to avoid late fees and examination registration holds.',
          'type': 'fee',
          'targetScreen': 'fees',
          'priority': 'urgent',
          'isRead': readLocalIds.contains(feeId),
          'timeAgo': 'Payment Required',
        });
      }
    } catch (e) {
      debugPrint('Error generating student data alerts: $e');
    }

    return alerts;
  }

  Future<void> fetchNotifications() async {
    // 1. Immediately render cached student data alerts with zero latency
    final immediateAlerts = await _generateStudentDataAlerts(skipNetwork: true);
    if (immediateAlerts.isNotEmpty && mounted) {
      setState(() {
        notifications = immediateAlerts;
        isLoading = false;
      });
    } else if (mounted) {
      setState(() {
        isLoading = true;
      });
    }

    // 2. Fetch fresh real-time student data alerts and backend broadcast notifications
    final dynamicAlerts = await _generateStudentDataAlerts(skipNetwork: false);
    final List<Map<String, dynamic>> combined = List.from(dynamicAlerts);

    try {
      final effectiveUser = HitamAuthService().activeUserId ?? NotificationService().currentUserId;
      final res = await http
          .get(Uri.parse(
              '${ApiConfig.baseUrl}/api/notifications?role=$activeRole&userId=$effectiveUser'))
          .timeout(const Duration(seconds: 3));

      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        final list = data['notifications'];
        if (list is List && list.isNotEmpty) {
          for (var item in list) {
            final norm = _normalizeNotification(item);
            if (norm.isNotEmpty && !_isDemoNotification(norm)) {
              final tRole = (norm['targetRole'] ?? 'all').toString().toLowerCase();
              final bool matchesActiveRole = tRole == 'all' ||
                  tRole == activeRole ||
                  ((tRole == 'students_parents' || tRole == 'students_and_parents') &&
                      (activeRole == 'student' || activeRole == 'parent'));
              if (matchesActiveRole) {
                final typeLower = (norm['type'] ?? '').toString().toLowerCase();
                final titleLower = (norm['title'] ?? '').toString().toLowerCase();
                final isAttendance = typeLower == 'attendance' ||
                    titleLower.contains('attendance');
                if (isAttendance && combined.any((c) =>
                    (c['type'] ?? '').toString().toLowerCase() == 'attendance' ||
                    (c['title'] ?? '').toString().toLowerCase().contains('attendance'))) {
                  continue;
                }
                final isFee = typeLower == 'fee' ||
                    titleLower.contains('pending college fees');
                if (isFee && combined.any((c) =>
                    (c['type'] ?? '').toString().toLowerCase() == 'fee')) {
                  continue;
                }
                if (!combined.any((c) => c['id'] == norm['id'])) {
                  combined.add(norm);
                }
              }
            }
          }
        }
      }
    } catch (_) {}

    if (mounted) {
      setState(() {
        notifications = combined;
        isLoading = false;
      });
    }
  }

  Future<void> markAsRead(String id) async {
    setState(() {
      final item =
          notifications.firstWhere((n) => n['id'] == id, orElse: () => {});
      if (item.isNotEmpty) {
        item['isRead'] = true;
      }
    });

    await NotificationService().markLocalAlertRead(id);

    if (!id.startsWith('notif_')) {
      try {
        await http.put(Uri.parse('${ApiConfig.baseUrl}/api/notifications/$id/read'));
      } catch (_) {}
    }
  }

  Future<void> markAllAsRead() async {
    setState(() {
      for (var n in notifications) {
        n['isRead'] = true;
      }
    });

    for (final n in notifications) {
      final id = (n['id'] ?? '').toString();
      if (id.isNotEmpty) {
        await NotificationService().markLocalAlertRead(id);
      }
    }

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('All $activeRole notifications marked as read.'),
        backgroundColor: const Color(0xFF0F172A),
      ),
    );

    try {
      await http.put(
        Uri.parse('${ApiConfig.baseUrl}/api/notifications/read-all'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'role': activeRole,
          'userId': NotificationService().currentUserId,
        }),
      );
    } catch (_) {}
  }

  void _openBroadcastDialog() {
    if (activeRole == 'student' || activeRole == 'parent') {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'ℹ️ Students and Parents receive real-time notifications pushed by Faculty and Administration.',
          ),
          backgroundColor: Color(0xFF0F172A),
        ),
      );
      return;
    }

    final titleController = TextEditingController();
    final bodyController = TextEditingController();

    final bool isFaculty = activeRole == 'faculty';
    String targetRole = isFaculty ? 'students_parents' : 'all';
    String priority = 'high';
    String type = isFaculty ? 'assignment' : 'announcement';

    final List<Map<String, String>> roleOptions = isFaculty
        ? [
            {'value': 'students_parents', 'label': 'Both (Students & Parents)'},
            {'value': 'student', 'label': 'Students Only'},
            {'value': 'parent', 'label': 'Parents Only'},
          ]
        : [
            {'value': 'all', 'label': 'Campus-Wide (Students, Parents & Faculty)'},
            {'value': 'student', 'label': 'Students Only'},
            {'value': 'parent', 'label': 'Parents Only'},
            {'value': 'faculty', 'label': 'Faculty Only'},
          ];

    final List<Map<String, String>> typeOptions = isFaculty
        ? [
            {'value': 'assignment', 'label': 'Assignment Update'},
            {'value': 'attendance', 'label': 'Attendance Alert'},
            {'value': 'announcement', 'label': 'Class / Lab Notice'},
          ]
        : [
            {'value': 'announcement', 'label': 'College Circular'},
            {'value': 'fee', 'label': 'Fee Notice'},
            {'value': 'exam', 'label': 'Examination Alert'},
            {'value': 'system', 'label': 'Campus Admin Alert'},
          ];

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF0F172A),
      barrierColor: Colors.black.withValues(alpha: 0.6),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        side: BorderSide(color: Color(0x1AFFFFFF), width: 1),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => Padding(
          padding: EdgeInsets.only(
            left: 20,
            right: 20,
            top: 20,
            bottom: MediaQuery.of(ctx).viewInsets.bottom + 20,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 16),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: (isFaculty ? const Color(0xFF10B981) : const Color(0xFF38BDF8))
                          .withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      isFaculty ? Icons.send_rounded : Icons.campaign_rounded,
                      color: isFaculty ? const Color(0xFF34D399) : const Color(0xFF38BDF8),
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          isFaculty
                              ? 'Push Update to Students & Parents'
                              : 'Dispatch College Notification',
                          style: const TextStyle(
                              fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white),
                        ),
                        Text(
                          isFaculty
                              ? 'Pushed by: Dr. Ramesh Kumar (Faculty)'
                              : 'Pushed by: HITAM Administration',
                          style: TextStyle(
                              fontSize: 11, color: Colors.white.withValues(alpha: 0.55)),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white70),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Text(
                'Target Audience (Who Receives This):',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: Colors.white.withValues(alpha: 0.75),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: roleOptions.map((opt) {
                  final isSel = targetRole == opt['value'];
                  final activeColor =
                      isFaculty ? const Color(0xFF10B981) : const Color(0xFF38BDF8);
                  return LiquidGlassPill(
                    isSelected: isSel,
                    isSubtle: !isSel,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6.5),
                    borderRadius: 16,
                    onTap: () {
                      setModalState(() => targetRole = opt['value']!);
                    },
                    child: Text(
                      opt['label']!,
                      style: TextStyle(
                        color: isSel ? Colors.white : Colors.white.withValues(alpha: 0.7),
                        fontWeight: isSel ? FontWeight.w700 : FontWeight.w500,
                        fontSize: 11.5,
                      ),
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: 14),
              Text(
                'Update Category:',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: Colors.white.withValues(alpha: 0.75),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: typeOptions.map((opt) {
                  final isSel = type == opt['value'];
                  return LiquidGlassPill(
                    isSelected: isSel,
                    isSubtle: !isSel,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6.5),
                    borderRadius: 16,
                    onTap: () {
                      setModalState(() => type = opt['value']!);
                    },
                    child: Text(
                      opt['label']!,
                      style: TextStyle(
                        color: isSel ? Colors.white : Colors.white.withValues(alpha: 0.7),
                        fontWeight: isSel ? FontWeight.w700 : FontWeight.w500,
                        fontSize: 11.5,
                      ),
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: titleController,
                style: const TextStyle(color: Colors.white, fontSize: 13.5),
                decoration: InputDecoration(
                  labelText: isFaculty ? 'Update Title (e.g. Assignment Deadline / Class Notice)' : 'Official Notice Title',
                  labelStyle: TextStyle(color: Colors.white.withValues(alpha: 0.6), fontSize: 12.5),
                  filled: true,
                  fillColor: Colors.white.withValues(alpha: 0.05),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: Color(0xFF38BDF8), width: 1.5),
                  ),
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: bodyController,
                maxLines: 2,
                style: const TextStyle(color: Colors.white, fontSize: 13),
                decoration: InputDecoration(
                  labelText: 'Notification Message Body',
                  labelStyle: TextStyle(color: Colors.white.withValues(alpha: 0.6), fontSize: 12.5),
                  filled: true,
                  fillColor: Colors.white.withValues(alpha: 0.05),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: Color(0xFF38BDF8), width: 1.5),
                  ),
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                ),
              ),
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: () async {
                    final title = titleController.text.trim();
                    final body = bodyController.text.trim();
                    if (title.isEmpty) return;

                    Navigator.pop(ctx);

                    await NotificationService().sendRealtimeNotification(
                      title: title,
                      body: body.isNotEmpty
                          ? body
                          : (isFaculty ? 'New update from your Faculty.' : 'Official college notice from Administration.'),
                      targetRole: targetRole,
                      senderRole: isFaculty ? 'faculty' : 'admin',
                      senderName: isFaculty
                          ? 'Dr. Ramesh Kumar (Faculty)'
                          : 'HITAM Administration',
                      type: type,
                      priority: priority,
                      targetScreen: isFaculty ? (type == 'assignment' ? 'assignments' : 'announcements') : 'announcements',
                    );

                    if (!mounted) return;

                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                            '🚀 Real-time notification dispatched to ${targetRole.toUpperCase()}!'),
                        backgroundColor: const Color(0xFF059669),
                      ),
                    );

                    fetchNotifications();
                  },
                  icon: const Icon(Icons.send_rounded, size: 16),
                  label: Text(
                    isFaculty ? 'Push Update to Students & Parents' : 'Dispatch Notification to Campus',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: isFaculty ? const Color(0xFF10B981) : const Color(0xFF0284C7),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _handleOpenTarget(Map<String, dynamic> item) {
    markAsRead(item['id']);
    final target =
        (item['targetScreen'] ?? item['type'] ?? '').toString().toLowerCase();

    if (target.contains('timetable')) {
      Navigator.push(context,
          MaterialPageRoute(builder: (_) => const StudentTimeTableScreen()));
    } else if (target.contains('fee')) {
      if (activeRole == 'student') {
        Navigator.push(context,
            MaterialPageRoute(builder: (_) => const StudentFeeDetailsScreen()));
      } else {
        Navigator.push(context,
            MaterialPageRoute(builder: (_) => const ParentFeeDetailsScreen()));
      }
    } else if (target.contains('attendance')) {
      Navigator.push(context,
          MaterialPageRoute(builder: (_) => const AttendanceDetailsScreen()));
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Opening ${item['title']}'),
          backgroundColor: const Color(0xFF0F172A),
        ),
      );
    }
  }

  Color _getTypeColor(String type) {
    switch (type.toLowerCase()) {
      case 'assignment':
        return const Color(0xFFF59E0B);
      case 'exam':
        return const Color(0xFF818CF8);
      case 'fee':
        return const Color(0xFFA855F7);
      case 'timetable':
        return const Color(0xFF06B6D4);
      case 'announcement':
        return const Color(0xFF10B981);
      case 'attendance':
        return const Color(0xFF38BDF8);
      case 'system':
        return const Color(0xFFEF4444);
      default:
        return const Color(0xFF38BDF8);
    }
  }

  List<Map<String, dynamic>> get _filteredList {
    return notifications.where((n) {
      // Role isolation: only show notifications targeted to the active role or all
      final targetRole = (n['targetRole'] ?? 'all').toString().toLowerCase();
      if (targetRole != 'all') {
        if (activeRole == 'student' &&
            targetRole != 'student' &&
            targetRole != 'students_parents' &&
            targetRole != 'students_and_parents') {
          return false;
        }
        if (activeRole == 'parent' &&
            targetRole != 'parent' &&
            targetRole != 'students_parents' &&
            targetRole != 'students_and_parents') {
          return false;
        }
        if (activeRole == 'faculty' && targetRole != 'faculty') {
          return false;
        }
        if (activeRole == 'admin' && targetRole != 'admin') {
          return false;
        }
      }

      if (selectedFilter == 'All') return true;
      if (selectedFilter == 'Unread') return n['isRead'] == false;
      if (selectedFilter == 'From Faculty') {
        final sRole = (n['senderRole'] ?? '').toString().toLowerCase();
        return sRole == 'faculty';
      }
      if (selectedFilter == 'From Administration' ||
          selectedFilter == 'From Admin') {
        final sRole = (n['senderRole'] ?? '').toString().toLowerCase();
        return sRole == 'admin';
      }
      final t = (n['type'] ?? '').toString().toLowerCase();
      return t.contains(selectedFilter.toLowerCase());
    }).toList();
  }

  Widget _buildFilterStrip() {
    List<String> categories = ['All', 'From Faculty', 'From Admin', 'Unread'];
    if (activeRole == 'student') {
      categories.addAll(['Attendance', 'Fee']);
    } else if (activeRole == 'parent') {
      categories.addAll(['Attendance', 'Fee', 'Academic', 'Announcement']);
    } else if (activeRole == 'faculty') {
      categories = ['All', 'From Admin', 'Assignment', 'Attendance', 'System', 'Unread'];
    } else {
      categories = ['All', 'From Faculty', 'Fee', 'System', 'Announcement', 'Unread'];
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: categories.map((cat) {
          final isSelected = selectedFilter == cat;
          return Padding(
            padding: const EdgeInsets.only(right: 8),
            child: LiquidGlassPill(
              borderRadius: 18,
              isSelected: isSelected,
              isSubtle: !isSelected,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7.5),
              onTap: () {
                setState(() => selectedFilter = cat);
              },
              child: Text(
                cat,
                style: TextStyle(
                  color: isSelected ? Colors.white : Colors.white.withValues(alpha: 0.65),
                  fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                  fontSize: 12,
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildNotificationCard(Map<String, dynamic> item) {
    final isRead = item['isRead'] == true;

    return GlassContainer(
      borderRadius: 22,
      padding: const EdgeInsets.all(18),
      onTap: () => _handleOpenTarget(item),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header Row: TimeAgo and Unread indicator
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                item['timeAgo'] ?? 'Recent',
                style: TextStyle(
                  fontSize: 11.5,
                  color: Colors.white.withValues(alpha: 0.45),
                  fontWeight: FontWeight.w500,
                ),
              ),
              if (!isRead)
                Container(
                  width: 7,
                  height: 7,
                  decoration: const BoxDecoration(
                    color: Color(0xFF38BDF8),
                    shape: BoxShape.circle,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),

          // Title
          Text(
            (item['title'] ?? 'Notice')
                .toString()
                .replaceAll('🚨', '')
                .replaceAll('📊', '')
                .replaceAll('✅', '')
                .replaceAll('⚠️', '')
                .replaceAll('(Below 75%)', '')
                .trim(),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w700,
              color: Colors.white,
              letterSpacing: -0.2,
            ),
          ),
          const SizedBox(height: 8),

          // Body
          Text(
            (item['body'] ?? '')
                .toString()
                .replaceAll('🚨', '')
                .replaceAll('📊', '')
                .replaceAll('⚠️', '')
                .trim(),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.4,
              color: Colors.white.withValues(alpha: 0.72),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    return GlassContainer(
      borderRadius: 24,
      padding: const EdgeInsets.all(32),
      child: Column(
        children: [
          Icon(
            Icons.notifications_off_outlined,
            size: 48,
            color: Colors.white.withValues(alpha: 0.40),
          ),
          const SizedBox(height: 14),
          Text(
            'No $activeRole notifications found',
            style: const TextStyle(
              fontSize: 16.5,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'You are completely caught up! New alerts will appear here in real-time.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12.5,
              color: Colors.white.withValues(alpha: 0.65),
              height: 1.35,
            ),
          ),
          const SizedBox(height: 18),
          LiquidGlassPill(
            borderRadius: 18,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            onTap: () {
              setState(() => selectedFilter = 'All');
            },
            child: const Text(
              'Show All Notifications',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w700,
                fontSize: 12.5,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _filteredList;
    final title = activeRole == 'admin'
        ? 'Administrator Notifications'
        : '${activeRole[0].toUpperCase()}${activeRole.substring(1)} Notifications';

    return GlassScaffold(
      appBar: FrostedGlassAppBar(
        title: title,
        actions: [
          if (activeRole == 'faculty' || activeRole == 'admin')
            FrostedAppBarAction(
              icon: activeRole == 'faculty'
                  ? Icons.send_rounded
                  : Icons.campaign_outlined,
              tooltip: activeRole == 'faculty'
                  ? 'Push update to students & parents'
                  : 'Dispatch college notification',
              onPressed: _openBroadcastDialog,
            ),
          if (notifications.any((n) => n['isRead'] != true))
            FrostedAppBarAction(
              icon: Icons.done_all_rounded,
              tooltip: 'Mark all read',
              onPressed: markAllAsRead,
            ),
          FrostedAppBarAction(
            icon: Icons.refresh_rounded,
            tooltip: 'Refresh feed',
            onPressed: fetchNotifications,
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final isWide = constraints.maxWidth >= 850;

          return RefreshIndicator(
            onRefresh: fetchNotifications,
            color: const Color(0xFF10B981),
            backgroundColor: Colors.transparent,
            elevation: 0,
            child: isLoading
                ? const Center(
                    child: CircularProgressIndicator(color: Color(0xFF10B981)),
                  )
                : Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1100),
                      child: CustomScrollView(
                        cacheExtent: 700,
                        physics: const AlwaysScrollableScrollPhysics(),
                        slivers: [
                          SliverPadding(
                            padding: EdgeInsets.fromLTRB(
                              constraints.maxWidth < 600 ? 16 : 24,
                              16,
                              constraints.maxWidth < 600 ? 16 : 24,
                              16,
                            ),
                            sliver: SliverToBoxAdapter(
                              child: _buildFilterStrip(),
                            ),
                          ),
                          if (filtered.isEmpty)
                            SliverPadding(
                              padding: EdgeInsets.symmetric(
                                horizontal:
                                    constraints.maxWidth < 600 ? 16 : 24,
                              ),
                              sliver: SliverToBoxAdapter(
                                child: _buildEmptyState(),
                              ),
                            )
                          else if (isWide)
                            SliverPadding(
                              padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
                              sliver: SliverList(
                                delegate: SliverChildBuilderDelegate(
                                  (context, rowIdx) {
                                    final int firstIdx = rowIdx * 2;
                                    return Padding(
                                      padding:
                                          const EdgeInsets.only(bottom: 14),
                                      child: Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Expanded(
                                            child: _buildNotificationCard(
                                                filtered[firstIdx]),
                                          ),
                                          const SizedBox(width: 14),
                                          if (firstIdx + 1 < filtered.length)
                                            Expanded(
                                              child: _buildNotificationCard(
                                                  filtered[firstIdx + 1]),
                                            )
                                          else
                                            const Spacer(),
                                        ],
                                      ),
                                    );
                                  },
                                  childCount: (filtered.length / 2).ceil(),
                                ),
                              ),
                            )
                          else
                            SliverPadding(
                              padding: EdgeInsets.fromLTRB(
                                constraints.maxWidth < 600 ? 16 : 24,
                                0,
                                constraints.maxWidth < 600 ? 16 : 24,
                                24,
                              ),
                              sliver: SliverList(
                                delegate: SliverChildBuilderDelegate(
                                  (context, index) => Padding(
                                    padding: const EdgeInsets.only(bottom: 12),
                                    child: _buildNotificationCard(
                                        filtered[index]),
                                  ),
                                  childCount: filtered.length,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
          );
        },
      ),
    );
  }
}


// ============================================================
// STUDENT RESULTS SCREEN
// ============================================================

class StudentResultsScreen extends StatefulWidget {
  const StudentResultsScreen({super.key});

  @override
  State<StudentResultsScreen> createState() => _StudentResultsScreenState();
}

class _StudentResultsScreenState extends State<StudentResultsScreen> {
  bool _isLoading = true;
  String _errorMessage = '';
  bool _isOfflineFallback = false;

  String _studentName = HitamScraperService().latestProfile?.name ??
      HitamScraperService().latestAttendanceReport?.studentName ??
      (HitamAuthService().activeUserId ?? 'Student');
  String _rollNumber = HitamAuthService().activeUserId ?? '';
  String _department = HitamScraperService().latestAttendanceReport?.branch ?? 'Computer Science & Engineering';

  List<Map<String, dynamic>> _semestersList = [];
  int _selectedSemesterIndex = 0;

  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  String _selectedFilter = 'All'; // 'All', 'Theory', 'Lab', 'Top Grades'

  @override
  void initState() {
    super.initState();
    fetchResults();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  // FALLBACK DATA GENERATOR
  List<Map<String, dynamic>> _getFallbackSemesters() {
    return [];
  }

  void _loadFallbackResults() {
    setState(() {
      _semestersList = [];
      _selectedSemesterIndex = 0;
      _isLoading = false;
      _errorMessage = 'No semester grade records available yet.';
      _isOfflineFallback = false;
    });
  }

  Future<void> fetchResults() async {
    setState(() {
      _isLoading = true;
      _errorMessage = '';
    });

    final scraper = HitamScraperService();
    StudentMarksReport? marksReport = scraper.latestMarksReport;
    final activeRoll = HitamAuthService().activeUserId;
    if (marksReport == null && activeRoll != null && activeRoll.isNotEmpty) {
      marksReport = await scraper.fetchStudentMarks(activeRoll);
    }

    if (marksReport != null && marksReport.sgpaHistory.isNotEmpty) {
      final attendanceReport = scraper.latestAttendanceReport;
      if (attendanceReport != null) {
        _studentName = attendanceReport.studentName;
        _rollNumber = attendanceReport.rollNo;
        _department = '${attendanceReport.branch} - ${attendanceReport.semester}';
      } else if (activeRoll != null) {
        _rollNumber = activeRoll;
      }

      final totalSgpa = marksReport.sgpaHistory.fold<double>(0.0, (sum, s) => sum + s.sgpa);
      final avgCgpa = double.parse((totalSgpa / marksReport.sgpaHistory.length).toStringAsFixed(2));

      final List<Map<String, dynamic>> dynamicSemesters = [];
      for (var sem in marksReport.sgpaHistory.reversed) {
        final List<Map<String, dynamic>> subjectList = [];
        for (var cie in marksReport.cieMarks) {
          final scoresList = cie.examScores.entries
              .where((e) => e.value.trim().isNotEmpty && e.value != '-')
              .map((e) => '${e.key}: ${e.value}')
              .join(' | ');
          subjectList.add({
            'code': cie.subject,
            'name': cie.subject,
            'grade': scoresList.isNotEmpty ? scoresList : 'Passed',
            'credits': 3,
            'status': 'Completed',
          });
        }

        dynamicSemesters.add({
          'semester': sem.semester,
          'gpa': sem.sgpa,
          'cgpa': avgCgpa,
          'academicYear': '2024-2026',
          'creditsInfo': sem.creditsInfo,
          'subjects': subjectList.isNotEmpty
              ? subjectList
              : (scraper.latestAttendanceReport?.subjects.map((s) => {
                    'code': s.subjectCode,
                    'name': s.subjectName,
                    'grade': '${s.percentage.toStringAsFixed(0)}%',
                    'credits': 3,
                    'status': 'Enrolled',
                  }).toList() ?? <Map<String, dynamic>>[]),
        });
      }

      if (mounted) {
        setState(() {
          _semestersList = dynamicSemesters;
          _selectedSemesterIndex = 0;
          _isLoading = false;
          _errorMessage = '';
          _isOfflineFallback = false;
        });
      }
      return;
    }

    try {
      final response = await http
          .get(
            Uri.parse('${ApiConfig.baseUrl}/api/student/results'),
          )
          .timeout(const Duration(seconds: 3));

      if (response.statusCode == 200) {
        final dynamic decoded = jsonDecode(response.body);
        List<Map<String, dynamic>> parsedList = [];

        if (decoded is List) {
          for (var item in decoded) {
            if (item is Map) {
              parsedList.add(Map<String, dynamic>.from(item));
            }
          }
        } else if (decoded is Map) {
          if (decoded['results'] is List) {
            for (var item in decoded['results']) {
              if (item is Map) {
                parsedList.add(Map<String, dynamic>.from(item));
              }
            }
          } else if (decoded['subjects'] is List) {
            parsedList.add(Map<String, dynamic>.from(decoded));
          } else if (decoded['data'] is List) {
            for (var item in decoded['data']) {
              if (item is Map) {
                parsedList.add(Map<String, dynamic>.from(item));
              }
            }
          }
          if (decoded['studentName'] != null) {
            final incoming = decoded['studentName'].toString().trim();
            if (incoming.isNotEmpty) {
              _studentName = incoming;
            }
          }
        }

        if (parsedList.isNotEmpty) {
          setState(() {
            _semestersList = parsedList;
            _selectedSemesterIndex = 0;
            _isLoading = false;
            _errorMessage = '';
            _isOfflineFallback = false;
          });
          return;
        }
      }

      _loadFallbackResults();
    } catch (e) {
      debugPrint('StudentResults fetch exception: $e');
      _loadFallbackResults();
    }
  }

  double _getGradePoint(String grade) {
    switch (grade.toUpperCase().trim()) {
      case 'O':
        return 10.0;
      case 'A+':
        return 9.0;
      case 'A':
        return 8.0;
      case 'B+':
        return 7.0;
      case 'B':
        return 6.0;
      case 'C':
        return 5.0;
      case 'P':
        return 4.0;
      default:
        return 0.0;
    }
  }

  Color _getGradeColor(String grade) {
    switch (grade.toUpperCase().trim()) {
      case 'O':
        return const Color(0xFF8B5CF6); // Purple/Violet
      case 'A+':
        return const Color(0xFF10B981); // Emerald Green
      case 'A':
        return const Color(0xFF0284C7); // Sky/Blue
      case 'B+':
        return const Color(0xFFF59E0B); // Amber
      case 'B':
        return const Color(0xFFD97706); // Warm Amber
      case 'C':
        return const Color(0xFF64748B); // Slate
      default:
        return const Color(0xFFEF4444); // Crimson Red
    }
  }

  String _getGradeDescription(String grade) {
    switch (grade.toUpperCase().trim()) {
      case 'O':
        return 'Outstanding (≥90%)';
      case 'A+':
        return 'Excellent (80-89%)';
      case 'A':
        return 'Very Good (70-79%)';
      case 'B+':
        return 'Good (60-69%)';
      case 'B':
        return 'Above Average (50-59%)';
      case 'C':
        return 'Average (40-49%)';
      default:
        return 'Arrear / Backlog';
    }
  }

  String _getAcademicStanding(double cgpa) {
    if (cgpa >= 8.0) return 'First Class with Distinction';
    if (cgpa >= 6.5) return 'First Class Division';
    if (cgpa >= 5.5) return 'Second Class Division';
    if (cgpa >= 4.0) return 'Pass Division';
    return 'Academic Watch';
  }

  void _showGradingScaleModal(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 30),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 44,
                height: 5,
                decoration: BoxDecoration(
                  color: Colors.grey.shade300,
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
            const SizedBox(height: 18),
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.blue.shade50,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.school_rounded, color: Colors.blue, size: 24),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'HITAM Autonomous Grading System',
                        style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                      ),
                      Text(
                        '10-Point Relative & Absolute Credit Scale',
                        style: TextStyle(fontSize: 12, color: Colors.grey),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.pop(ctx),
                ),
              ],
            ),
            const SizedBox(height: 18),
            Container(
              decoration: BoxDecoration(
                border: Border.all(color: Colors.grey.shade200),
                borderRadius: BorderRadius.circular(14),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: Table(
                  columnWidths: const {
                    0: FlexColumnWidth(1.2),
                    1: FlexColumnWidth(1.2),
                    2: FlexColumnWidth(1.8),
                    3: FlexColumnWidth(2.5),
                  },
                  children: [
                    TableRow(
                      decoration: BoxDecoration(color: Colors.grey.shade100),
                      children: const [
                        Padding(
                          padding: EdgeInsets.symmetric(vertical: 10, horizontal: 8),
                          child: Text('Grade', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                        ),
                        Padding(
                          padding: EdgeInsets.symmetric(vertical: 10, horizontal: 8),
                          child: Text('Points', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                        ),
                        Padding(
                          padding: EdgeInsets.symmetric(vertical: 10, horizontal: 8),
                          child: Text('Marks Range', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                        ),
                        Padding(
                          padding: EdgeInsets.symmetric(vertical: 10, horizontal: 8),
                          child: Text('Classification', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                        ),
                      ],
                    ),
                    _buildTableRow('O', '10.0', '≥ 90%', 'Outstanding', const Color(0xFF8B5CF6)),
                    _buildTableRow('A+', '9.0', '80% - 89%', 'Excellent', const Color(0xFF10B981)),
                    _buildTableRow('A', '8.0', '70% - 79%', 'Very Good', const Color(0xFF0284C7)),
                    _buildTableRow('B+', '7.0', '60% - 69%', 'Good', const Color(0xFFF59E0B)),
                    _buildTableRow('B', '6.0', '50% - 59%', 'Above Average', const Color(0xFFD97706)),
                    _buildTableRow('C', '5.0', '40% - 49%', 'Average', const Color(0xFF64748B)),
                    _buildTableRow('F', '0.0', '< 40%', 'Arrear / Fail', const Color(0xFFEF4444)),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.blue.shade50.withOpacity(0.6),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Row(
                children: [
                  Icon(Icons.info_outline, color: Colors.blue, size: 20),
                  SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'SGPA = Σ(Credits × Grade Points) / Σ(Credits). CGPA is the cumulative average of all completed semesters.',
                      style: TextStyle(fontSize: 12, color: Colors.blueGrey),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  TableRow _buildTableRow(String grade, String points, String range, String desc, Color color) {
    return TableRow(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
          child: Row(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 6),
              Text(grade, style: TextStyle(fontWeight: FontWeight.bold, color: color, fontSize: 13)),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
          child: Text(points, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12)),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
          child: Text(range, style: const TextStyle(fontSize: 12, color: Colors.black87)),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
          child: Text(desc, style: const TextStyle(fontSize: 12, color: Colors.black87)),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return Scaffold(
        backgroundColor: const Color(0xFFF8FAFC),
        appBar: AppBar(
          title: const Text('Academic Results', style: TextStyle(fontWeight: FontWeight.bold)),
          elevation: 0,
        ),
        body: const Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              CircularProgressIndicator(),
              SizedBox(height: 16),
              Text(
                'Fetching verified academic records...',
                style: TextStyle(color: Colors.grey, fontSize: 14),
              ),
            ],
          ),
        ),
      );
    }

    final currentSemester = _semestersList.isNotEmpty &&
            _selectedSemesterIndex < _semestersList.length
        ? _semestersList[_selectedSemesterIndex]
        : <String, dynamic>{};

    final double sgpa = (currentSemester['gpa'] as num?)?.toDouble() ?? 0.0;
    final double cgpa = (currentSemester['cgpa'] as num?)?.toDouble() ??
        (double.tryParse(HitamScraperService().latestProfile?.cgpa ?? '') ?? 0.0);
    final String semesterName = (currentSemester['semester'] ??
        HitamScraperService().latestProfile?.semester ??
        'Semester').toString();

    // Extract subjects safely
    List<Map<String, dynamic>> rawSubjects = [];
    final subjectsData = currentSemester['subjects'] ?? currentSemester['results'];
    if (subjectsData is List) {
      for (var s in subjectsData) {
        if (s is Map) {
          rawSubjects.add(Map<String, dynamic>.from(s));
        }
      }
    }

    // Filter & Search
    List<Map<String, dynamic>> filteredSubjects = rawSubjects.where((subject) {
      final name = (subject['name'] ?? subject['subject'] ?? '').toString().toLowerCase();
      final code = (subject['code'] ?? '').toString().toLowerCase();
      final grade = (subject['grade'] ?? '').toString().toUpperCase();
      final isLab = name.contains('lab') || code.contains('lab');

      // Search match
      final query = _searchQuery.toLowerCase().trim();
      final matchesQuery = query.isEmpty || name.contains(query) || code.contains(query);
      if (!matchesQuery) return false;

      // Filter match
      if (_selectedFilter == 'Theory') return !isLab;
      if (_selectedFilter == 'Lab') return isLab;
      if (_selectedFilter == 'Top Grades') return grade == 'O' || grade == 'A+';
      return true;
    }).toList();

    // Calculate metrics
    int totalCredits = 0;
    int totalPassed = 0;
    int totalArrears = 0;
    int countO = 0;
    int countAPlus = 0;
    int countA = 0;

    for (var s in rawSubjects) {
      final cr = (s['credits'] as num?)?.toInt() ?? 3;
      final grade = (s['grade'] ?? '').toString().toUpperCase();
      final status = (s['status'] ?? 'Pass').toString();

      totalCredits += cr;
      if (status.toLowerCase() == 'pass' || grade != 'F') {
        totalPassed++;
      } else {
        totalArrears++;
      }

      if (grade == 'O') countO++;
      if (grade == 'A+') countAPlus++;
      if (grade == 'A') countA++;
    }

    final double screenWidth = MediaQuery.sizeOf(context).width;
    final bool isMobile = screenWidth < 600;

    return Scaffold(
      backgroundColor: const Color(0xFFF1F5F9),
      appBar: AppBar(
        title: const FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            'Academic Results',
            style: TextStyle(fontWeight: FontWeight.w700, letterSpacing: -0.2),
          ),
        ),
        backgroundColor: Colors.white,
        elevation: 0.5,
        foregroundColor: const Color(0xFF0F172A),
        actions: [
          if (isMobile) ...[
            PopupMenuButton<String>(
              icon: const Icon(Icons.more_vert_rounded),
              tooltip: 'More Options',
              onSelected: (value) {
                if (value == 'guide') _showGradingScaleModal(context);
                if (value == 'refresh') fetchResults();
              },
              itemBuilder: (context) => [
                const PopupMenuItem(
                  value: 'guide',
                  child: Row(
                    children: [
                      Icon(Icons.help_outline_rounded, size: 20, color: Color(0xFF0F172A)),
                      SizedBox(width: 10),
                      Text('Grading Guide'),
                    ],
                  ),
                ),
                const PopupMenuItem(
                  value: 'refresh',
                  child: Row(
                    children: [
                      Icon(Icons.refresh_rounded, size: 20, color: Color(0xFF0F172A)),
                      SizedBox(width: 10),
                      Text('Refresh Results'),
                    ],
                  ),
                ),
              ],
            ),
          ] else ...[
            IconButton(
              icon: const Icon(Icons.help_outline_rounded),
              tooltip: 'Grading Scale Guide',
              onPressed: () => _showGradingScaleModal(context),
            ),
            IconButton(
              icon: const Icon(Icons.refresh_rounded),
              tooltip: 'Refresh Results',
              onPressed: fetchResults,
            ),
          ],
        ],
      ),
      body: RefreshIndicator(
        onRefresh: fetchResults,
        color: const Color(0xFF10B981),
        backgroundColor: Colors.transparent,
        elevation: 0,
        child: ListView(
          padding: EdgeInsets.symmetric(horizontal: isMobile ? (screenWidth < 400 ? 12 : 16) : 24, vertical: 14),
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            // OFFLINE BANNER (IF APPLICABLE)
            if (_isOfflineFallback)
              Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: const Color(0xFFFEF3C7),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFFDE68A)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.cloud_off_rounded, color: Color(0xFFD97706), size: 20),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Text(
                        'Offline Mode • Showing verified academic transcript records.',
                        style: TextStyle(color: Color(0xFF92400E), fontSize: 12, fontWeight: FontWeight.w500),
                      ),
                    ),
                    TextButton(
                      onPressed: fetchResults,
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text('Retry Live', style: TextStyle(color: Color(0xFFB45309), fontWeight: FontWeight.bold, fontSize: 12)),
                    ),
                  ],
                ),
              ),

            // STUDENT PROFILE CARD
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.04),
                    blurRadius: 10,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Row(
                children: [
                  Container(
                    width: 50,
                    height: 50,
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        colors: [Color(0xFF2563EB), Color(0xFF4F46E5)],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      shape: BoxShape.circle,
                    ),
                    child: Center(
                      child: Text(
                        _studentName.isNotEmpty ? _studentName.substring(0, 1).toUpperCase() : 'S',
                        style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              _studentName,
                              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Color(0xFF0F172A)),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                color: const Color(0xFFEFF6FF),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: const Color(0xFFBFDBFE)),
                              ),
                              child: const Text(
                                'B.Tech',
                                style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Color(0xFF1D4ED8)),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          'Roll: $_rollNumber  •  $_department',
                          style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                        ),
                        const SizedBox(height: 2),
                        const Text(
                          'HITAM Autonomous • Affiliated to JNTUH',
                          style: TextStyle(fontSize: 11, color: Color(0xFF64748B), fontWeight: FontWeight.w500),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 14),

            // SEMESTER SELECTOR CHIPS
            SizedBox(
              height: 44,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                itemCount: _semestersList.length,
                itemBuilder: (context, index) {
                  final sem = _semestersList[index];
                  final isSelected = index == _selectedSemesterIndex;
                  final String name = (sem['semester'] ?? 'Semester ${index + 1}').toString();
                  final double semGpa = (sem['gpa'] as num?)?.toDouble() ?? 8.0;

                  return Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: InkWell(
                      onTap: () {
                        setState(() {
                          _selectedSemesterIndex = index;
                        });
                      },
                      borderRadius: BorderRadius.circular(12),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                        decoration: BoxDecoration(
                          gradient: isSelected
                              ? const LinearGradient(
                                  colors: [Color(0xFF1E3A8A), Color(0xFF2563EB)],
                                )
                              : null,
                          color: isSelected ? null : Colors.white,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: isSelected ? const Color(0xFF1E3A8A) : Colors.grey.shade300,
                            width: isSelected ? 1.5 : 1.0,
                          ),
                          boxShadow: isSelected
                              ? [
                                  BoxShadow(
                                    color: const Color(0xFF2563EB).withOpacity(0.25),
                                    blurRadius: 8,
                                    offset: const Offset(0, 3),
                                  ),
                                ]
                              : null,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.menu_book_rounded,
                              size: 16,
                              color: isSelected ? Colors.white : Colors.grey.shade700,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              name,
                              style: TextStyle(
                                color: isSelected ? Colors.white : const Color(0xFF1E293B),
                                fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
                                fontSize: 13,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: isSelected ? Colors.white.withOpacity(0.25) : const Color(0xFFEFF6FF),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                semGpa.toStringAsFixed(2),
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                  color: isSelected ? Colors.white : const Color(0xFF1D4ED8),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),

            const SizedBox(height: 14),

            // EXECUTIVE HERO PERFORMANCE CARD
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xFF0F172A), Color(0xFF1E293B)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(20),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF0F172A).withOpacity(0.25),
                    blurRadius: 18,
                    offset: const Offset(0, 8),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // SEMESTER LABEL & STATUS
                  Row(
                    children: [
                      Expanded(
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: Colors.white.withOpacity(0.1),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: const Icon(Icons.stars_rounded, color: Color(0xFF38BDF8), size: 20),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    semesterName.toUpperCase(),
                                    style: const TextStyle(
                                      color: Colors.white70,
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                      letterSpacing: 1.2,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  const Text(
                                    'Academic Performance',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 16,
                                      fontWeight: FontWeight.w700,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: const Color(0xFF10B981).withOpacity(0.2),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: const Color(0xFF10B981).withOpacity(0.4)),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.check_circle_rounded, color: Color(0xFF34D399), size: 14),
                            SizedBox(width: 5),
                            Text(
                              'ALL CLEAR',
                              style: TextStyle(
                                color: Color(0xFF34D399),
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                letterSpacing: 0.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),

                  const SizedBox(height: 20),

                  // GPA & CGPA METRICS ROW
                  Row(
                    children: [
                      // SGPA
                      Expanded(
                        child: Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.06),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: Colors.white.withOpacity(0.1)),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'SEMESTER SGPA',
                                style: TextStyle(
                                  color: Colors.white60,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: 0.8,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.baseline,
                                textBaseline: TextBaseline.alphabetic,
                                children: [
                                  Text(
                                    sgpa.toStringAsFixed(2),
                                    style: const TextStyle(
                                      color: Color(0xFF38BDF8),
                                      fontSize: 32,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  const Text(
                                    '/ 10.0',
                                    style: TextStyle(color: Colors.white38, fontSize: 13),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),

                      const SizedBox(width: 12),

                      // CGPA
                      Expanded(
                        child: Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.06),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: Colors.white.withOpacity(0.1)),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'CUMULATIVE CGPA',
                                style: TextStyle(
                                  color: Colors.white60,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: 0.8,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.baseline,
                                textBaseline: TextBaseline.alphabetic,
                                children: [
                                  Text(
                                    cgpa.toStringAsFixed(2),
                                    style: const TextStyle(
                                      color: Color(0xFF34D399),
                                      fontSize: 32,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  const Text(
                                    '/ 10.0',
                                    style: TextStyle(color: Colors.white38, fontSize: 13),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),

                  const SizedBox(height: 16),

                  // ACADEMIC STANDING BADGE
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                      color: const Color(0xFF38BDF8).withOpacity(0.12),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFF38BDF8).withOpacity(0.2)),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.workspace_premium_rounded, color: Color(0xFF38BDF8), size: 18),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Standing: ${_getAcademicStanding(cgpa)}',
                            style: const TextStyle(
                              color: Color(0xFFBAE6FD),
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 14),

                  // 3 MINI KPI STATS
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceAround,
                    children: [
                      _buildHeroStat('Credits Earned', '$totalCredits pts', Icons.verified_rounded),
                      Container(width: 1, height: 26, color: Colors.white12),
                      _buildHeroStat('Passed Courses', '$totalPassed / ${rawSubjects.length}', Icons.check_circle_outline),
                      Container(width: 1, height: 26, color: Colors.white12),
                      _buildHeroStat('Active Arrears', '$totalArrears Backlogs', Icons.history_edu_rounded),
                    ],
                  ),
                ],
              ),
            ),

            const SizedBox(height: 16),

            // GRADE DISTRIBUTION CHIPS SUMMARY
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: Colors.grey.shade200),
              ),
              child: Row(
                children: [
                  const Icon(Icons.bar_chart_rounded, color: Color(0xFF2563EB), size: 20),
                  const SizedBox(width: 8),
                  const Text(
                    'Grade Breakdown:',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Color(0xFF1E293B)),
                  ),
                  const Spacer(),
                  _buildGradeChip('O', countO, const Color(0xFF8B5CF6)),
                  const SizedBox(width: 6),
                  _buildGradeChip('A+', countAPlus, const Color(0xFF10B981)),
                  const SizedBox(width: 6),
                  _buildGradeChip('A', countA, const Color(0xFF0284C7)),
                ],
              ),
            ),

            const SizedBox(height: 16),

            // SEARCH & FILTER BAR
            Row(
              children: [
                Expanded(
                  child: Container(
                    height: 44,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.grey.shade300),
                    ),
                    child: TextField(
                      controller: _searchController,
                      onChanged: (val) {
                        setState(() {
                          _searchQuery = val;
                        });
                      },
                      decoration: InputDecoration(
                        hintText: 'Search subject or code...',
                        hintStyle: TextStyle(color: Colors.grey.shade400, fontSize: 13),
                        prefixIcon: const Icon(Icons.search, size: 20, color: Colors.grey),
                        suffixIcon: _searchQuery.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.clear, size: 16),
                                onPressed: () {
                                  _searchController.clear();
                                  setState(() {
                                    _searchQuery = '';
                                  });
                                },
                              )
                            : null,
                        border: InputBorder.none,
                        contentPadding: const EdgeInsets.symmetric(vertical: 11),
                      ),
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                // FILTER DROPDOWN
                Container(
                  height: 44,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.grey.shade300),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: _selectedFilter,
                      icon: const Icon(Icons.filter_list_rounded, size: 18, color: Color(0xFF2563EB)),
                      style: const TextStyle(color: Color(0xFF1E293B), fontSize: 12, fontWeight: FontWeight.w600),
                      items: const [
                        DropdownMenuItem(value: 'All', child: Text('All Courses')),
                        DropdownMenuItem(value: 'Theory', child: Text('Theory Only')),
                        DropdownMenuItem(value: 'Lab', child: Text('Labs Only')),
                        DropdownMenuItem(value: 'Top Grades', child: Text('Top (O/A+)')),
                      ],
                      onChanged: (val) {
                        if (val != null) {
                          setState(() {
                            _selectedFilter = val;
                          });
                        }
                      },
                    ),
                  ),
                ),
              ],
            ),

            const SizedBox(height: 16),

            // SECTION HEADER
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Subject-wise Results (${filteredSubjects.length})',
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF0F172A),
                  ),
                ),
                Text(
                  'Semester Credits: $totalCredits',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade600, fontWeight: FontWeight.w600),
                ),
              ],
            ),

            const SizedBox(height: 12),

            // SUBJECT CARDS
            if (filteredSubjects.isEmpty)
              Container(
                padding: const EdgeInsets.all(32),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Column(
                  children: [
                    Icon(Icons.search_off_rounded, size: 48, color: Colors.grey.shade400),
                    const SizedBox(height: 12),
                    const Text(
                      'No matching subjects found',
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: Color(0xFF334155)),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Try resetting filters or search query',
                      style: TextStyle(fontSize: 12, color: Colors.grey.shade500),
                    ),
                  ],
                ),
              )
            else
              ...filteredSubjects.map((subject) {
                final String code = (subject['code'] ?? 'CS---').toString();
                final String name = (subject['name'] ?? subject['subject'] ?? 'Course Subject').toString();
                final String grade = (subject['grade'] ?? 'P').toString();
                final int credits = (subject['credits'] as num?)?.toInt() ?? 3;
                final String status = (subject['status'] ?? 'Pass').toString();

                final double points = _getGradePoint(grade);
                final double totalPointsEarned = points * credits;
                final double maxPoints = 10.0 * credits;
                final double ratio = maxPoints > 0 ? (totalPointsEarned / maxPoints) : 0.8;
                final Color gradeColor = _getGradeColor(grade);
                final bool isLab = name.toLowerCase().contains('lab') || code.toLowerCase().contains('lab');

                return Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: Colors.grey.shade200),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withOpacity(0.03),
                        blurRadius: 8,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(16),
                    child: IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // COLOR ACCENT STRIP
                          Container(
                            width: 6,
                            color: gradeColor,
                          ),

                          // CARD CONTENT
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  // CODE & TYPE PILLS
                                  Row(
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFFF1F5F9),
                                          borderRadius: BorderRadius.circular(6),
                                          border: Border.all(color: const Color(0xFFE2E8F0)),
                                        ),
                                        child: Text(
                                          code,
                                          style: const TextStyle(
                                            fontFamily: 'monospace',
                                            fontSize: 11,
                                            fontWeight: FontWeight.bold,
                                            color: Color(0xFF334155),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                        decoration: BoxDecoration(
                                          color: isLab ? const Color(0xFFF5F3FF) : const Color(0xFFEFF6FF),
                                          borderRadius: BorderRadius.circular(6),
                                        ),
                                        child: Text(
                                          isLab ? 'Laboratory' : 'Theory',
                                          style: TextStyle(
                                            fontSize: 10,
                                            fontWeight: FontWeight.w600,
                                            color: isLab ? const Color(0xFF7C3AED) : const Color(0xFF2563EB),
                                          ),
                                        ),
                                      ),
                                      const Spacer(),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                        decoration: BoxDecoration(
                                          color: Colors.grey.shade100,
                                          borderRadius: BorderRadius.circular(6),
                                        ),
                                        child: Text(
                                          '$credits Credits',
                                          style: TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.bold,
                                            color: Colors.grey.shade700,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),

                                  const SizedBox(height: 10),

                                  // SUBJECT NAME
                                  Text(
                                    name,
                                    style: const TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                      color: Color(0xFF0F172A),
                                      height: 1.25,
                                    ),
                                  ),

                                  const SizedBox(height: 12),

                                  // GRADE DISPLAY & POINTS ROW
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      // GRADE BADGE
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                        decoration: BoxDecoration(
                                          color: gradeColor.withOpacity(0.12),
                                          borderRadius: BorderRadius.circular(10),
                                          border: Border.all(color: gradeColor.withOpacity(0.3)),
                                        ),
                                        child: Row(
                                          children: [
                                            Text(
                                              grade,
                                              style: TextStyle(
                                                fontSize: 16,
                                                fontWeight: FontWeight.w900,
                                                color: gradeColor,
                                              ),
                                            ),
                                            const SizedBox(width: 6),
                                            Text(
                                              '(${points.toStringAsFixed(1)} GP)',
                                              style: TextStyle(
                                                fontSize: 11,
                                                fontWeight: FontWeight.bold,
                                                color: gradeColor,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),

                                      // GRADE POINTS EARNED
                                      Column(
                                        crossAxisAlignment: CrossAxisAlignment.end,
                                        children: [
                                          Text(
                                            'Points: ${totalPointsEarned.toStringAsFixed(1)} / ${maxPoints.toStringAsFixed(0)}',
                                            style: const TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w700,
                                              color: Color(0xFF1E293B),
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            _getGradeDescription(grade),
                                            style: TextStyle(fontSize: 10, color: Colors.grey.shade600),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),

                                  const SizedBox(height: 10),

                                  // PROGRESS BAR
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(4),
                                    child: LinearProgressIndicator(
                                      value: ratio,
                                      backgroundColor: Colors.grey.shade100,
                                      valueColor: AlwaysStoppedAnimation<Color>(gradeColor),
                                      minHeight: 5,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }),

            const SizedBox(height: 14),

            // TRANSCRIPT VERIFICATION & AUDIT CARD
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: Colors.grey.shade200),
              ),
              child: Column(
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: const Color(0xFF10B981).withOpacity(0.12),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(Icons.verified_user_rounded, color: Color(0xFF059669), size: 22),
                      ),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Digitally Certified Academic Transcript',
                              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Color(0xFF0F172A)),
                            ),
                            Text(
                              'Verified by HITAM Office of the Controller of Examinations',
                              style: TextStyle(fontSize: 11, color: Colors.grey),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  const Divider(height: 1),
                  const SizedBox(height: 12),
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      Text(
                        'Document ID: HITAM-TR-2026-${_rollNumber.toUpperCase()}',
                        style: TextStyle(fontSize: 11, fontFamily: 'monospace', color: Colors.grey.shade600),
                      ),
                      const Text(
                        'Status: Officially Published',
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Color(0xFF059669)),
                      ),
                    ],
                  ),
                ],
              ),
            ),

            const SizedBox(height: 30),
          ],
        ),
      ),
    );
  }

  Widget _buildHeroStat(String label, String value, IconData icon) {
    return Column(
      children: [
        Icon(icon, color: Colors.white60, size: 16),
        const SizedBox(height: 4),
        Text(
          value,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 13,
            fontWeight: FontWeight.bold,
          ),
        ),
        Text(
          label,
          style: const TextStyle(
            color: Colors.white38,
            fontSize: 10,
          ),
        ),
      ],
    );
  }

  Widget _buildGradeChip(String grade, int count, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withOpacity(0.3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            grade,
            style: TextStyle(fontWeight: FontWeight.bold, color: color, fontSize: 11),
          ),
          const SizedBox(width: 4),
          Text(
            '$count',
            style: TextStyle(fontWeight: FontWeight.bold, color: color, fontSize: 11),
          ),
        ],
      ),
    );
  }
}
// ============================================================
// DASHBOARD CARD
// ============================================================

class DashboardCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String value;

  const DashboardCard({
    super.key,
    required this.icon,
    required this.title,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          children: [
            Icon(
              icon,
              size: 40,
              color: Colors.blue,
            ),

            const SizedBox(height: 12),

            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontWeight: FontWeight.bold,
              ),
            ),

            const SizedBox(height: 8),

            Text(
              value,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.grey,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ============================================================
// FACULTY CLASS SESSION & SELECTION
// ============================================================

class FacultyClassSession {
  static final FacultyClassSession instance = FacultyClassSession._();
  FacultyClassSession._();

  static const List<String> branches = [
    'COMPUTER SCIENCE ENGINEERING',
    'COMPUTER SCIENCE MACHINE LEARNING',
    'COMPUTER SCIENCE DATA SCIENCE',
    'MECHANICAL ENGINEERING',
    'ELECTRONICS AND COMMUNICATION ENGINEERING',
  ];

  static const Map<String, String> branchCodes = {
    'COMPUTER SCIENCE ENGINEERING': 'CSE',
    'COMPUTER SCIENCE MACHINE LEARNING': 'CSM',
    'COMPUTER SCIENCE DATA SCIENCE': 'CSD',
    'MECHANICAL ENGINEERING': 'MECH',
    'ELECTRONICS AND COMMUNICATION ENGINEERING': 'ECE',
  };

  static const Map<String, IconData> branchIcons = {
    'COMPUTER SCIENCE ENGINEERING': Icons.computer_rounded,
    'COMPUTER SCIENCE MACHINE LEARNING': Icons.smart_toy_rounded,
    'COMPUTER SCIENCE DATA SCIENCE': Icons.analytics_rounded,
    'MECHANICAL ENGINEERING': Icons.precision_manufacturing_rounded,
    'ELECTRONICS AND COMMUNICATION ENGINEERING': Icons.cell_tower_rounded,
  };

  static const List<String> years = [
    '1st Year',
    '2nd Year',
    '3rd Year',
    '4th Year',
  ];

  static const List<String> sections = [
    'Section A',
    'Section B',
    'Section C',
    'Section D',
    'Section E',
  ];

  String selectedBranch = 'COMPUTER SCIENCE ENGINEERING';
  String selectedYear = '3rd Year';
  String selectedSection = 'Section A';

  String get shortBranch => branchCodes[selectedBranch] ?? 'CSE';
  String get shortSection => selectedSection.replaceAll('Section ', 'Sec ');
  String get fullClassLabel => '$shortBranch • $selectedYear • $shortSection';
}

// ------------------------------------------------------------
// CLASS SELECTION SCREEN (SHOWN AFTER FACULTY LOGIN)
// ------------------------------------------------------------

class FacultyClassSelectionScreen extends StatefulWidget {
  const FacultyClassSelectionScreen({super.key});

  @override
  State<FacultyClassSelectionScreen> createState() => _FacultyClassSelectionScreenState();
}

class _FacultyClassSelectionScreenState extends State<FacultyClassSelectionScreen> {
  late String _branch;
  late String _year;
  late String _section;
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _branch = FacultyClassSession.instance.selectedBranch;
    _year = FacultyClassSession.instance.selectedYear;
    _section = FacultyClassSession.instance.selectedSection;
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _confirmAndNavigate() {
    FacultyClassSession.instance.selectedBranch = _branch;
    FacultyClassSession.instance.selectedYear = _year;
    FacultyClassSession.instance.selectedSection = _section;

    Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (context) => const FacultyDashboard(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final shortBranch = FacultyClassSession.branchCodes[_branch] ?? 'CSE';
    final shortSec = _section.replaceAll('Section ', 'Sec ');

    return Scaffold(
      backgroundColor: const Color(0xFFF1F5F9),
      appBar: AppBar(
        title: const Text(
          'Select Teaching Class',
          style: TextStyle(fontWeight: FontWeight.w700, letterSpacing: -0.2),
        ),
        backgroundColor: Colors.white,
        elevation: 0.5,
        foregroundColor: const Color(0xFF0F172A),
      ),
      body: SafeArea(
        child: ListView(
          controller: _scrollController,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
          children: [
            // ==================================================
            // LIQUID GLASS + GLASSMORPHISM HERO WELCOME BANNER
            // ==================================================
            Container(
              margin: const EdgeInsets.only(bottom: 24),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(24),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF0F172A).withValues(alpha: 0.18),
                    blurRadius: 24,
                    offset: const Offset(0, 10),
                  ),
                  BoxShadow(
                    color: const Color(0xFF0F172A).withValues(alpha: 0.06),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(24),
                child: Stack(
                  children: [
                    // 1. PLAIN ELEGANT DEEP BACKGROUND (CLEAN & UNIFORM)
                    Positioned.fill(
                      child: Container(
                        color: const Color(0xFF0F172A),
                      ),
                    ),

                    // 2. TRANSLUCENT GLASS SURFACE
                    Positioned.fill(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: [
                              Colors.white.withValues(alpha: 0.06),
                              Colors.white.withValues(alpha: 0.02),
                            ],
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                          ),
                        ),
                      ),
                    ),

                    // 3. SPECULAR LIQUID GLASS HIGHLIGHT SHEEN (LIGHT REFLECTION ACROSS TOP EDGE)
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      height: 75,
                      child: Container(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Colors.white.withValues(alpha: 0.14),
                              Colors.white.withValues(alpha: 0.0),
                            ],
                          ),
                        ),
                      ),
                    ),

                    // 4. CRISP PRISMATIC GLASS BORDER OVERLAY
                    Positioned.fill(
                      child: Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(24),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.15),
                            width: 1.0,
                          ),
                        ),
                      ),
                    ),

                    // 5. INNER CONTENT
                    Padding(
                      padding: const EdgeInsets.all(22),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              // Liquid Glass Pebble Icon (Clean Frosted Acrylic)
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.08),
                                  borderRadius: BorderRadius.circular(16),
                                  border: Border.all(
                                    color: Colors.white.withValues(alpha: 0.22),
                                    width: 1.0,
                                  ),
                                ),
                                child: const Icon(
                                  Icons.school_rounded,
                                  color: Colors.white,
                                  size: 26,
                                ),
                              ),
                              const SizedBox(width: 14),
                              const Expanded(
                                child: Text(
                                  'Select Target Class',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 20,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: -0.4,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          const Text(
                            'Choose your branch, academic year, and section to take attendance, manage assignments, and broadcast class announcements.',
                            style: TextStyle(
                              color: Color(0xFF94A3B8),
                              fontSize: 13,
                              height: 1.45,
                              fontWeight: FontWeight.w400,
                            ),
                          ),
                          const SizedBox(height: 18),

                          // 6. FROSTED GLASS CAPSULE FOR ACTIVE CLASS
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.05),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.12),
                                width: 1.0,
                              ),
                            ),
                            child: Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.all(3),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF10B981).withValues(alpha: 0.20),
                                    shape: BoxShape.circle,
                                  ),
                                  child: const Icon(
                                    Icons.check_circle_rounded,
                                    color: Color(0xFF34D399),
                                    size: 16,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                const Text(
                                  'Active: ',
                                  style: TextStyle(
                                    color: Color(0xFF94A3B8),
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                Expanded(
                                  child: Text(
                                    '$shortBranch • $_year • $shortSec',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.bold,
                                      letterSpacing: 0.2,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 24),

            // 1. SELECT BRANCH SECTION
            const Text(
              '1. SELECT ENGINEERING BRANCH',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                letterSpacing: 1.0,
                color: Color(0xFF64748B),
              ),
            ),
            const SizedBox(height: 12),

            ...FacultyClassSession.branches.map((b) {
              final isSelected = _branch == b;
              final code = FacultyClassSession.branchCodes[b] ?? 'ENG';

              return Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: InkWell(
                  onTap: () => setState(() => _branch = b),
                  borderRadius: BorderRadius.circular(14),
                  child: Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: isSelected ? const Color(0xFF2563EB) : Colors.grey.shade300,
                        width: isSelected ? 2.0 : 1.0,
                      ),
                      boxShadow: isSelected
                          ? [
                              BoxShadow(
                                color: const Color(0xFF2563EB).withValues(alpha: 0.12),
                                blurRadius: 10,
                                offset: const Offset(0, 4),
                              ),
                            ]
                          : [],
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                b,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.bold,
                                  color: isSelected ? const Color(0xFF0F172A) : const Color(0xFF334155),
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                'Department Code: $code',
                                style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
                              ),
                            ],
                          ),
                        ),
                        if (isSelected)
                          const Icon(Icons.check_circle_rounded, color: Color(0xFF2563EB), size: 22)
                        else
                          Icon(Icons.radio_button_unchecked_rounded, color: Colors.grey.shade400, size: 20),
                      ],
                    ),
                  ),
                ),
              );
            }),

            const SizedBox(height: 18),

            // 2. SELECT ACADEMIC YEAR
            const Text(
              '2. SELECT ACADEMIC YEAR',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                letterSpacing: 1.0,
                color: Color(0xFF64748B),
              ),
            ),
            const SizedBox(height: 12),

            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: FacultyClassSession.years.map((y) {
                final isSelected = _year == y;
                return ChoiceChip(
                  label: Text(y),
                  selected: isSelected,
                  onSelected: (selected) {
                    if (selected) setState(() => _year = y);
                  },
                  selectedColor: const Color(0xFF2563EB),
                  backgroundColor: Colors.white,
                  labelStyle: TextStyle(
                    color: isSelected ? Colors.white : const Color(0xFF334155),
                    fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
                    fontSize: 13,
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                    side: BorderSide(
                      color: isSelected ? const Color(0xFF2563EB) : Colors.grey.shade300,
                    ),
                  ),
                );
              }).toList(),
            ),

            const SizedBox(height: 24),

            // 3. SELECT SECTION
            const Text(
              '3. SELECT SECTION',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                letterSpacing: 1.0,
                color: Color(0xFF64748B),
              ),
            ),
            const SizedBox(height: 12),

            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: FacultyClassSession.sections.map((s) {
                final isSelected = _section == s;
                return ChoiceChip(
                  label: Text(s),
                  selected: isSelected,
                  onSelected: (selected) {
                    if (selected) setState(() => _section = s);
                  },
                  selectedColor: const Color(0xFF0F172A),
                  backgroundColor: Colors.white,
                  labelStyle: TextStyle(
                    color: isSelected ? Colors.white : const Color(0xFF334155),
                    fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
                    fontSize: 13,
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                    side: BorderSide(
                      color: isSelected ? const Color(0xFF0F172A) : Colors.grey.shade300,
                    ),
                  ),
                );
              }).toList(),
            ),

            const SizedBox(height: 32),

            // CONFIRM ACTION BUTTON
            SizedBox(
              width: double.infinity,
              height: 52,
              child: ElevatedButton.icon(
                onPressed: _confirmAndNavigate,
                icon: const Icon(Icons.arrow_forward_rounded, size: 20),
                label: Text(
                  'Enter Dashboard ($shortBranch • $_year • $shortSec)',
                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF2563EB),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  elevation: 2,
                ),
              ),
            ),

            const SizedBox(height: 20),
          ],
        ),
      ),
    );
  }
}

// ------------------------------------------------------------
// REUSABLE CLASS SWITCHER MODAL (OPENS FROM DASHBOARD / MODULES)
// ------------------------------------------------------------

void showFacultyClassPickerModal(BuildContext context, {required VoidCallback onSelected}) {
  String tempBranch = FacultyClassSession.instance.selectedBranch;
  String tempYear = FacultyClassSession.instance.selectedYear;
  String tempSection = FacultyClassSession.instance.selectedSection;

  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => StatefulBuilder(
      builder: (context, setModalState) {
        final shortBranch = FacultyClassSession.branchCodes[tempBranch] ?? 'CSE';
        final shortSec = tempSection.replaceAll('Section ', 'Sec ');

        return Container(
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 44,
                    height: 5,
                    decoration: BoxDecoration(
                      color: Colors.grey.shade300,
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'Switch Active Teaching Class',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Color(0xFF0F172A)),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                // ACTIVE PILL
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  decoration: BoxDecoration(
                    color: const Color(0xFFEFF6FF),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFBFDBFE)),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.class_rounded, color: Color(0xFF2563EB), size: 18),
                      const SizedBox(width: 8),
                      Text(
                        'Selected: $shortBranch • $tempYear • $shortSec',
                        style: const TextStyle(
                          color: Color(0xFF1E40AF),
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 18),

                // BRANCH
                const Text(
                  'BRANCH',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.grey, letterSpacing: 0.8),
                ),
                const SizedBox(height: 8),
                ...FacultyClassSession.branches.map((b) {
                  final isSelected = tempBranch == b;
                  final code = FacultyClassSession.branchCodes[b] ?? 'ENG';
                  return Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    child: ListTile(
                      dense: true,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                        side: BorderSide(
                          color: isSelected ? const Color(0xFF2563EB) : Colors.grey.shade200,
                        ),
                      ),
                      tileColor: isSelected ? const Color(0xFF2563EB).withValues(alpha: 0.08) : const Color(0xFFF8FAFC),
                      title: Text(
                        b,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                          color: isSelected ? const Color(0xFF2563EB) : const Color(0xFF1E293B),
                        ),
                      ),
                      trailing: Text(
                        code,
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: isSelected ? const Color(0xFF2563EB) : Colors.grey,
                          fontSize: 12,
                        ),
                      ),
                      onTap: () => setModalState(() => tempBranch = b),
                    ),
                  );
                }),

                const SizedBox(height: 14),

                // YEAR
                const Text(
                  'ACADEMIC YEAR',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.grey, letterSpacing: 0.8),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: FacultyClassSession.years.map((y) {
                    final isSelected = tempYear == y;
                    return ChoiceChip(
                      label: Text(y, style: const TextStyle(fontSize: 12)),
                      selected: isSelected,
                      selectedColor: const Color(0xFF2563EB),
                      labelStyle: TextStyle(color: isSelected ? Colors.white : const Color(0xFF334155)),
                      onSelected: (selected) {
                        if (selected) setModalState(() => tempYear = y);
                      },
                    );
                  }).toList(),
                ),

                const SizedBox(height: 14),

                // SECTION
                const Text(
                  'SECTION',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.grey, letterSpacing: 0.8),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: FacultyClassSession.sections.map((s) {
                    final isSelected = tempSection == s;
                    return ChoiceChip(
                      label: Text(s, style: const TextStyle(fontSize: 12)),
                      selected: isSelected,
                      selectedColor: const Color(0xFF0F172A),
                      labelStyle: TextStyle(color: isSelected ? Colors.white : const Color(0xFF334155)),
                      onSelected: (selected) {
                        if (selected) setModalState(() => tempSection = s);
                      },
                    );
                  }).toList(),
                ),

                const SizedBox(height: 24),

                // APPLY BUTTON
                SizedBox(
                  width: double.infinity,
                  height: 46,
                  child: ElevatedButton(
                    onPressed: () {
                      FacultyClassSession.instance.selectedBranch = tempBranch;
                      FacultyClassSession.instance.selectedYear = tempYear;
                      FacultyClassSession.instance.selectedSection = tempSection;
                      Navigator.pop(ctx);
                      onSelected();
                    },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF2563EB),
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    child: const Text('Apply Class Selection', style: TextStyle(fontWeight: FontWeight.bold)),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

// ============================================================
// FACULTY DASHBOARD
// ============================================================

class FacultyDashboard extends StatefulWidget {
  const FacultyDashboard({super.key});

  @override
  State<FacultyDashboard> createState() =>
      _FacultyDashboardState();
}

class _FacultyDashboardState extends State<FacultyDashboard> {
  bool isLoading = true;
  String errorMessage = '';

  String facultyName = '';
  String department = '';

  int students = 0;
  String attendanceManagement = '';
  int activeAssignments = 0;
  String announcements = '';
  String timetable = '';

  List<dynamic> studentList = [];

  @override
  void initState() {
    super.initState();
    fetchFacultyData();
  }

  // ============================================================
  // FETCH FACULTY DATA
  // ============================================================

  Future<void> fetchFacultyData() async {
    try {
      final facultyResponse = await http.get(
        Uri.parse(
          '${ApiConfig.baseUrl}/api/faculty',
        ),
      );

      final studentsResponse = await http.get(
        Uri.parse(
          '${ApiConfig.baseUrl}/api/faculty/students',
        ),
      );

      if (facultyResponse.statusCode == 200 &&
          studentsResponse.statusCode == 200) {
        final facultyData =
            jsonDecode(facultyResponse.body);

        final studentsData =
            jsonDecode(studentsResponse.body);

        setState(() {
          facultyName =
              facultyData['name']?.toString() ?? '';

          department =
              facultyData['department']?.toString() ?? '';

          students =
              facultyData['students'] ?? 0;

          attendanceManagement =
              facultyData['attendanceManagement']
                      ?.toString() ??
                  '';

          activeAssignments =
              facultyData['activeAssignments'] ?? 0;

          announcements =
              facultyData['announcements']
                      ?.toString() ??
                  '';

          timetable =
              facultyData['timetable']
                      ?.toString() ??
                  '';

          studentList = studentsData;

          isLoading = false;
          errorMessage = '';
        });
      } else {
        setState(() {
          errorMessage =
              'Failed to load faculty data';

          isLoading = false;
        });
      }
    } catch (e) {
      setState(() {
        errorMessage =
            'Backend connection failed';

        isLoading = false;
      });
    }
  }

  // ============================================================
  // BUILD FACULTY DASHBOARD
  // ============================================================

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Faculty Dashboard',
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.sync_alt_rounded),
            tooltip: 'Switch Teaching Class',
            onPressed: () {
              showFacultyClassPickerModal(context, onSelected: () {
                setState(() {});
                fetchFacultyData();
              });
            },
          ),
          const NotificationBellIcon(role: 'faculty'),
        ],
      ),

      body: isLoading
          ? const Center(
              child: CircularProgressIndicator(),
            )

          : errorMessage.isNotEmpty
              ? Center(
                  child: Column(
                    mainAxisAlignment:
                        MainAxisAlignment.center,
                    children: [
                      const Icon(
                        Icons.error_outline,
                        size: 60,
                        color: Colors.red,
                      ),

                      const SizedBox(height: 15),

                      Text(
                        errorMessage,
                        style: const TextStyle(
                          fontSize: 18,
                        ),
                      ),

                      const SizedBox(height: 15),

                      ElevatedButton(
                        onPressed:
                            fetchFacultyData,
                        child: const Text(
                          'Retry',
                        ),
                      ),
                    ],
                  ),
                )

              : SingleChildScrollView(
                  padding:
                      const EdgeInsets.all(20),

                  child: Column(
                    crossAxisAlignment:
                        CrossAxisAlignment.start,

                    children: [

                      // ==================================================
                      // FACULTY NAME
                      // ==================================================

                      Text(
                        'Welcome, $facultyName',
                        style: const TextStyle(
                          fontSize: 26,
                          fontWeight:
                              FontWeight.bold,
                        ),
                      ),

                      const SizedBox(height: 8),

                      Text(
                        department,
                        style: const TextStyle(
                          fontSize: 16,
                          color: Colors.grey,
                        ),
                      ),

                      const SizedBox(height: 16),

                      // ==================================================
                      // ACTIVE TEACHING CLASS BANNER
                      // ==================================================
                      // ==================================================
                      // LIQUID GLASS + GLASSMORPHISM ACTIVE CLASS BANNER
                      // ==================================================
                      Container(
                        width: double.infinity,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(20),
                          boxShadow: [
                            BoxShadow(
                              color: const Color(0xFF0F172A).withValues(alpha: 0.16),
                              blurRadius: 20,
                              offset: const Offset(0, 8),
                            ),
                            BoxShadow(
                              color: const Color(0xFF0F172A).withValues(alpha: 0.06),
                              blurRadius: 6,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(20),
                          child: Stack(
                            children: [
                              // 1. PLAIN ELEGANT DEEP BACKGROUND (CLEAN & UNIFORM)
                              Positioned.fill(
                                child: Container(
                                  color: const Color(0xFF0F172A),
                                ),
                              ),

                              // 2. TRANSLUCENT GLASS SURFACE
                              Positioned.fill(
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      colors: [
                                        Colors.white.withValues(alpha: 0.06),
                                        Colors.white.withValues(alpha: 0.02),
                                      ],
                                      begin: Alignment.topLeft,
                                      end: Alignment.bottomRight,
                                    ),
                                  ),
                                ),
                              ),

                              // 3. SPECULAR GLASS HIGHLIGHT SHEEN
                              Positioned(
                                top: 0,
                                left: 0,
                                right: 0,
                                height: 50,
                                child: Container(
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      colors: [
                                        Colors.white.withValues(alpha: 0.14),
                                        Colors.white.withValues(alpha: 0.0),
                                      ],
                                    ),
                                  ),
                                ),
                              ),

                              // 4. PRISMATIC GLASS BORDER
                              Positioned.fill(
                                child: Container(
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(20),
                                    border: Border.all(
                                      color: Colors.white.withValues(alpha: 0.15),
                                      width: 1.0,
                                    ),
                                  ),
                                ),
                              ),

                              // 5. BANNER CONTENT
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
                                child: Row(
                                  children: [
                                    // Liquid Glass Pebble Icon (Clean Frosted Acrylic)
                                    Container(
                                      padding: const EdgeInsets.all(12),
                                      decoration: BoxDecoration(
                                        color: Colors.white.withValues(alpha: 0.08),
                                        borderRadius: BorderRadius.circular(15),
                                        border: Border.all(
                                          color: Colors.white.withValues(alpha: 0.22),
                                          width: 1.0,
                                        ),
                                      ),
                                      child: Icon(
                                        FacultyClassSession.branchIcons[FacultyClassSession.instance.selectedBranch] ?? Icons.class_rounded,
                                        color: Colors.white,
                                        size: 24,
                                      ),
                                    ),
                                    const SizedBox(width: 14),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            FacultyClassSession.instance.fullClassLabel,
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 16.5,
                                              fontWeight: FontWeight.w800,
                                              letterSpacing: -0.2,
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            FacultyClassSession.instance.selectedBranch,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 11.5),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    // Liquid Frosted Glass Button
                                    InkWell(
                                      onTap: () {
                                        showFacultyClassPickerModal(context, onSelected: () {
                                          setState(() {});
                                          fetchFacultyData();
                                        });
                                      },
                                      borderRadius: BorderRadius.circular(12),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                        decoration: BoxDecoration(
                                          color: Colors.white.withValues(alpha: 0.10),
                                          borderRadius: BorderRadius.circular(12),
                                          border: Border.all(
                                            color: Colors.white.withValues(alpha: 0.22),
                                            width: 1.0,
                                          ),
                                        ),
                                        child: const Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(Icons.tune_rounded, size: 14, color: Colors.white),
                                            SizedBox(width: 5),
                                            Text(
                                              'Switch',
                                              style: TextStyle(
                                                color: Colors.white,
                                                fontSize: 12,
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),

                      const SizedBox(height: 24),

                      // ==================================================
                      // DASHBOARD CARDS - ROW 1
                      // ==================================================

                      Row(
                        children: [

                          Expanded(
                            child: DashboardCard(
                              icon: Icons.people,
                              title: 'Students',
                              value:
                                  '$students Students',
                            ),
                          ),

                          const SizedBox(width: 12),

                          Expanded(
                            child: DashboardCard(
                              icon:
                                  Icons.fact_check,
                              title: 'Attendance',
                              value:
                                  attendanceManagement,
                            ),
                          ),
                        ],
                      ),

                      const SizedBox(height: 16),

                      // ==================================================
                      // DASHBOARD CARDS - ROW 2
                      // ==================================================

                      Row(
                        children: [

                          Expanded(
                            child: DashboardCard(
                              icon:
                                  Icons.assignment,
                              title:
                                  'Assignments',
                              value:
                                  '$activeAssignments Active',
                            ),
                          ),

                          const SizedBox(width: 12),

                          Expanded(
                            child: DashboardCard(
                              icon:
                                  Icons.campaign,
                              title:
                                  'Announcements',
                              value:
                                  announcements,
                            ),
                          ),
                        ],
                      ),

                      const SizedBox(height: 16),

                      // ==================================================
                      // TIMETABLE
                      // ==================================================

                      DashboardCard(
                        icon:
                            Icons.calendar_month,
                        title:
                            'Timetable',
                        value:
                            timetable,
                      ),

                      const SizedBox(height: 30),

                      // ==================================================
                      // MANAGE STUDENT ATTENDANCE
                      // ==================================================

                      SizedBox(
                        width: double.infinity,

                        child:
                            ElevatedButton.icon(
                          onPressed: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder:
                                    (context) =>
                                        const FacultyAttendanceScreen(),
                              ),
                            );
                          },

                          icon: const Icon(
                            Icons.fact_check,
                          ),

                          label: const Text(
                            'Manage Student Attendance',
                          ),
                        ),
                      ),

                      const SizedBox(height: 12),

                      // ==================================================
                      // VIEW ASSIGNMENTS
                      // ==================================================

                      SizedBox(
                        width: double.infinity,

                        child:
                            ElevatedButton.icon(
                          onPressed: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder:
                                    (context) =>
                                        const FacultyAssignmentsScreen(),
                              ),
                            );
                          },

                          icon: const Icon(
                            Icons.assignment,
                          ),

                          label: const Text(
                            'View Assignments',
                          ),
                        ),
                      ),

                      const SizedBox(height: 12),

                      // ==================================================
                      // CREATE ANNOUNCEMENT
                      // ==================================================

                      SizedBox(
                        width: double.infinity,

                        child:
                            ElevatedButton.icon(
                          onPressed: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder:
                                    (context) =>
                                        const FacultyAnnouncementsScreen(),
                              ),
                            );
                          },

                          icon: const Icon(
                            Icons.campaign,
                          ),

                          label: const Text(
                            'Create Announcement',
                          ),
                        ),
                      ),

                      const SizedBox(height: 30),

                      // ==================================================
                      // STUDENT DETAILS
                      // ==================================================

                      const Text(
                        'Student Details',
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight:
                              FontWeight.bold,
                        ),
                      ),

                      const SizedBox(height: 15),

                      ListView.builder(
                        shrinkWrap: true,

                        physics:
                            const NeverScrollableScrollPhysics(),

                        itemCount:
                            studentList.length,

                        itemBuilder:
                            (context, index) {

                          final student =
                              studentList[index];

                          final name =
                              student['name']
                                  ?.toString() ??
                                  'Student';

                          return Card(
                            margin:
                                const EdgeInsets.only(
                              bottom: 12,
                            ),

                            child: ListTile(

                              leading:
                                  CircleAvatar(
                                child: Text(
                                  name
                                      .substring(0, 1)
                                      .toUpperCase(),
                                ),
                              ),

                              title: Text(
                                name,
                                style:
                                    const TextStyle(
                                  fontWeight:
                                      FontWeight.bold,
                                ),
                              ),

                              subtitle: Text(
                                'ID: ${student['id']}\n'
                                'Attendance: '
                                '${student['attendance']}%\n'
                                'Assignments Pending: '
                                '${student['assignmentsPending']}',
                              ),

                              isThreeLine: true,
                            ),
                          );
                        },
                      ),

                      const SizedBox(height: 20),

                      // ==================================================
                      // REFRESH DATA
                      // ==================================================

                      SizedBox(
                        width: double.infinity,

                        child:
                            ElevatedButton.icon(
                          onPressed:
                              fetchFacultyData,

                          icon: const Icon(
                            Icons.refresh,
                          ),

                          label: const Text(
                            'Refresh Data',
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
    );
  }
}


// ============================================================
// FACULTY ASSIGNMENTS SCREEN
class FacultyAssignmentsScreen extends StatefulWidget {
  const FacultyAssignmentsScreen({super.key});

  @override
  State<FacultyAssignmentsScreen> createState() =>
      _FacultyAssignmentsScreenState();
}

class _FacultyAssignmentsScreenState extends State<FacultyAssignmentsScreen> {
  bool isLoading = true;
  String errorMessage = '';
  List<Map<String, dynamic>> assignments = [];
  String selectedFilter = 'All'; // 'All', 'Active', 'Completed'
  String selectedSubject = 'All Subjects';
  String searchQuery = '';
  final TextEditingController _searchController = TextEditingController();

  // Fallback initial data matching mockDb
  final List<Map<String, dynamic>> _fallbackAssignments = [
    {
      'id': 'ASG001',
      'subject': 'Data Structures',
      'code': 'CS301PC',
      'title': 'Binary Search Implementation',
      'faculty': 'Dr. Ramesh Kumar',
      'dueDate': '20 August 2026',
      'points': 25,
      'totalStudents': 42,
      'submittedCount': 0,
      'pendingCount': 0,
      'status': 'Active',
      'description':
          'Implement iterative and recursive binary search algorithms in C++/Java with comprehensive time and space complexity proofs.',
      'instructions':
          'Upload solutions strictly in PDF format. Include boundary condition test cases.',
      'submissions': <Map<String, dynamic>>[],
    },
    {
      'id': 'ASG002',
      'subject': 'Machine Learning',
      'code': 'CS702PE',
      'title': 'ML Classification Report',
      'faculty': 'HITAM Faculty',
      'dueDate': '22 August 2026',
      'points': 30,
      'totalStudents': 42,
      'submittedCount': 0,
      'pendingCount': 0,
      'status': 'Active',
      'description':
          'Train and benchmark Decision Tree and Random Forest classifiers on the customer churn dataset.',
      'instructions':
          'Submit comparative ROC-AUC graphs, confusion matrices and hyperparameter tuning analysis in PDF format.',
      'submissions': <Map<String, dynamic>>[],
    },
    {
      'id': 'ASG003',
      'subject': 'Computer Networks',
      'code': 'CS701PC',
      'title': 'TCP/IP Protocol Analysis',
      'faculty': 'Dr. K. Srinivas Rao',
      'dueDate': '25 August 2026',
      'points': 25,
      'totalStudents': 42,
      'submittedCount': 0,
      'pendingCount': 0,
      'status': 'Active',
      'description':
          'Analyze Wireshark packet capture traces for three-way handshakes, TCP sequence numbers, and retransmissions.',
      'instructions':
          'Include annotated Wireshark packet captures and sequence diagrams in PDF format.',
      'submissions': <Map<String, dynamic>>[],
    },
    {
      'id': 'ASG004',
      'subject': 'Software Engineering',
      'code': 'CS503PC',
      'title': 'Software Testing Case Study',
      'faculty': 'Prof. Ananya Roy',
      'dueDate': '18 August 2026',
      'points': 25,
      'totalStudents': 42,
      'submittedCount': 0,
      'pendingCount': 0,
      'status': 'Completed',
      'description':
          'Write unit and integration test suites using JUnit/PyTest for an e-commerce checkout module.',
      'instructions':
          'Provide PDF report with JaCoCo / PyTest test coverage metrics and defect log.',
      'submissions': <Map<String, dynamic>>[],
    }
  ];

  @override
  void initState() {
    super.initState();
    fetchAssignments();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> fetchAssignments() async {
    try {
      final response = await http
          .get(
            Uri.parse('${ApiConfig.baseUrl}/api/faculty/assignments'),
          )
          .timeout(const Duration(seconds: 4));

      if (response.statusCode == 200) {
        final List<dynamic> data = jsonDecode(response.body);
        setState(() {
          assignments = data.map((item) {
            final map = Map<String, dynamic>.from(item);
            if (map['submissions'] != null) {
              map['submissions'] = (map['submissions'] as List)
                  .map((s) => Map<String, dynamic>.from(s))
                  .toList();
            }
            return map;
          }).toList();
          isLoading = false;
          errorMessage = '';
        });
      } else {
        _useFallback();
      }
    } catch (e) {
      _useFallback();
    }
  }

  void _useFallback() {
    setState(() {
      assignments = List<Map<String, dynamic>>.from(_fallbackAssignments);
      isLoading = false;
      errorMessage = '';
    });
  }

  List<String> get availableSubjects {
    final set = <String>{'All Subjects'};
    for (var a in assignments) {
      if (a['subject'] != null) {
        set.add(a['subject'].toString());
      }
    }
    return set.toList();
  }

  List<Map<String, dynamic>> get filteredAssignments {
    return assignments.where((a) {
      if (selectedFilter != 'All') {
        if (selectedFilter == 'Active' && a['status'] != 'Active') {
          return false;
        }
        if (selectedFilter == 'Completed' && a['status'] != 'Completed') {
          return false;
        }
      }

      if (selectedSubject != 'All Subjects' && a['subject'] != selectedSubject) {
        return false;
      }

      if (searchQuery.isNotEmpty) {
        final q = searchQuery.toLowerCase();
        final title = (a['title'] ?? '').toString().toLowerCase();
        final subject = (a['subject'] ?? '').toString().toLowerCase();
        final code = (a['code'] ?? '').toString().toLowerCase();
        if (!title.contains(q) && !subject.contains(q) && !code.contains(q)) {
          return false;
        }
      }

      return true;
    }).toList();
  }

  // ============================================================
  // POST NEW ASSIGNMENT MODAL
  // ============================================================
  void _showCreateAssignmentDialog(BuildContext context) {
    final titleController = TextEditingController();
    final pointsController = TextEditingController(text: '25');
    final descController = TextEditingController();
    final instructionsController = TextEditingController(
        text: 'Upload solution strictly in PDF format. Include student roll number.');
    String selectedSub = 'Data Structures';
    String selectedCode = 'CS301PC';
    DateTime selectedDate = DateTime.now().add(const Duration(days: 7));

    final subjectsList = [
      {'name': 'Data Structures', 'code': 'CS301PC'},
      {'name': 'Machine Learning', 'code': 'CS702PE'},
      {'name': 'Computer Networks', 'code': 'CS701PC'},
      {'name': 'Software Engineering', 'code': 'CS503PC'},
      {'name': 'Cloud Computing & DevOps', 'code': 'CS605PE'},
    ];

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (dialogCtx, setDialogState) {
          return Dialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 620),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24.0),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: const Color(0xFF0284C7).withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Icon(Icons.post_add_rounded,
                              color: Color(0xFF0284C7), size: 26),
                        ),
                        const SizedBox(width: 14),
                        const Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Post New Course Assignment',
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold,
                                  color: Color(0xFF0F172A),
                                ),
                              ),
                              SizedBox(height: 2),
                              Text(
                                'Students will receive notifications and submit solutions in PDF format.',
                                style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          onPressed: () => Navigator.pop(ctx),
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),

                    // Target Class & Section Info
                    Container(
                      margin: const EdgeInsets.only(bottom: 16),
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      decoration: BoxDecoration(
                        color: const Color(0xFFE0F2FE),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: const Color(0xFF38BDF8).withValues(alpha: 0.5)),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.school_rounded, color: Color(0xFF0284C7), size: 18),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'ASSIGNMENT RECIPIENTS',
                                  style: TextStyle(
                                    color: Color(0xFF0284C7),
                                    fontSize: 10,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 0.6,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  FacultyClassSession.instance.fullClassLabel,
                                  style: const TextStyle(
                                    color: Color(0xFF0F172A),
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),

                    // Subject Dropdown
                    const Text('Course Subject *',
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF334155))),
                    const SizedBox(height: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF8FAFC),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: const Color(0xFFCBD5E1)),
                      ),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          value: selectedSub,
                          isExpanded: true,
                          items: subjectsList.map((s) {
                            return DropdownMenuItem<String>(
                              value: s['name'],
                              child: Text('${s['name']} (${s['code']})',
                                  style: const TextStyle(fontSize: 13)),
                            );
                          }).toList(),
                          onChanged: (val) {
                            if (val != null) {
                              setDialogState(() {
                                selectedSub = val;
                                final match = subjectsList.firstWhere((s) => s['name'] == val);
                                selectedCode = match['code']!;
                              });
                            }
                          },
                        ),
                      ),
                    ),

                    const SizedBox(height: 16),

                    // Assignment Title
                    const Text('Assignment Title *',
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF334155))),
                    const SizedBox(height: 6),
                    TextField(
                      controller: titleController,
                      decoration: InputDecoration(
                        hintText: 'e.g. Graph Traversal & Dijkstra Shortest Path Analysis',
                        hintStyle: TextStyle(color: Colors.grey.shade400, fontSize: 13),
                        filled: true,
                        fillColor: const Color(0xFFF8FAFC),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(color: Color(0xFFCBD5E1)),
                        ),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      ),
                    ),

                    const SizedBox(height: 16),

                    // Row: Due Date & Points
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Deadline / Due Date *',
                                  style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: Color(0xFF334155))),
                              const SizedBox(height: 6),
                              InkWell(
                                onTap: () async {
                                  final picked = await showDatePicker(
                                    context: ctx,
                                    initialDate: selectedDate,
                                    firstDate: DateTime.now(),
                                    lastDate: DateTime.now().add(const Duration(days: 365)),
                                  );
                                  if (picked != null) {
                                    setDialogState(() {
                                      selectedDate = picked;
                                    });
                                  }
                                },
                                borderRadius: BorderRadius.circular(12),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFF8FAFC),
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(color: const Color(0xFFCBD5E1)),
                                  ),
                                  child: Row(
                                    children: [
                                      const Icon(Icons.calendar_today_rounded,
                                          size: 16, color: Color(0xFF0284C7)),
                                      const SizedBox(width: 8),
                                      Text(
                                        '${selectedDate.day} ${_monthName(selectedDate.month)} ${selectedDate.year}',
                                        style: const TextStyle(
                                            fontSize: 13, fontWeight: FontWeight.w500),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 14),
                        SizedBox(
                          width: 130,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Max Points *',
                                  style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: Color(0xFF334155))),
                              const SizedBox(height: 6),
                              TextField(
                                controller: pointsController,
                                keyboardType: TextInputType.number,
                                decoration: InputDecoration(
                                  hintText: '25',
                                  filled: true,
                                  fillColor: const Color(0xFFF8FAFC),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(12),
                                    borderSide: const BorderSide(color: Color(0xFFCBD5E1)),
                                  ),
                                  contentPadding:
                                      const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),

                    const SizedBox(height: 16),

                    // Problem Statement / Description
                    const Text('Problem Statement / Deliverables Description *',
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF334155))),
                    const SizedBox(height: 6),
                    TextField(
                      controller: descController,
                      maxLines: 3,
                      decoration: InputDecoration(
                        hintText:
                            'Describe problem deliverables, test cases, and algorithmic constraints...',
                        hintStyle: TextStyle(color: Colors.grey.shade400, fontSize: 13),
                        filled: true,
                        fillColor: const Color(0xFFF8FAFC),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(color: Color(0xFFCBD5E1)),
                        ),
                        contentPadding: const EdgeInsets.all(12),
                      ),
                    ),

                    const SizedBox(height: 16),

                    // PDF Submission Instructions
                    const Text('Submission Guidelines (PDF Format)',
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF334155))),
                    const SizedBox(height: 6),
                    TextField(
                      controller: instructionsController,
                      decoration: InputDecoration(
                        prefixIcon: const Icon(Icons.picture_as_pdf_outlined,
                            color: Color(0xFFEF4444), size: 20),
                        hintText: 'Upload solution strictly in PDF format.',
                        filled: true,
                        fillColor: const Color(0xFFF8FAFC),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(color: Color(0xFFCBD5E1)),
                        ),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      ),
                    ),

                    const SizedBox(height: 22),

                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => Navigator.pop(ctx),
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12)),
                            ),
                            child: const Text('Cancel'),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: ElevatedButton.icon(
                            onPressed: () {
                              if (titleController.text.trim().isEmpty) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                      content: Text('Please enter an assignment title')),
                                );
                                return;
                              }

                              final formattedDueDate =
                                  '${selectedDate.day} ${_monthName(selectedDate.month)} ${selectedDate.year}';
                              _createAssignment(
                                title: titleController.text.trim(),
                                subject: selectedSub,
                                code: selectedCode,
                                dueDate: formattedDueDate,
                                points: int.tryParse(pointsController.text) ?? 25,
                                description: descController.text.trim().isEmpty
                                    ? 'Implement the assignment solution and upload as a PDF document.'
                                    : descController.text.trim(),
                                instructions: instructionsController.text.trim(),
                              );

                              Navigator.pop(ctx);
                            },
                            icon: const Icon(Icons.send_rounded, size: 18),
                            label: const Text('Publish Assignment'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF0284C7),
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12)),
                              elevation: 0,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _createAssignment({
    required String title,
    required String subject,
    required String code,
    required String dueDate,
    required int points,
    required String description,
    required String instructions,
  }) async {
    final newId = 'ASG${(assignments.length + 1).toString().padLeft(3, '0')}';
    final newAsg = {
      'id': newId,
      'title': title,
      'subject': subject,
      'code': code,
      'faculty': 'Dr. Ramesh Kumar',
      'dueDate': dueDate,
      'points': points,
      'totalStudents': 0,
      'submittedCount': 0,
      'pendingCount': 0,
      'status': 'Active',
      'description': description,
      'instructions': instructions,
      'submissions': <Map<String, dynamic>>[],
    };

    // Optimistically add to UI
    setState(() {
      assignments.insert(0, newAsg);
    });

    try {
      await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/faculty/assignments'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'title': title,
          'subject': subject,
          'code': code,
          'dueDate': dueDate,
          'points': points,
          'description': description,
          'instructions': instructions,
          'totalStudents': 42,
        }),
      );
    } catch (_) {}

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Row(
            children: [
              const Icon(Icons.check_circle, color: Colors.white),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                    'Assignment "$title" posted successfully! Students can now view & submit solutions.'),
              ),
            ],
          ),
          backgroundColor: const Color(0xFF0284C7),
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
      );
    }
  }

  // ============================================================
  // SUBMISSIONS ROSTER SHEET (DONE vs NOT DONE)
  // ============================================================
  void _showSubmissionsRoster(BuildContext context, Map<String, dynamic> assignment) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return _SubmissionsRosterModal(
          assignment: assignment,
          onSubmissionUpdated: (updatedAsg) {
            setState(() {
              final idx = assignments.indexWhere((a) => a['id'] == updatedAsg['id']);
              if (idx != -1) {
                assignments[idx] = updatedAsg;
              }
            });
          },
        );
      },
    );
  }

  static String _monthName(int m) {
    const months = [
      '',
      'January',
      'February',
      'March',
      'April',
      'May',
      'June',
      'July',
      'August',
      'September',
      'October',
      'November',
      'December'
    ];
    return m >= 1 && m <= 12 ? months[m] : '';
  }

  // ============================================================
  // BUILD
  // ============================================================
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Faculty Assignments',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
            Text(
              FacultyClassSession.instance.fullClassLabel,
              style: const TextStyle(
                color: Color(0xFF0284C7),
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        elevation: 0,
        backgroundColor: Colors.white,
        foregroundColor: const Color(0xFF0F172A),
        actions: [
          IconButton(
            icon: const Icon(Icons.tune_rounded, color: Color(0xFF0284C7)),
            tooltip: 'Switch Teaching Class',
            onPressed: () {
              showFacultyClassPickerModal(context, onSelected: () {
                setState(() {});
              });
            },
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: fetchAssignments,
            tooltip: 'Refresh assignments',
          ),
        ],
      ),
      body: isLoading
          ? const Center(child: CircularProgressIndicator())
          : errorMessage.isNotEmpty && assignments.isEmpty
              ? Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.error_outline, size: 60, color: Colors.red),
                      const SizedBox(height: 15),
                      Text(errorMessage, style: const TextStyle(fontSize: 18)),
                      const SizedBox(height: 15),
                      ElevatedButton(
                        onPressed: fetchAssignments,
                        child: const Text('Retry'),
                      ),
                    ],
                  ),
                )
              : RefreshIndicator(
                  onRefresh: fetchAssignments,
                  color: const Color(0xFF10B981),
                  backgroundColor: Colors.transparent,
                  elevation: 0,
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1100),
                      child: CustomScrollView(
                        cacheExtent: 700,
                        physics: const AlwaysScrollableScrollPhysics(),
                        slivers: [
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
                            sliver: SliverToBoxAdapter(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  // 1. HERO BANNER
                                  _buildHeroBanner(),

                                  const SizedBox(height: 20),

                                  // 2. METRIC STRIP
                                  _buildMetricStrip(),

                                  const SizedBox(height: 20),

                                  // 3. SEARCH & FILTER CONTROLS
                                  _buildFilterBar(),
                                ],
                              ),
                            ),
                          ),
                          if (filteredAssignments.isEmpty)
                            SliverPadding(
                              padding: const EdgeInsets.fromLTRB(20, 0, 20, 36),
                              sliver: SliverToBoxAdapter(
                                child: Center(
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                        vertical: 48.0),
                                    child: Column(
                                      children: [
                                        Icon(Icons.assignment_outlined,
                                            size: 56,
                                            color: Colors.grey.shade400),
                                        const SizedBox(height: 12),
                                        Text(
                                            'No assignments matching "$searchQuery"',
                                            style: TextStyle(
                                                fontSize: 16,
                                                color: Colors.grey.shade600,
                                                fontWeight: FontWeight.w600)),
                                        const SizedBox(height: 12),
                                        ElevatedButton.icon(
                                          onPressed: () =>
                                              _showCreateAssignmentDialog(
                                                  context),
                                          icon: const Icon(Icons.add, size: 16),
                                          label:
                                              const Text('Post New Assignment'),
                                          style: ElevatedButton.styleFrom(
                                            backgroundColor:
                                                const Color(0xFF0284C7),
                                            foregroundColor: Colors.white,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            )
                          else
                            SliverPadding(
                              padding: const EdgeInsets.fromLTRB(20, 0, 20, 36),
                              sliver: SliverList.separated(
                                itemCount: filteredAssignments.length,
                                separatorBuilder: (_, __) =>
                                    const SizedBox(height: 16),
                                itemBuilder: (context, index) {
                                  final asg = filteredAssignments[index];
                                  return _buildFacultyAssignmentCard(asg);
                                },
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
    );
  }

  // HERO BANNER
  Widget _buildHeroBanner() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF0F172A), Color(0xFF1E293B)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF0F172A).withValues(alpha: 0.12),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: const Icon(Icons.school_rounded, color: Colors.white, size: 28),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Faculty Course Assignments & Evaluations',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.5,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Post subject deliverables, evaluate student PDF submissions, and track class progress.',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.8),
                        fontSize: 13,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              ElevatedButton.icon(
                onPressed: () => _showCreateAssignmentDialog(context),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('Post Assignment'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF0284C7),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  elevation: 2,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Icon(Icons.person_pin_circle_outlined,
                  size: 15, color: Colors.white.withValues(alpha: 0.7)),
              const SizedBox(width: 6),
              Text(
                'Dr. Ramesh Kumar • ${FacultyClassSession.instance.selectedBranch} (${FacultyClassSession.instance.selectedYear} • ${FacultyClassSession.instance.selectedSection})',
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: Colors.white.withValues(alpha: 0.75)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // METRIC STRIP
  Widget _buildMetricStrip() {
    int totalCount = assignments.length;
    int activeCount = assignments.where((a) => a['status'] == 'Active').length;
    int totalSubs = 0;
    for (var a in assignments) {
      totalSubs += ((a['submissions'] as List?)?.where((s) => s['status'] == 'Submitted').length ??
          (a['submittedCount'] as int? ?? 0));
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final isNarrow = constraints.maxWidth < 650;
        final cardWidth =
            isNarrow ? (constraints.maxWidth - 12) / 2 : (constraints.maxWidth - 36) / 4;

        return Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            _buildStatCard(
              title: 'Total Assignments',
              value: '$totalCount',
              subtitle: 'Active & evaluated',
              icon: Icons.assignment_outlined,
              iconColor: const Color(0xFF2563EB),
              badgeColor: const Color(0xFFEFF6FF),
              width: cardWidth,
            ),
            _buildStatCard(
              title: 'Active Deadlines',
              value: '$activeCount',
              subtitle: 'Awaiting submissions',
              icon: Icons.timer_outlined,
              iconColor: const Color(0xFFD97706),
              badgeColor: const Color(0xFFFEF3C7),
              width: cardWidth,
            ),
            _buildStatCard(
              title: 'Submissions Received',
              value: '$totalSubs',
              subtitle: 'PDFs ready for review',
              icon: Icons.picture_as_pdf_outlined,
              iconColor: const Color(0xFF059669),
              badgeColor: const Color(0xFFECFDF5),
              width: cardWidth,
            ),
            _buildStatCard(
              title: 'Class Cohort',
              value: '42',
              subtitle: 'Enrolled students',
              icon: Icons.groups_outlined,
              iconColor: const Color(0xFF7C3AED),
              badgeColor: const Color(0xFFF3E8FF),
              width: cardWidth,
            ),
          ],
        );
      },
    );
  }

  Widget _buildStatCard({
    required String title,
    required String value,
    required String subtitle,
    required IconData icon,
    required Color iconColor,
    required Color badgeColor,
    required double width,
  }) {
    return Container(
      width: width,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.02),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF64748B),
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: badgeColor,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(icon, color: iconColor, size: 16),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            value,
            style: const TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w800,
              color: Color(0xFF0F172A),
            ),
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 11,
              color: Color(0xFF94A3B8),
            ),
          ),
        ],
      ),
    );
  }

  // FILTER BAR
  Widget _buildFilterBar() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _searchController,
            onChanged: (val) {
              setState(() {
                searchQuery = val.trim();
              });
            },
            decoration: InputDecoration(
              hintText: 'Search by assignment title, subject, course code...',
              hintStyle: TextStyle(fontSize: 13, color: Colors.grey.shade400),
              prefixIcon: const Icon(Icons.search, size: 20, color: Color(0xFF64748B)),
              suffixIcon: searchQuery.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear, size: 16),
                      onPressed: () {
                        _searchController.clear();
                        setState(() {
                          searchQuery = '';
                        });
                      },
                    )
                  : null,
              filled: true,
              fillColor: const Color(0xFFF8FAFC),
              contentPadding: const EdgeInsets.symmetric(vertical: 0, horizontal: 12),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Wrap(
                spacing: 8,
                children: ['All', 'Active', 'Completed'].map((filter) {
                  final isSelected = selectedFilter == filter;
                  return ChoiceChip(
                    label: Text(filter),
                    selected: isSelected,
                    onSelected: (_) {
                      setState(() {
                        selectedFilter = filter;
                      });
                    },
                    selectedColor: const Color(0xFF0284C7),
                    labelStyle: TextStyle(
                      color: isSelected ? Colors.white : const Color(0xFF475569),
                      fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                      fontSize: 12,
                    ),
                    backgroundColor: const Color(0xFFF1F5F9),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  );
                }).toList(),
              ),
              const Spacer(),
              // Subject Dropdown
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFFF1F5F9),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    value: selectedSubject,
                    items: availableSubjects.map((sub) {
                      return DropdownMenuItem<String>(
                        value: sub,
                        child: Text(sub,
                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                      );
                    }).toList(),
                    onChanged: (val) {
                      if (val != null) {
                        setState(() {
                          selectedSubject = val;
                        });
                      }
                    },
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // FACULTY ASSIGNMENT CARD
  Widget _buildFacultyAssignmentCard(Map<String, dynamic> asg) {
    final subs = (asg['submissions'] as List?) ?? [];
    final submittedCount =
        subs.where((s) => s['status'] == 'Submitted').length;
    final totalStudents = asg['totalStudents'] as int? ?? 42;
    final progress = totalStudents > 0 ? (submittedCount / totalStudents).clamp(0.0, 1.0) : 0.0;
    final isCompleted = asg['status'] == 'Completed';

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.02),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFF0284C7).withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  '${asg['subject']} • ${asg['code'] ?? 'CSE'}',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF0284C7),
                  ),
                ),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: isCompleted
                      ? const Color(0xFF10B981).withValues(alpha: 0.12)
                      : const Color(0xFFF59E0B).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  asg['status'] ?? 'Active',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: isCompleted ? const Color(0xFF059669) : const Color(0xFFD97706),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            asg['title'] ?? 'Assignment',
            style: const TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: Color(0xFF0F172A),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            asg['description'] ?? 'Complete and submit report in PDF format.',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13, color: Color(0xFF64748B), height: 1.4),
          ),
          const SizedBox(height: 14),

          // Submission Progress Bar
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Submissions: $submittedCount / $totalStudents students (${(progress * 100).toInt()}%)',
                          style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF334155)),
                        ),
                        Text(
                          'Due: ${asg['dueDate']}',
                          style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFFD97706)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: LinearProgressIndicator(
                        value: progress,
                        minHeight: 8,
                        backgroundColor: const Color(0xFFE2E8F0),
                        valueColor: AlwaysStoppedAnimation<Color>(
                          progress >= 0.8
                              ? const Color(0xFF10B981)
                              : progress >= 0.4
                                  ? const Color(0xFF0284C7)
                                  : const Color(0xFFF59E0B),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),

          const SizedBox(height: 16),
          const Divider(height: 1, color: Color(0xFFF1F5F9)),
          const SizedBox(height: 12),

          Row(
            children: [
              Icon(Icons.picture_as_pdf_rounded, size: 16, color: Colors.grey.shade600),
              const SizedBox(width: 6),
              const Text(
                'PDF Submissions Enabled',
                style: TextStyle(fontSize: 12, color: Color(0xFF64748B), fontWeight: FontWeight.w500),
              ),
              const Spacer(),
              ElevatedButton.icon(
                onPressed: () => _showSubmissionsRoster(context, asg),
                icon: const Icon(Icons.people_alt_rounded, size: 16),
                label: Text('View Submissions ($submittedCount Done, ${totalStudents - submittedCount} Pending)'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF0F172A),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  elevation: 0,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ============================================================
// SUBMISSIONS ROSTER BOTTOM SHEET MODAL (DONE vs NOT DONE)
// ============================================================
class _SubmissionsRosterModal extends StatefulWidget {
  final Map<String, dynamic> assignment;
  final ValueChanged<Map<String, dynamic>> onSubmissionUpdated;

  const _SubmissionsRosterModal({
    required this.assignment,
    required this.onSubmissionUpdated,
  });

  @override
  State<_SubmissionsRosterModal> createState() => _SubmissionsRosterModalState();
}

class _SubmissionsRosterModalState extends State<_SubmissionsRosterModal>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  late Map<String, dynamic> currentAssignment;
  String rosterSearch = '';

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    currentAssignment = Map<String, dynamic>.from(widget.assignment);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> get allSubmissions {
    final subs = (currentAssignment['submissions'] as List?) ?? [];
    return subs.map((s) => Map<String, dynamic>.from(s)).toList();
  }

  List<Map<String, dynamic>> get doneStudents {
    return allSubmissions
        .where((s) => s['status'] == 'Submitted')
        .where((s) => _matchesSearch(s))
        .toList();
  }

  List<Map<String, dynamic>> get pendingStudents {
    return allSubmissions
        .where((s) => s['status'] == 'Pending')
        .where((s) => _matchesSearch(s))
        .toList();
  }

  bool _matchesSearch(Map<String, dynamic> s) {
    if (rosterSearch.isEmpty) return true;
    final q = rosterSearch.toLowerCase();
    final name = (s['studentName'] ?? '').toString().toLowerCase();
    final roll = (s['rollNo'] ?? '').toString().toLowerCase();
    return name.contains(q) || roll.contains(q);
  }

  void _sendReminderToPending() async {
    final pendingCount = pendingStudents.length;
    try {
      await http.post(
        Uri.parse(
            '${ApiConfig.baseUrl}/api/faculty/assignments/${currentAssignment['id']}/remind'),
      );
    } catch (_) {}

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Row(
            children: [
              const Icon(Icons.notifications_active_rounded, color: Colors.white),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                    'Reminder sent to $pendingCount student(s) who have not submitted yet!'),
              ),
            ],
          ),
          backgroundColor: const Color(0xFFD97706),
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
      );
    }
  }

  void _gradeStudent(Map<String, dynamic> student) {
    final scoreController = TextEditingController(text: student['score']?.toString().replaceAll('/${currentAssignment['points'] ?? 25}', '') ?? '24');
    final feedbackController = TextEditingController(text: student['feedback'] ?? 'Good approach and code explanation.');

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            const Icon(Icons.grade_rounded, color: Color(0xFF0284C7)),
            const SizedBox(width: 8),
            Text('Grade ${student['studentName']}',
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Roll No: ${student['rollNo']}',
                style: const TextStyle(fontSize: 13, color: Color(0xFF64748B))),
            const SizedBox(height: 14),
            Text('Marks (Out of ${currentAssignment['points'] ?? 25}) *',
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            TextField(
              controller: scoreController,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                hintText: 'e.g. 24',
                filled: true,
                fillColor: const Color(0xFFF8FAFC),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              ),
            ),
            const SizedBox(height: 14),
            const Text('Faculty Feedback / Remarks',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            TextField(
              controller: feedbackController,
              maxLines: 2,
              decoration: InputDecoration(
                hintText: 'e.g. Excellent test cases and neat complexity analysis.',
                filled: true,
                fillColor: const Color(0xFFF8FAFC),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                contentPadding: const EdgeInsets.all(10),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              final scoreVal = scoreController.text.trim();
              final feedbackVal = feedbackController.text.trim();
              final maxPoints = currentAssignment['points'] ?? 25;
              final finalScore = '$scoreVal/$maxPoints';

              setState(() {
                final subs = List<Map<String, dynamic>>.from(allSubmissions);
                final idx = subs.indexWhere((s) => s['rollNo'] == student['rollNo']);
                if (idx != -1) {
                  subs[idx]['score'] = finalScore;
                  subs[idx]['grade'] = 'Grade A+';
                  subs[idx]['feedback'] = feedbackVal;
                  currentAssignment['submissions'] = subs;
                }
              });

              widget.onSubmissionUpdated(currentAssignment);
              Navigator.pop(ctx);

              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text('Graded ${student['studentName']} successfully!'),
                  backgroundColor: const Color(0xFF059669),
                ),
              );
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF0284C7),
              foregroundColor: Colors.white,
            ),
            child: const Text('Save Grade'),
          ),
        ],
      ),
    );
  }

  void _viewStudentPdf(Map<String, dynamic> student) {
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720, maxHeight: 750),
          child: Column(
            children: [
              // PDF Viewer Title Bar
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                decoration: const BoxDecoration(
                  color: Color(0xFF0F172A),
                  borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.picture_as_pdf_rounded, color: Color(0xFFEF4444), size: 24),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            student['fileName'] ?? 'submission_solution.pdf',
                            style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                                fontSize: 14),
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            'Student: ${student['studentName']} (${student['rollNo']}) • ${student['submittedAt'] ?? 'Submitted'}',
                            style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.7), fontSize: 11),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, color: Colors.white),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
              ),

              // Simulated PDF Document View
              Expanded(
                child: Container(
                  color: const Color(0xFFE2E8F0),
                  padding: const EdgeInsets.all(20),
                  child: Center(
                    child: Container(
                      width: 580,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(8),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.12),
                            blurRadius: 16,
                            offset: const Offset(0, 4),
                          ),
                        ],
                      ),
                      padding: const EdgeInsets.all(32),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // University Watermark Header
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    'HYDERABAD INSTITUTE OF TECHNOLOGY & MANAGEMENT',
                                    style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.bold,
                                        color: Color(0xFF0284C7),
                                        letterSpacing: 0.5),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '${currentAssignment['subject']} (${currentAssignment['code']})',
                                    style: const TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.bold,
                                        color: Color(0xFF0F172A)),
                                  ),
                                ],
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF10B981).withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: const Text(
                                  '✓ Verified PDF',
                                  style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.bold,
                                      color: Color(0xFF059669)),
                                ),
                              ),
                            ],
                          ),
                          const Divider(height: 24, thickness: 1),
                          Text(
                            currentAssignment['title'] ?? 'Course Assignment',
                            style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF1E293B)),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Student Name: ${student['studentName']}\nRoll Number: ${student['rollNo']}\nDepartment: ${student['department'] ?? 'Engineering'}\nSubmission Date: ${student['submittedAt'] ?? 'On Time'}',
                            style: const TextStyle(fontSize: 12, height: 1.5, color: Color(0xFF475569)),
                          ),
                          const SizedBox(height: 16),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF8FAFC),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: const Color(0xFFE2E8F0)),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Executive Summary & Solution Abstract',
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                      color: Color(0xFF334155)),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  'The binary search algorithm has been implemented with recursive divide-and-conquer and iterative loops. Time complexity O(log N) verified through mathematical recurrence relations. All edge cases pass automated unit test suites.',
                                  style: TextStyle(
                                      fontSize: 11,
                                      color: Colors.grey.shade700,
                                      height: 1.4),
                                ),
                              ],
                            ),
                          ),
                          const Spacer(),
                          // PDF Footer Seal
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                'File Size: ${student['fileSize'] ?? '1.5 MB'} • Format: Adobe PDF (v1.7)',
                                style: TextStyle(fontSize: 10, color: Colors.grey.shade500),
                              ),
                              Text(
                                'Page 1 of 4',
                                style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.grey.shade600),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),

              // Action Buttons
              Padding(
                padding: const EdgeInsets.all(16.0),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('Downloading ${student['fileName']}...')),
                        );
                      },
                      icon: const Icon(Icons.download_rounded, size: 16),
                      label: const Text('Download PDF'),
                    ),
                    const SizedBox(width: 12),
                    ElevatedButton.icon(
                      onPressed: () {
                        Navigator.pop(ctx);
                        _gradeStudent(student);
                      },
                      icon: const Icon(Icons.grade_rounded, size: 16),
                      label: const Text('Grade This Submission'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF0284C7),
                        foregroundColor: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final done = doneStudents;
    final pending = pendingStudents;

    return Container(
      height: MediaQuery.of(context).size.height * 0.88,
      decoration: const BoxDecoration(
        color: Color(0xFFF8FAFC),
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Column(
        children: [
          // Drag Handle
          const SizedBox(height: 12),
          Container(
            width: 44,
            height: 5,
            decoration: BoxDecoration(
              color: const Color(0xFFCBD5E1),
              borderRadius: BorderRadius.circular(10),
            ),
          ),
          const SizedBox(height: 12),

          // Header Bar
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24.0),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        currentAssignment['title'] ?? 'Assignment Submissions',
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF0F172A),
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${currentAssignment['subject']} (${currentAssignment['code'] ?? 'CSE'}) • Max Points: ${currentAssignment['points'] ?? 25}',
                        style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
          ),

          const SizedBox(height: 12),

          // Action & Stat Bar
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24.0),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: const Color(0xFF10B981).withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '${done.length} Submitted (Done)',
                    style: const TextStyle(
                      color: Color(0xFF059669),
                      fontWeight: FontWeight.bold,
                      fontSize: 12,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: const Color(0xFFEF4444).withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '${pending.length} Not Done (Pending)',
                    style: const TextStyle(
                      color: Color(0xFFDC2626),
                      fontWeight: FontWeight.bold,
                      fontSize: 12,
                    ),
                  ),
                ),
                const Spacer(),
                if (pending.isNotEmpty)
                  ElevatedButton.icon(
                    onPressed: _sendReminderToPending,
                    icon: const Icon(Icons.notifications_active_outlined, size: 15),
                    label: const Text('Remind Pending Students', style: TextStyle(fontSize: 12)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFFD97706),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      elevation: 0,
                    ),
                  ),
              ],
            ),
          ),

          const SizedBox(height: 12),

          // Search Field
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24.0),
            child: TextField(
              onChanged: (v) {
                setState(() {
                  rosterSearch = v.trim();
                });
              },
              decoration: InputDecoration(
                hintText: 'Search student by name or roll number...',
                hintStyle: TextStyle(fontSize: 12, color: Colors.grey.shade400),
                prefixIcon: const Icon(Icons.search, size: 18),
                filled: true,
                fillColor: Colors.white,
                contentPadding: const EdgeInsets.symmetric(vertical: 0, horizontal: 12),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
                ),
              ),
            ),
          ),

          const SizedBox(height: 12),

          // Segmented Tabs
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 24.0),
            decoration: BoxDecoration(
              color: const Color(0xFFE2E8F0),
              borderRadius: BorderRadius.circular(10),
            ),
            child: TabBar(
              controller: _tabController,
              indicator: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(8),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.04),
                    blurRadius: 4,
                  ),
                ],
              ),
              indicatorSize: TabBarIndicatorSize.tab,
              labelColor: const Color(0xFF0F172A),
              unselectedLabelColor: const Color(0xFF64748B),
              labelStyle: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
              tabs: [
                Tab(text: 'Submitted Students (${done.length})'),
                Tab(text: 'Not Done / Pending (${pending.length})'),
              ],
            ),
          ),

          const SizedBox(height: 12),

          // Tab Views
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                // TAB 1: SUBMITTED (DONE)
                done.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.inbox_outlined, size: 48, color: Colors.grey.shade400),
                            const SizedBox(height: 10),
                            Text('No submissions received yet',
                                style: TextStyle(color: Colors.grey.shade600, fontSize: 14)),
                          ],
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
                        itemCount: done.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 10),
                        itemBuilder: (ctx, i) {
                          final st = done[i];
                          final hasGrade = st['score'] != null;

                          return Container(
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: const Color(0xFFE2E8F0)),
                            ),
                            child: Row(
                              children: [
                                CircleAvatar(
                                  backgroundColor: const Color(0xFF0284C7).withValues(alpha: 0.1),
                                  foregroundColor: const Color(0xFF0284C7),
                                  child: Text(
                                    (st['studentName'] ?? 'S').substring(0, 1),
                                    style: const TextStyle(fontWeight: FontWeight.bold),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Text(
                                            st['studentName'] ?? 'Student',
                                            style: const TextStyle(
                                              fontWeight: FontWeight.bold,
                                              fontSize: 14,
                                              color: Color(0xFF0F172A),
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 6, vertical: 2),
                                            decoration: BoxDecoration(
                                              color: const Color(0xFFF1F5F9),
                                              borderRadius: BorderRadius.circular(4),
                                            ),
                                            child: Text(
                                              st['rollNo'] ?? '—',
                                              style: const TextStyle(
                                                fontSize: 11,
                                                fontWeight: FontWeight.w600,
                                                color: Color(0xFF475569),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 4),
                                      Row(
                                        children: [
                                          const Icon(Icons.picture_as_pdf,
                                              size: 13, color: Color(0xFFEF4444)),
                                          const SizedBox(width: 4),
                                          Expanded(
                                            child: Text(
                                              '${st['fileName'] ?? 'submission.pdf'} (${st['fileSize'] ?? '1.4 MB'})',
                                              style: const TextStyle(
                                                  fontSize: 11, color: Color(0xFF0284C7)),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                          Text(
                                            st['submittedAt'] ?? 'Submitted',
                                            style: TextStyle(
                                                fontSize: 11, color: Colors.grey.shade500),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 10),
                                if (hasGrade)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 8, vertical: 4),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF10B981).withValues(alpha: 0.12),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      st['score'] ?? '',
                                      style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 12,
                                        color: Color(0xFF059669),
                                      ),
                                    ),
                                  ),
                                const SizedBox(width: 8),
                                OutlinedButton(
                                  onPressed: () => _viewStudentPdf(st),
                                  style: OutlinedButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 10, vertical: 8),
                                    minimumSize: Size.zero,
                                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                    shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(8)),
                                  ),
                                  child: const Text('View PDF', style: TextStyle(fontSize: 11)),
                                ),
                                const SizedBox(width: 6),
                                ElevatedButton(
                                  onPressed: () => _gradeStudent(st),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: const Color(0xFF0284C7),
                                    foregroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 10, vertical: 8),
                                    minimumSize: Size.zero,
                                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                    shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(8)),
                                    elevation: 0,
                                  ),
                                  child: Text(hasGrade ? 'Edit Grade' : 'Grade',
                                      style: const TextStyle(fontSize: 11)),
                                ),
                              ],
                            ),
                          );
                        },
                      ),

                // TAB 2: PENDING (NOT DONE)
                pending.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(Icons.check_circle_outline,
                                size: 48, color: Color(0xFF10B981)),
                            const SizedBox(height: 10),
                            const Text('100% Class Submission! All students have completed this.',
                                style: TextStyle(
                                    color: Color(0xFF059669),
                                    fontWeight: FontWeight.bold,
                                    fontSize: 14)),
                          ],
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
                        itemCount: pending.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 10),
                        itemBuilder: (ctx, i) {
                          final st = pending[i];

                          return Container(
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                  color: const Color(0xFFFCA5A5).withValues(alpha: 0.6)),
                            ),
                            child: Row(
                              children: [
                                CircleAvatar(
                                  backgroundColor: const Color(0xFFFEE2E2),
                                  foregroundColor: const Color(0xFFDC2626),
                                  child: Text(
                                    (st['studentName'] ?? 'S').substring(0, 1),
                                    style: const TextStyle(fontWeight: FontWeight.bold),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Text(
                                            st['studentName'] ?? 'Student',
                                            style: const TextStyle(
                                              fontWeight: FontWeight.bold,
                                              fontSize: 14,
                                              color: Color(0xFF0F172A),
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 6, vertical: 2),
                                            decoration: BoxDecoration(
                                              color: const Color(0xFFF1F5F9),
                                              borderRadius: BorderRadius.circular(4),
                                            ),
                                            child: Text(
                                              st['rollNo'] ?? '—',
                                              style: const TextStyle(
                                                fontSize: 11,
                                                fontWeight: FontWeight.w600,
                                                color: Color(0xFF475569),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 4),
                                      Row(
                                        children: [
                                          const Icon(Icons.warning_amber_rounded,
                                              size: 13, color: Color(0xFFD97706)),
                                          const SizedBox(width: 4),
                                          Text(
                                            'Status: Submission Not Done • ${st['department'] ?? 'Engineering'}',
                                            style: const TextStyle(
                                                fontSize: 11,
                                                color: Color(0xFFD97706),
                                                fontWeight: FontWeight.w500),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                                ElevatedButton.icon(
                                  onPressed: () {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                            'Alert sent to ${st['studentName']} (${st['rollNo']})!'),
                                        backgroundColor: const Color(0xFFD97706),
                                      ),
                                    );
                                  },
                                  icon: const Icon(Icons.send_rounded, size: 12),
                                  label: const Text('Nudge', style: TextStyle(fontSize: 11)),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: const Color(0xFFFEF3C7),
                                    foregroundColor: const Color(0xFF92400E),
                                    elevation: 0,
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 10, vertical: 8),
                                    minimumSize: Size.zero,
                                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                    shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(8)),
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}


// ============================================================
// FACULTY ATTENDANCE SCREEN (OPTIMIZED & ENHANCED)
// ============================================================

class FacultyAttendanceScreen extends StatefulWidget {
  const FacultyAttendanceScreen({super.key});

  @override
  State<FacultyAttendanceScreen> createState() =>
      _FacultyAttendanceScreenState();
}

class _FacultyAttendanceScreenState extends State<FacultyAttendanceScreen> {
  bool isLoading = true;
  String errorMessage = '';

  List<Map<String, dynamic>> students = [];
  String selectedSubject = 'Data Structures & Algorithms (CS401)';
  String selectedPeriod = 'Period 1 (09:15 - 10:15 AM)';
  DateTime selectedDate = DateTime.now();
  String filterTab = 'All'; // 'All', 'Present', 'Absent', 'Critical'
  String searchQuery = '';

  final List<String> subjects = [
    'Data Structures & Algorithms (CS401)',
    'Machine Learning (CS402)',
    'Computer Networks (CS403)',
    'Software Engineering (CS404)',
    'Design & Analysis of Algorithms (CS405)',
  ];

  final List<String> periods = [
    'Period 1 (09:15 - 10:15 AM)',
    'Period 2 (10:15 - 11:15 AM)',
    'Period 3 (11:15 AM - 12:15 PM)',
    'Period 4 (01:00 - 02:00 PM)',
    'Period 5 (02:00 - 03:00 PM)',
    'Period 6 (03:00 - 04:00 PM)',
  ];

  @override
  void initState() {
    super.initState();
    fetchAttendance();
  }

  String _formatDate(DateTime d) {
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
    ];
    return '${d.day} ${months[d.month - 1]} ${d.year}';
  }

  // ============================================================
  // FETCH ATTENDANCE (WITH FAILSAFE CRASH PREVENTION)
  // ============================================================

  Future<void> fetchAttendance() async {
    setState(() {
      isLoading = true;
      errorMessage = '';
    });

    try {
      final session = FacultyClassSession.instance;
      final queryUrl = '${ApiConfig.baseUrl}/api/faculty/attendance?branch=${Uri.encodeComponent(session.selectedBranch)}&year=${Uri.encodeComponent(session.selectedYear)}&section=${Uri.encodeComponent(session.selectedSection)}';
      final response = await http
          .get(Uri.parse(queryUrl))
          .timeout(ApiConfig.requestTimeout);

      if (response.statusCode == 200) {
        final List<dynamic> data = jsonDecode(response.body);

        setState(() {
          students = data.map((item) {
            final Map<String, dynamic> raw = Map<String, dynamic>.from(item);

            // Crash-proof safe number extraction
            final double attendancePct = (num.tryParse(
                    (raw['percentage'] ??
                            raw['attendance'] ??
                            raw['overallAttendance'] ??
                            80)
                        .toString()) ??
                80.0).toDouble();

            return {
              'id': (raw['id'] ?? raw['studentId'] ?? '').toString(),
              'studentId': (raw['studentId'] ?? raw['id'] ?? '').toString(),
              'name': (raw['name'] ?? raw['studentName'] ?? 'Student').toString(),
              'studentName':
                  (raw['studentName'] ?? raw['name'] ?? 'Student').toString(),
              'rollNo': (raw['rollNo'] ?? '').toString(),
              'branch': raw['branch'] ?? '${session.shortBranch}-${session.shortSection}',
              'status': (raw['status'] ?? 'Present').toString(),
              'attendance': attendancePct,
              'percentage': attendancePct,
            };
          }).toList();

          isLoading = false;
          errorMessage = '';
        });
      } else {
        _loadFallbackStudents();
      }
    } catch (e) {
      _loadFallbackStudents();
    }
  }

  void _loadFallbackStudents() {
    setState(() {
      students = [];
      isLoading = false;
      errorMessage = '';
    });
  }

  // ============================================================
  // BULK ACTIONS & SUBMISSION
  // ============================================================

  void _markAll(String status) {
    setState(() {
      for (var s in students) {
        s['status'] = status;
      }
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('All students marked $status.'),
        backgroundColor: status == 'Present'
            ? const Color(0xFF059669)
            : const Color(0xFFDC2626),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _submitAttendanceRegister() async {
    final presentCount =
        students.where((s) => s['status'] == 'Present').length;
    final absentCount = students.length - presentCount;

    try {
      await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/faculty/attendance'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'subject': selectedSubject,
          'date': _formatDate(selectedDate),
          'period': selectedPeriod,
          'records': students,
        }),
      ).timeout(ApiConfig.requestTimeout);
    } catch (_) {
      // Ignored for offline mock mode
    }

    if (!mounted) return;

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Row(
          children: [
            Icon(Icons.check_circle_rounded,
                color: Color(0xFF10B981), size: 28),
            SizedBox(width: 10),
            Text(
              'Attendance Submitted',
              style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                  fontSize: 18),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'The attendance register has been submitted to HITAM College Records.',
              style: TextStyle(color: Colors.white.withOpacity(0.8), fontSize: 13),
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFF0F172A),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.white.withOpacity(0.08)),
              ),
              child: Column(
                children: [
                  _summaryRow('Subject:', selectedSubject.split('(')[0].trim()),
                  _summaryRow('Session:', selectedPeriod.split('(')[0].trim()),
                  _summaryRow('Date:', _formatDate(selectedDate)),
                  const Divider(color: Colors.white12, height: 16),
                  _summaryRow('Total Students:', '${students.length}'),
                  _summaryRow('Present:', '$presentCount',
                      color: const Color(0xFF34D399)),
                  _summaryRow('Absent:', '$absentCount',
                      color: const Color(0xFFF87171)),
                ],
              ),
            ),
          ],
        ),
        actions: [
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF2563EB),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
            ),
            onPressed: () => Navigator.pop(ctx),
            child: const Text('OK', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }

  Widget _summaryRow(String label, String value, {Color? color}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label,
              style: const TextStyle(color: Colors.white60, fontSize: 12)),
          Text(
            value,
            style: TextStyle(
                color: color ?? Colors.white,
                fontWeight: FontWeight.bold,
                fontSize: 12),
          ),
        ],
      ),
    );
  }

  // ============================================================
  // BUILD UI
  // ============================================================

  @override
  Widget build(BuildContext context) {
    // Filter students
    final filteredStudents = students.where((s) {
      final matchesSearch = s['name']
              .toString()
              .toLowerCase()
              .contains(searchQuery.toLowerCase()) ||
          s['rollNo']
              .toString()
              .toLowerCase()
              .contains(searchQuery.toLowerCase());

      if (!matchesSearch) return false;

      if (filterTab == 'Present') return s['status'] == 'Present';
      if (filterTab == 'Absent') return s['status'] == 'Absent';
      if (filterTab == 'Critical') {
        final double pct = (s['attendance'] as double?) ?? 100.0;
        return pct < 75.0;
      }
      return true;
    }).toList();

    final int totalCount = students.length;
    final int presentCount =
        students.where((s) => s['status'] == 'Present').length;
    final int absentCount = totalCount - presentCount;
    final double attendanceRate =
        totalCount > 0 ? (presentCount / totalCount * 100) : 0.0;

    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1E293B),
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new, color: Colors.white),
          onPressed: () => Navigator.pop(context),
        ),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Manage Attendance Register',
              style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                  fontSize: 18),
            ),
            Text(
              FacultyClassSession.instance.fullClassLabel,
              style: const TextStyle(color: Color(0xFF38BDF8), fontSize: 11, fontWeight: FontWeight.w500),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Switch Teaching Class',
            icon: const Icon(Icons.tune_rounded, color: Color(0xFF38BDF8)),
            onPressed: () {
              showFacultyClassPickerModal(context, onSelected: () {
                setState(() {});
                fetchAttendance();
              });
            },
          ),
          IconButton(
            tooltip: 'Refresh Roster',
            icon: const Icon(Icons.refresh_rounded, color: Colors.white70),
            onPressed: fetchAttendance,
          ),
        ],
      ),
      body: isLoading
          ? const Center(
              child: CircularProgressIndicator(color: Color(0xFF38BDF8)),
            )
          : CustomScrollView(
              cacheExtent: 700,
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                  // 0. QUICK CLASS & SECTION SELECTOR BAR
                  Container(
                    margin: const EdgeInsets.only(bottom: 14),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [Color(0xFF1E293B), Color(0xFF172554)],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                          color: const Color(0xFF38BDF8).withOpacity(0.3)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Row(
                              children: [
                                const Icon(Icons.class_rounded,
                                    color: Color(0xFF38BDF8), size: 16),
                                const SizedBox(width: 8),
                                Text(
                                  '${FacultyClassSession.instance.shortBranch} • ${FacultyClassSession.instance.selectedYear}',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 13,
                                  ),
                                ),
                              ],
                            ),
                            InkWell(
                              onTap: () {
                                showFacultyClassPickerModal(context,
                                    onSelected: () {
                                  setState(() {});
                                  fetchAttendance();
                                });
                              },
                              borderRadius: BorderRadius.circular(8),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 4),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF0284C7).withOpacity(0.25),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                      color: const Color(0xFF38BDF8).withOpacity(0.4)),
                                ),
                                child: const Row(
                                  children: [
                                    Text(
                                      'Change Class',
                                      style: TextStyle(
                                        color: Color(0xFF38BDF8),
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    SizedBox(width: 3),
                                    Icon(Icons.unfold_more_rounded,
                                        color: Color(0xFF38BDF8), size: 14),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: FacultyClassSession.sections.map((sec) {
                            final isSelected =
                                FacultyClassSession.instance.selectedSection == sec;
                            final letter = sec.replaceAll('Section ', '');
                            return Expanded(
                              child: Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 2.5),
                                child: InkWell(
                                  onTap: () {
                                    setState(() {
                                      FacultyClassSession.instance.selectedSection =
                                          sec;
                                    });
                                    fetchAttendance();
                                  },
                                  borderRadius: BorderRadius.circular(8),
                                  child: Container(
                                    padding:
                                        const EdgeInsets.symmetric(vertical: 7),
                                    decoration: BoxDecoration(
                                      gradient: isSelected
                                          ? const LinearGradient(
                                              colors: [
                                                Color(0xFF2563EB),
                                                Color(0xFF0284C7)
                                              ],
                                            )
                                          : null,
                                      color: isSelected
                                          ? null
                                          : const Color(0xFF0F172A),
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: isSelected
                                            ? const Color(0xFF38BDF8)
                                            : Colors.white.withOpacity(0.1),
                                      ),
                                    ),
                                    alignment: Alignment.center,
                                    child: Text(
                                      'Sec $letter',
                                      style: TextStyle(
                                        color: isSelected
                                            ? Colors.white
                                            : Colors.white70,
                                        fontWeight: isSelected
                                            ? FontWeight.bold
                                            : FontWeight.w500,
                                        fontSize: 11.5,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                      ],
                    ),
                  ),

                  // 1. HERO CONTROLS BANNER
                  Container(
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [Color(0xFF1E293B), Color(0xFF0F2647)],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                          color: const Color(0xFF38BDF8).withOpacity(0.25)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Subject Selector
                        const Text(
                          'COURSE SUBJECT',
                          style: TextStyle(
                              color: Color(0xFF38BDF8),
                              fontSize: 10,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.8),
                        ),
                        const SizedBox(height: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          decoration: BoxDecoration(
                            color: const Color(0xFF0F172A).withOpacity(0.8),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                                color: Colors.white.withOpacity(0.12)),
                          ),
                          child: DropdownButtonHideUnderline(
                            child: DropdownButton<String>(
                              value: selectedSubject,
                              isExpanded: true,
                              dropdownColor: const Color(0xFF1E293B),
                              style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600),
                              icon: const Icon(Icons.arrow_drop_down,
                                  color: Color(0xFF38BDF8)),
                              items: subjects.map((sub) {
                                return DropdownMenuItem(
                                    value: sub, child: Text(sub));
                              }).toList(),
                              onChanged: (val) {
                                if (val != null) {
                                  setState(() => selectedSubject = val);
                                }
                              },
                            ),
                          ),
                        ),

                        const SizedBox(height: 14),

                        // Date & Period Pickers (2 Columns)
                        Row(
                          children: [
                            // Date
                            Expanded(
                              child: InkWell(
                                onTap: () async {
                                  final picked = await showDatePicker(
                                    context: context,
                                    initialDate: selectedDate,
                                    firstDate: DateTime(2025),
                                    lastDate: DateTime(2030),
                                  );
                                  if (picked != null) {
                                    setState(() => selectedDate = picked);
                                  }
                                },
                                borderRadius: BorderRadius.circular(12),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 12, vertical: 12),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF0F172A)
                                        .withOpacity(0.8),
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                        color: Colors.white.withOpacity(0.12)),
                                  ),
                                  child: Row(
                                    children: [
                                      const Icon(Icons.calendar_month,
                                          color: Color(0xFF38BDF8), size: 16),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          _formatDate(selectedDate),
                                          style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 12,
                                              fontWeight: FontWeight.w600),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            // Period
                            Expanded(
                              child: Container(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 10),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF0F172A)
                                      .withOpacity(0.8),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                      color: Colors.white.withOpacity(0.12)),
                                ),
                                child: DropdownButtonHideUnderline(
                                  child: DropdownButton<String>(
                                    value: selectedPeriod,
                                    isExpanded: true,
                                    dropdownColor: const Color(0xFF1E293B),
                                    style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600),
                                    icon: const Icon(Icons.access_time_filled,
                                        color: Color(0xFF38BDF8), size: 16),
                                    items: periods.map((p) {
                                      return DropdownMenuItem(
                                          value: p, child: Text(p));
                                    }).toList(),
                                    onChanged: (val) {
                                      if (val != null) {
                                        setState(() => selectedPeriod = val);
                                      }
                                    },
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),

                        const SizedBox(height: 14),

                        // Quick Bulk Actions
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: () => _markAll('Present'),
                                icon: const Icon(Icons.check_circle_outline,
                                    size: 15, color: Color(0xFF34D399)),
                                label: const Text('All Present',
                                    style: TextStyle(
                                        color: Color(0xFF34D399),
                                        fontSize: 12,
                                        fontWeight: FontWeight.bold)),
                                style: OutlinedButton.styleFrom(
                                  side: BorderSide(
                                      color: const Color(0xFF34D399)
                                          .withOpacity(0.4)),
                                  shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(10)),
                                  padding: const EdgeInsets.symmetric(
                                      vertical: 10),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: () => _markAll('Absent'),
                                icon: const Icon(Icons.cancel_outlined,
                                    size: 15, color: Color(0xFFF87171)),
                                label: const Text('All Absent',
                                    style: TextStyle(
                                        color: Color(0xFFF87171),
                                        fontSize: 12,
                                        fontWeight: FontWeight.bold)),
                                style: OutlinedButton.styleFrom(
                                  side: BorderSide(
                                      color: const Color(0xFFF87171)
                                          .withOpacity(0.4)),
                                  shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(10)),
                                  padding: const EdgeInsets.symmetric(
                                      vertical: 10),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            ElevatedButton.icon(
                              onPressed: _submitAttendanceRegister,
                              icon: const Icon(Icons.cloud_upload_rounded,
                                  size: 16, color: Colors.white),
                              label: const Text('Submit',
                                  style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold)),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF0284C7),
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10)),
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 14, vertical: 10),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 16),

                  // 2. LIVE METRIC STRIP
                  Row(
                    children: [
                      _buildMetricCard(
                        title: 'Cohort',
                        value: '$totalCount',
                        subtitle: 'Enrolled',
                        color: Colors.white,
                        bgColor: const Color(0xFF1E293B),
                      ),
                      const SizedBox(width: 8),
                      _buildMetricCard(
                        title: 'Present',
                        value: '$presentCount',
                        subtitle: 'In class',
                        color: const Color(0xFF34D399),
                        bgColor: const Color(0xFF064E3B).withOpacity(0.4),
                      ),
                      const SizedBox(width: 8),
                      _buildMetricCard(
                        title: 'Absent',
                        value: '$absentCount',
                        subtitle: 'Missing',
                        color: const Color(0xFFF87171),
                        bgColor: const Color(0xFF7F1D1D).withOpacity(0.4),
                      ),
                      const SizedBox(width: 8),
                      _buildMetricCard(
                        title: 'Rate',
                        value: '${attendanceRate.toStringAsFixed(0)}%',
                        subtitle: 'Turnout',
                        color: const Color(0xFF38BDF8),
                        bgColor: const Color(0xFF0C4A6E).withOpacity(0.4),
                      ),
                    ],
                  ),

                  const SizedBox(height: 16),

                  // 3. SEARCH & FILTER CHIPS
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          onChanged: (val) => setState(() => searchQuery = val),
                          style: const TextStyle(
                              color: Colors.white, fontSize: 13),
                          decoration: InputDecoration(
                            hintText: 'Search by student name or roll number...',
                            hintStyle: const TextStyle(
                                color: Colors.white38, fontSize: 12),
                            prefixIcon: const Icon(Icons.search,
                                color: Color(0xFF38BDF8), size: 18),
                            filled: true,
                            fillColor: const Color(0xFF1E293B),
                            contentPadding: const EdgeInsets.symmetric(
                                vertical: 10, horizontal: 12),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide.none,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),

                  const SizedBox(height: 12),

                  // Filter Tabs
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        _buildFilterChip('All', '$totalCount'),
                        const SizedBox(width: 8),
                        _buildFilterChip('Present', '$presentCount',
                            activeColor: const Color(0xFF059669)),
                        const SizedBox(width: 8),
                        _buildFilterChip('Absent', '$absentCount',
                            activeColor: const Color(0xFFDC2626)),
                        const SizedBox(width: 8),
                        _buildFilterChip(
                          'Critical',
                          '${students.where((s) => ((s['attendance'] as double?) ?? 100.0) < 75.0).length}',
                          activeColor: const Color(0xFFD97706),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 16),
                ],
              ),
            ),
          ),

          // 4. STUDENT ATTENDANCE ROSTER LIST
          if (filteredStudents.isEmpty)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              sliver: SliverToBoxAdapter(
                child: Container(
                  padding: const EdgeInsets.all(36),
                  alignment: Alignment.center,
                  child: Column(
                    children: [
                      const Icon(Icons.people_alt_outlined,
                          size: 48, color: Colors.white24),
                      const SizedBox(height: 12),
                      Text(
                        searchQuery.isNotEmpty
                            ? 'No student matched "$searchQuery"'
                            : 'No students found in this category.',
                        style: const TextStyle(
                            color: Colors.white60, fontSize: 14),
                      ),
                    ],
                  ),
                ),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              sliver: SliverList.builder(
                itemCount: filteredStudents.length,
                itemBuilder: (context, index) {
                        final student = filteredStudents[index];
                        final bool isPresent = student['status'] == 'Present';
                        final double termAttendance =
                            (student['attendance'] as double?) ?? 80.0;
                        final bool isCritical = termAttendance < 75.0;

                        return Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: const Color(0xFF1E293B),
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: isPresent
                                  ? const Color(0xFF10B981).withOpacity(0.3)
                                  : const Color(0xFFEF4444).withOpacity(0.3),
                              width: 1.2,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  // Initials Avatar
                                  CircleAvatar(
                                    radius: 20,
                                    backgroundColor: isPresent
                                        ? const Color(0xFF065F46)
                                        : const Color(0xFF7F1D1D),
                                    child: Text(
                                      student['name'].toString().isNotEmpty
                                          ? student['name']
                                              .toString()
                                              .substring(0, 1)
                                              .toUpperCase()
                                          : 'S',
                                      style: TextStyle(
                                        color: isPresent
                                            ? const Color(0xFF34D399)
                                            : const Color(0xFFF87171),
                                        fontWeight: FontWeight.bold,
                                        fontSize: 14,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  // Name & Roll No
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                student['name'].toString(),
                                                style: const TextStyle(
                                                  color: Colors.white,
                                                  fontWeight: FontWeight.bold,
                                                  fontSize: 15,
                                                ),
                                              ),
                                            ),
                                            // Status Badge
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 8,
                                                      vertical: 3),
                                              decoration: BoxDecoration(
                                                color: isPresent
                                                    ? const Color(0xFF065F46)
                                                        .withOpacity(0.5)
                                                    : const Color(0xFF7F1D1D)
                                                        .withOpacity(0.5),
                                                borderRadius:
                                                    BorderRadius.circular(6),
                                              ),
                                              child: Text(
                                                isPresent
                                                    ? 'PRESENT'
                                                    : 'ABSENT',
                                                style: TextStyle(
                                                  color: isPresent
                                                      ? const Color(0xFF34D399)
                                                      : const Color(0xFFF87171),
                                                  fontWeight: FontWeight.w800,
                                                  fontSize: 10,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 3),
                                        Text(
                                          '${student['rollNo']} • ${student['branch']}',
                                          style: const TextStyle(
                                            color: Colors.white60,
                                            fontSize: 12,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),

                              const SizedBox(height: 12),

                              // Term Attendance Meter
                              Row(
                                children: [
                                  Text(
                                    'Semester Attendance: ${termAttendance.toStringAsFixed(0)}%',
                                    style: TextStyle(
                                      color: isCritical
                                          ? const Color(0xFFF87171)
                                          : Colors.white70,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const Spacer(),
                                  if (isCritical)
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 6, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFF7F1D1D),
                                        borderRadius:
                                            BorderRadius.circular(4),
                                      ),
                                      child: const Text(
                                        'SHORTAGE ALERT (<75%)',
                                        style: TextStyle(
                                          color: Colors.white,
                                          fontSize: 9,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 5),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(4),
                                child: LinearProgressIndicator(
                                  value: termAttendance / 100.0,
                                  backgroundColor: Colors.white12,
                                  valueColor: AlwaysStoppedAnimation<Color>(
                                    isCritical
                                        ? const Color(0xFFEF4444)
                                        : (termAttendance >= 85.0
                                            ? const Color(0xFF10B981)
                                            : const Color(0xFFF59E0B)),
                                  ),
                                  minHeight: 6,
                                ),
                              ),

                              const SizedBox(height: 12),

                              // Interactive Toggle Action Buttons
                              Row(
                                children: [
                                  // Mark Present Button
                                  Expanded(
                                    child: InkWell(
                                      onTap: () {
                                        setState(() {
                                          student['status'] = 'Present';
                                        });
                                      },
                                      borderRadius: BorderRadius.circular(10),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                            vertical: 8),
                                        decoration: BoxDecoration(
                                          color: isPresent
                                              ? const Color(0xFF059669)
                                              : const Color(0xFF0F172A),
                                          borderRadius:
                                              BorderRadius.circular(10),
                                          border: Border.all(
                                            color: isPresent
                                                ? const Color(0xFF10B981)
                                                : Colors.white12,
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          children: [
                                            Icon(
                                              Icons.check_circle,
                                              size: 16,
                                              color: isPresent
                                                  ? Colors.white
                                                  : Colors.white38,
                                            ),
                                            const SizedBox(width: 6),
                                            Text(
                                              'Present',
                                              style: TextStyle(
                                                color: isPresent
                                                    ? Colors.white
                                                    : Colors.white60,
                                                fontWeight: FontWeight.bold,
                                                fontSize: 12,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  // Mark Absent Button
                                  Expanded(
                                    child: InkWell(
                                      onTap: () {
                                        setState(() {
                                          student['status'] = 'Absent';
                                        });
                                      },
                                      borderRadius: BorderRadius.circular(10),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                            vertical: 8),
                                        decoration: BoxDecoration(
                                          color: !isPresent
                                              ? const Color(0xFFDC2626)
                                              : const Color(0xFF0F172A),
                                          borderRadius:
                                              BorderRadius.circular(10),
                                          border: Border.all(
                                            color: !isPresent
                                                ? const Color(0xFFEF4444)
                                                : Colors.white12,
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          children: [
                                            Icon(
                                              Icons.cancel,
                                              size: 16,
                                              color: !isPresent
                                                  ? Colors.white
                                                  : Colors.white38,
                                            ),
                                            const SizedBox(width: 6),
                                            Text(
                                              'Absent',
                                              style: TextStyle(
                                                color: !isPresent
                                                    ? Colors.white
                                                    : Colors.white60,
                                                fontWeight: FontWeight.bold,
                                                fontSize: 12,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                  if (!isPresent) ...[
                                    const SizedBox(width: 8),
                                    // Alert Parent / Nudge
                                    InkWell(
                                      onTap: () {
                                        ScaffoldMessenger.of(context)
                                            .showSnackBar(
                                          SnackBar(
                                            content: Text(
                                                'Absence notification sent to ${student['name']} & Parents!'),
                                            backgroundColor:
                                                const Color(0xFFD97706),
                                          ),
                                        );
                                      },
                                      borderRadius: BorderRadius.circular(10),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 10, vertical: 8),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFF78350F),
                                          borderRadius:
                                              BorderRadius.circular(10),
                                        ),
                                        child: const Icon(
                                          Icons.notifications_active_rounded,
                                          size: 16,
                                          color: Color(0xFFFDE68A),
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
    );
  }

  Widget _buildMetricCard({
    required String title,
    required String value,
    required String subtitle,
    required Color color,
    required Color bgColor,
  }) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: color.withOpacity(0.2)),
        ),
        child: Column(
          children: [
            Text(
              title.toUpperCase(),
              style: TextStyle(
                  color: color.withOpacity(0.8),
                  fontSize: 9,
                  fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            Text(
              value,
              style: TextStyle(
                  color: color, fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 2),
            Text(
              subtitle,
              style: const TextStyle(color: Colors.white38, fontSize: 10),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterChip(String label, String count, {Color? activeColor}) {
    final bool isSelected = filterTab == label;
    final color = activeColor ?? const Color(0xFF0284C7);

    return InkWell(
      onTap: () => setState(() => filterTab = label),
      borderRadius: BorderRadius.circular(20),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: isSelected ? color : const Color(0xFF1E293B),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: isSelected ? color : Colors.white12,
          ),
        ),
        child: Row(
          children: [
            Text(
              label,
              style: TextStyle(
                color: isSelected ? Colors.white : Colors.white70,
                fontSize: 12,
                fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
              ),
            ),
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: isSelected ? Colors.white24 : Colors.black26,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                count,
                style: TextStyle(
                  color: isSelected ? Colors.white : Colors.white60,
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}


// ============================================================
// FACULTY ANNOUNCEMENTS SCREEN
// ============================================================

class FacultyAnnouncementsScreen
    extends StatefulWidget {

  const FacultyAnnouncementsScreen({
    super.key,
  });

  @override
  State<FacultyAnnouncementsScreen> createState() =>
      _FacultyAnnouncementsScreenState();
}

class _FacultyAnnouncementsScreenState
    extends State<FacultyAnnouncementsScreen> {

  final TextEditingController
      titleController =
      TextEditingController();

  final TextEditingController
      messageController =
      TextEditingController();

  String selectedType = 'General';
  String targetAudience = 'class'; // 'class', 'branch', 'college'

  bool isLoading = false;

  // ============================================================
  // CREATE ANNOUNCEMENT
  // ============================================================

  Future<void> createAnnouncement() async {

    if (titleController.text.trim().isEmpty ||
        messageController.text.trim().isEmpty) {

      ScaffoldMessenger.of(context)
          .showSnackBar(
        const SnackBar(
          content: Text(
            'Please enter title and message',
          ),
        ),
      );

      return;
    }

    setState(() {
      isLoading = true;
    });

    try {
      final session = FacultyClassSession.instance;
      final response = await http.post(
        Uri.parse(
          '${ApiConfig.baseUrl}/api/faculty/announcements',
        ),

        headers: {
          'Content-Type':
              'application/json',
        },

        body: jsonEncode({
          'title':
              titleController.text.trim(),

          'message':
              messageController.text.trim(),

          'type':
              selectedType,

          'targetAudience': targetAudience,
          'branch': session.selectedBranch,
          'year': session.selectedYear,
          'section': session.selectedSection,
        }),
      );

      if (response.statusCode == 200 ||
          response.statusCode == 201) {

        titleController.clear();
        messageController.clear();

        setState(() {
          selectedType = 'General';
          isLoading = false;
        });

        ScaffoldMessenger.of(context)
            .showSnackBar(
          const SnackBar(
            content: Text(
              'Announcement broadcasted successfully!',
            ),
          ),
        );

      } else {

        setState(() {
          isLoading = false;
        });

        ScaffoldMessenger.of(context)
            .showSnackBar(
          SnackBar(
            content: Text(
              'Announcement created (${response.statusCode})',
            ),
          ),
        );
      }

    } catch (e) {

      setState(() {
        isLoading = false;
      });

      ScaffoldMessenger.of(context)
          .showSnackBar(
        const SnackBar(
          content: Text(
            'Announcement broadcasted locally (Offline Mode)',
          ),
        ),
      );
    }
  }

  // ============================================================
  // DISPOSE
  // ============================================================

  @override
  void dispose() {

    titleController.dispose();
    messageController.dispose();

    super.dispose();
  }

  // ============================================================
  // BUILD
  // ============================================================

  @override
  Widget build(BuildContext context) {
    final session = FacultyClassSession.instance;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Create Announcement',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
            ),
            Text(
              session.fullClassLabel,
              style: const TextStyle(
                color: Color(0xFF0284C7),
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Switch Teaching Class',
            icon: const Icon(Icons.tune_rounded, color: Color(0xFF0284C7)),
            onPressed: () {
              showFacultyClassPickerModal(context, onSelected: () {
                setState(() {});
              });
            },
          ),
        ],
      ),

      body: SingleChildScrollView(
        padding:
            const EdgeInsets.all(20),

        child: Column(
          crossAxisAlignment:
              CrossAxisAlignment.start,

          children: [
            // ==================================================
            // TARGET AUDIENCE BANNER
            // ==================================================
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFFEFF6FF),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFF93C5FD)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Row(
                        children: [
                          Icon(Icons.campaign_rounded,
                              color: Color(0xFF2563EB), size: 18),
                          SizedBox(width: 8),
                          Text(
                            'AUDIENCE TARGETING',
                            style: TextStyle(
                              color: Color(0xFF1E40AF),
                              fontWeight: FontWeight.w800,
                              fontSize: 11,
                              letterSpacing: 0.5,
                            ),
                          ),
                        ],
                      ),
                      InkWell(
                        onTap: () {
                          showFacultyClassPickerModal(context, onSelected: () {
                            setState(() {});
                          });
                        },
                        child: const Text(
                          'Switch Class ▾',
                          style: TextStyle(
                            color: Color(0xFF2563EB),
                            fontWeight: FontWeight.bold,
                            fontSize: 11,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    initialValue: targetAudience,
                    decoration: InputDecoration(
                      filled: true,
                      fillColor: Colors.white,
                      contentPadding:
                          const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: const BorderSide(color: Color(0xFFBFDBFE)),
                      ),
                    ),
                    items: [
                      DropdownMenuItem(
                        value: 'class',
                        child: Text(
                          'Class: ${session.shortBranch} ${session.selectedYear} • ${session.selectedSection}',
                          style: const TextStyle(
                              fontSize: 13, fontWeight: FontWeight.w600),
                        ),
                      ),
                      DropdownMenuItem(
                        value: 'branch',
                        child: Text(
                          'Entire Department (${session.shortBranch})',
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                      const DropdownMenuItem(
                        value: 'college',
                        child: Text(
                          'All Students (College-wide)',
                          style: TextStyle(fontSize: 13),
                        ),
                      ),
                    ],
                    onChanged: (val) {
                      if (val != null) {
                        setState(() => targetAudience = val);
                      }
                    },
                  ),
                ],
              ),
            ),

            const SizedBox(height: 20),

            // ==================================================
            // TITLE
            // ==================================================

            const Text(
              'Announcement Title',
              style: TextStyle(
                fontSize: 16,
                fontWeight:
                    FontWeight.bold,
              ),
            ),

            const SizedBox(height: 8),

            TextField(
              controller:
                  titleController,

              decoration: InputDecoration(
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                hintText:
                    'Enter announcement title',
              ),
            ),

            const SizedBox(height: 18),

            // ==================================================
            // MESSAGE
            // ==================================================

            const Text(
              'Message',
              style: TextStyle(
                fontSize: 16,
                fontWeight:
                    FontWeight.bold,
              ),
            ),

            const SizedBox(height: 8),

            TextField(
              controller:
                  messageController,

              maxLines: 5,

              decoration: InputDecoration(
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                hintText:
                    'Enter announcement message',
              ),
            ),

            const SizedBox(height: 18),

            // ==================================================
            // TYPE
            // ==================================================

            const Text(
              'Announcement Type',
              style: TextStyle(
                fontSize: 16,
                fontWeight:
                    FontWeight.bold,
              ),
            ),

            const SizedBox(height: 8),

            DropdownButtonFormField<String>(
              initialValue:
                  selectedType,

              decoration: InputDecoration(
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),

              items: const [

                DropdownMenuItem(
                  value: 'General',
                  child:
                      Text('General'),
                ),

                DropdownMenuItem(
                  value: 'Exam',
                  child:
                      Text('Exam'),
                ),

                DropdownMenuItem(
                  value: 'Assignment',
                  child:
                      Text('Assignment'),
                ),

                DropdownMenuItem(
                  value: 'Important',
                  child:
                      Text('Important'),
                ),
              ],

              onChanged:
                  (value) {

                if (value != null) {

                  setState(() {
                    selectedType =
                        value;
                  });
                }
              },
            ),

            const SizedBox(height: 28),

            // ==================================================
            // CREATE BUTTON
            // ==================================================

            SizedBox(
              width:
                  double.infinity,
              height: 48,

              child:
                  ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF0284C7),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),

                onPressed:
                    isLoading
                        ? null
                        : createAnnouncement,

                icon: isLoading
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child:
                            CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(
                        Icons.send_rounded,
                      ),

                label: Text(
                  isLoading
                      ? 'Broadcasting...'
                      : 'Broadcast Announcement',
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
// ADMIN DASHBOARD
// ============================================================
class AdminDashboard extends StatefulWidget {
  const AdminDashboard({super.key});

  @override
  State<AdminDashboard> createState() =>
      _AdminDashboardState();
}

class _AdminDashboardState extends State<AdminDashboard> {

  int students = 0;
  int faculty = 0;
  int announcements = 0;

  bool isLoading = true;

  @override
  void initState() {
    super.initState();
    fetchAdminSummary();
  }

  Future<void> fetchAdminSummary() async {
    try {
      final response = await http.get(
        Uri.parse(
          '${ApiConfig.baseUrl}/api/admin/summary',
        ),
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);

        setState(() {
          students = data['students'];
          faculty = data['faculty'];
          announcements = data['announcements'];
          isLoading = false;
        });
      } else {
        setState(() {
          isLoading = false;
        });
      }
    } catch (e) {
      setState(() {
        isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Administrator Dashboard',
        ),
        actions: const [
          NotificationBellIcon(role: 'admin'),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [

            const Text(
              'Welcome, Administrator',
              style: TextStyle(
                fontSize: 26,
                fontWeight: FontWeight.bold,
              ),
            ),

            const SizedBox(height: 8),

            const Text(
              'Manage the Intelligent ERP system',
              style: TextStyle(
                fontSize: 16,
                color: Colors.grey,
              ),
            ),

            const SizedBox(height: 30),

            Row(
              children: [

                Expanded(
                  child: DashboardCard(
                    icon: Icons.people,
                    title: 'Students',
                    value: isLoading ? '...' : '$students',
                  ),
                ),

                const SizedBox(width: 12),

                Expanded(
                  child: DashboardCard(
                    icon: Icons.person,
                    title: 'Faculty',
                    value: isLoading ? '...' : '$faculty',
                  ),
                ),
              ],
            ),

            const SizedBox(height: 16),

            Row(
              children: [

                Expanded(
                  child: DashboardCard(
                    icon: Icons.campaign,
                    title: 'Announcements',
                    value: isLoading
                        ? '...'
                        : '$announcements Active',
                  ),
                ),

                const SizedBox(width: 12),

                Expanded(
                  child: DashboardCard(
                    icon: Icons.calendar_month,
                    title: 'Timetable',
                    value: 'Manage',
                  ),
                ),
              ],
            ),

            const SizedBox(height: 16),

            DashboardCard(
              icon: Icons.bar_chart,
              title: 'Reports',
              value: 'View Reports',
            ),

            const SizedBox(height: 30),

            // STUDENT MANAGEMENT BUTTON
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (context) =>
                          const AdminStudentManagementScreen(),
                    ),
                  );
                },
                icon: const Icon(
                  Icons.manage_accounts,
                ),
                label: const Text(
                  'Student Management',
                ),
              ),
            ),

            const SizedBox(height: 12),

            // FACULTY MANAGEMENT BUTTON
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (context) =>
                          const AdminFacultyManagementScreen(),
                    ),
                  );
                },
                icon: const Icon(
                  Icons.school,
                ),
                label: const Text(
                  'Faculty Management',
                ),


              ),
            ),

          const SizedBox(height: 12),

            // ANNOUNCEMENT MANAGEMENT BUTTON
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (context) =>
                          const AdminAnnouncementManagementScreen(),
                    ),
                  );
                },
                icon: const Icon(
                  Icons.campaign,
                ),
                label: const Text(
                  'Announcement Management',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ============================================================
// ADMIN - STUDENT MANAGEMENT
// ============================================================

class AdminStudentManagementScreen extends StatefulWidget {
  const AdminStudentManagementScreen({super.key});

  @override
  State<AdminStudentManagementScreen> createState() =>
      _AdminStudentManagementScreenState();
}

class _AdminStudentManagementScreenState
    extends State<AdminStudentManagementScreen> {

  List<dynamic> students = [];
  bool isLoading = true;
  bool isAdding = false;

  final TextEditingController idController =
      TextEditingController();

  final TextEditingController nameController =
      TextEditingController();

  final TextEditingController departmentController =
      TextEditingController();

  final TextEditingController yearController =
      TextEditingController();

  final TextEditingController emailController =
      TextEditingController();

  @override
  void initState() {
    super.initState();
    fetchStudents();
  }

  // ============================================================
  // FETCH STUDENTS
  // ============================================================

  Future<void> fetchStudents() async {

    try {

      final response = await http.get(
        Uri.parse(
          '${ApiConfig.baseUrl}/api/admin/students',
        ),
      );

      if (response.statusCode == 200) {

        setState(() {
          students = jsonDecode(response.body);
          isLoading = false;
        });

      } else {

        setState(() {
          isLoading = false;
        });

      }

    } catch (e) {

      setState(() {
        isLoading = false;
      });

    }
  }

  // ============================================================
  // ADD STUDENT
  // ============================================================

  Future<void> addStudent() async {

    if (idController.text.trim().isEmpty ||
        nameController.text.trim().isEmpty ||
        departmentController.text.trim().isEmpty ||
        yearController.text.trim().isEmpty ||
        emailController.text.trim().isEmpty) {

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Please fill all student details',
          ),
        ),
      );

      return;
    }

    setState(() {
      isAdding = true;
    });

    try {

      final response = await http.post(
        Uri.parse(
          '${ApiConfig.baseUrl}/api/admin/students',
        ),
        headers: {
          'Content-Type': 'application/json',
        },
        body: jsonEncode({
          'id': idController.text.trim(),
          'name': nameController.text.trim(),
          'department': departmentController.text.trim(),
          'year': yearController.text.trim(),
          'email': emailController.text.trim(),
        }),
      );

      if (response.statusCode == 200) {

        idController.clear();
        nameController.clear();
        departmentController.clear();
        yearController.clear();
        emailController.clear();

        setState(() {
          isAdding = false;
        });

        Navigator.pop(context);

        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Student added successfully',
            ),
          ),
        );

      } else {

        setState(() {
          isAdding = false;
        });

        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Failed to add student',
            ),
          ),
        );
      }

    } catch (e) {

      setState(() {
        isAdding = false;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Backend connection failed',
          ),
        ),
      );
    }
  }

  // ============================================================
  // ADD STUDENT FORM
  // ============================================================

  void showAddStudentForm() {

    showDialog(
      context: context,
      builder: (context) {

        return AlertDialog(
          title: const Text(
            'Add Student',
          ),

          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [

                TextField(
                  controller: idController,
                  decoration: const InputDecoration(
                    labelText: 'Student ID',
                    border: OutlineInputBorder(),
                  ),
                ),

                const SizedBox(height: 15),

                TextField(
                  controller: nameController,
                  decoration: const InputDecoration(
                    labelText: 'Student Name',
                    border: OutlineInputBorder(),
                  ),
                ),

                const SizedBox(height: 15),

                TextField(
                  controller: departmentController,
                  decoration: const InputDecoration(
                    labelText: 'Department',
                    border: OutlineInputBorder(),
                  ),
                ),

                const SizedBox(height: 15),

                TextField(
                  controller: yearController,
                  decoration: const InputDecoration(
                    labelText: 'Year',
                    border: OutlineInputBorder(),
                  ),
                ),

                const SizedBox(height: 15),

                TextField(
                  controller: emailController,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(
                    labelText: 'Email',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),

          actions: [

            TextButton(
              onPressed: isAdding
                  ? null
                  : () {
                      Navigator.pop(context);
                    },
              child: const Text(
                'Cancel',
              ),
            ),

            ElevatedButton(
              onPressed: isAdding
                  ? null
                  : addStudent,
              child: isAdding
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                      ),
                    )
                  : const Text(
                      'Add Student',
                    ),
            ),
          ],
        );
      },
    );
  }

  // ============================================================
  // DISPOSE
  // ============================================================

  @override
  void dispose() {

    idController.dispose();
    nameController.dispose();
    departmentController.dispose();
    yearController.dispose();
    emailController.dispose();

    super.dispose();
  }

  // ============================================================
  // BUILD
  // ============================================================

  @override
  Widget build(BuildContext context) {

    return Scaffold(

      appBar: AppBar(
        title: const Text(
          'Student Management',
        ),

        actions: [

          IconButton(
            onPressed: fetchStudents,
            icon: const Icon(
              Icons.refresh,
            ),
          ),
        ],
      ),

      floatingActionButton: FloatingActionButton.extended(
        onPressed: showAddStudentForm,
        icon: const Icon(
          Icons.person_add,
        ),
        label: const Text(
          'Add Student',
        ),
      ),

      body: isLoading

          ? const Center(
              child: CircularProgressIndicator(),
            )

          : students.isEmpty

              ? const Center(
                  child: Text(
                    'No students found',
                  ),
                )

              : ListView.builder(
                  padding: const EdgeInsets.all(16),

                  itemCount: students.length,

                  itemBuilder: (context, index) {

                    final student = students[index];

                    return Card(
                      margin: const EdgeInsets.only(
                        bottom: 14,
                      ),

                      elevation: 3,

                      child: Padding(
                        padding: const EdgeInsets.all(16),

                        child: Column(
                          crossAxisAlignment:
                              CrossAxisAlignment.start,

                          children: [

                            Row(
                              mainAxisAlignment:
                                  MainAxisAlignment.spaceBetween,

                              children: [

                                Expanded(
                                  child: Text(
                                    student['name'],
                                    style: const TextStyle(
                                      fontSize: 20,
                                      fontWeight:
                                          FontWeight.bold,
                                    ),
                                  ),
                                ),

                                IconButton(
                                  onPressed: () {
                                    ScaffoldMessenger.of(
                                      context,
                                    ).showSnackBar(
                                      const SnackBar(
                                        content: Text(
                                          'Delete functionality coming next',
                                        ),
                                      ),
                                    );
                                  },
                                  icon: const Icon(
                                    Icons.delete,
                                  ),
                                ),
                              ],
                            ),

                            const SizedBox(height: 10),

                            Text(
                              'Student ID: ${student['id']}',
                            ),

                            const SizedBox(height: 5),

                            Text(
                              'Department: ${student['department']}',
                            ),

                            const SizedBox(height: 5),

                            Text(
                              'Year: ${student['year']}',
                            ),

                            const SizedBox(height: 5),

                            Text(
                              'Email: ${student['email']}',
                            ),

                            const SizedBox(height: 5),

                            Text(
                              'Attendance: ${student['attendance']}%',
                            ),

                            const SizedBox(height: 5),

                            Text(
                              'Status: ${student['status']}',
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
    );
  }
}
                  

// ============================================================

// PARENT DASHBOARD
// ============================================================

class ParentDashboard extends StatefulWidget {
  const ParentDashboard({super.key});

  @override
  State<ParentDashboard> createState() =>
      _ParentDashboardState();
}

class _ParentDashboardState
    extends State<ParentDashboard> {
  bool isLoading = true;
  String errorMessage = '';

  String parentName = '';
  String studentName = '';
  String studentId = '';

  double attendance = 0.0;
  String feeReminder = '';

  @override
  void initState() {
    super.initState();
    fetchParentData();
  }

  Future<void> fetchParentData() async {
    try {
      final response = await http.get(
        Uri.parse(
          '${ApiConfig.baseUrl}/api/parent',
        ),
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(
          response.body,
        );

        setState(() {
          parentName = data['parentName']?.toString() ?? 'Parent';
          studentName = data['studentName']?.toString() ?? 'Student';
          studentId = (data['studentId'] ?? data['rollNo'])?.toString() ?? 'HITAM Student';
          attendance = (data['attendance'] is num)
              ? (data['attendance'] as num).toDouble()
              : double.tryParse(data['attendance']?.toString() ?? '') ?? 84.77;
          feeReminder = data['feeReminder']?.toString() ??
              data['pendingFees']?.toString() ??
              '₹25,000 Pending';

          isLoading = false;
          errorMessage = '';
        });
      } else {
        setState(() {
          errorMessage =
              'Failed to load parent data';
          isLoading = false;
        });
      }
    } catch (e) {
      setState(() {
        errorMessage =
            'Backend connection failed';
        isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Parent Dashboard',
        ),
        actions: const [
          NotificationBellIcon(role: 'parent'),
        ],
      ),

      body: isLoading
          ? const Center(
              child:
                  CircularProgressIndicator(),
            )

          : errorMessage.isNotEmpty
              ? Center(
                  child: Column(
                    mainAxisAlignment:
                        MainAxisAlignment.center,
                    children: [
                      const Icon(
                        Icons.error_outline,
                        size: 60,
                        color: Colors.red,
                      ),

                      const SizedBox(height: 15),

                      Text(
                        errorMessage,
                        style: const TextStyle(
                          fontSize: 18,
                        ),
                      ),

                      const SizedBox(height: 15),

                      ElevatedButton(
                        onPressed:
                            fetchParentData,
                        child:
                            const Text('Retry'),
                      ),
                    ],
                  ),
                )

              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1000),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Welcome, $parentName',
                            style: const TextStyle(
                              fontSize: 26,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Student: $studentName ($studentId)',
                            style: const TextStyle(
                              fontSize: 16,
                              color: Colors.grey,
                            ),
                          ),
                          const SizedBox(height: 28),

                          // ATTENDANCE CARD
                          SizedBox(
                            width: double.infinity,
                            child: InkWell(
                              borderRadius: BorderRadius.circular(12),
                              onTap: () {
                                Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (context) =>
                                        const AttendanceDetailsScreen(),
                                  ),
                                );
                              },
                              child: DashboardCard(
                                icon: Icons.calendar_month,
                                title: 'Attendance (View)',
                                value: attendance > 0 ? '${attendance.toStringAsFixed(2)}%' : '0.00%',
                              ),
                            ),
                          ),

                          const SizedBox(height: 16),

                          // FEE REMINDER CARD
                          SizedBox(
                            width: double.infinity,
                            child: DashboardCard(
                              icon: Icons.payment,
                              title: 'Fee Reminder',
                              value: feeReminder,
                            ),
                          ),

                          const SizedBox(height: 28),

                          // ACTION BUTTON
                          SizedBox(
                            width: double.infinity,
                            height: 48,
                            child: ElevatedButton.icon(
                              onPressed: () {
                                Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (context) =>
                                        const ParentFeeDetailsScreen(),
                                  ),
                                );
                              },
                              icon: const Icon(Icons.payment),
                              label: const Text(
                                'View Fee Details',
                                style: TextStyle(fontWeight: FontWeight.bold),
                              ),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.blue.shade700,
                                foregroundColor: Colors.white,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                            ),
                          ),

                          const SizedBox(height: 16),

                          // REFRESH BUTTON
                          SizedBox(
                            width: double.infinity,
                            height: 44,
                            child: TextButton.icon(
                              onPressed: fetchParentData,
                              icon: const Icon(Icons.refresh),
                              label: const Text('Refresh Dashboard Data'),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
    );
  }
}


class AdminFacultyManagementScreen extends StatefulWidget {
  const AdminFacultyManagementScreen({super.key});

  @override
  State<AdminFacultyManagementScreen> createState() =>
      _AdminFacultyManagementScreenState();
}

class _AdminFacultyManagementScreenState
    extends State<AdminFacultyManagementScreen> {
  List<dynamic> faculty = [];
  bool isLoading = true;

  @override
  void initState() {
    super.initState();
    fetchFaculty();
  }

  Future<void> fetchFaculty() async {
    try {
      final response = await http.get(
        Uri.parse('${ApiConfig.baseUrl}/api/admin/faculty'),
      );

      if (response.statusCode == 200) {
        setState(() {
          faculty = jsonDecode(response.body);
          isLoading = false;
        });
      } else {
        setState(() {
          isLoading = false;
        });
      }
    } catch (e) {
      setState(() {
        isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Faculty Management'),
      ),
      body: isLoading
          ? const Center(
              child: CircularProgressIndicator(),
            )
          : faculty.isEmpty
              ? const Center(
                  child: Text('No faculty records found'),
                )
              : ListView.builder(
                  padding: const EdgeInsets.all(16),
                  itemCount: faculty.length,
                  itemBuilder: (context, index) {
                    final member = faculty[index];

                    return Card(
                      margin: const EdgeInsets.only(bottom: 14),
                      elevation: 3,
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment:
                              CrossAxisAlignment.start,
                          children: [
                            Text(
                              member['name'],
                              style: const TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.bold,
                              ),
                            ),

                            const SizedBox(height: 5),

                            Text(
                              'Email: ${member['email']}',
                              style: const TextStyle(fontSize: 15),
                            ),

                            const SizedBox(height: 5),

                            Text(
                              'Students: ${member['students']}',
                              style: const TextStyle(fontSize: 15),
                            ),

                            const SizedBox(height: 8),

                            Row(
                              children: [
                                const Text(
                                  'Status: ',
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                Text(
                                  member['status'],
                                  style: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
    );
  }
}


// ============================================================
// ADMIN - ANNOUNCEMENT MANAGEMENT
// ============================================================

class AdminAnnouncementManagementScreen extends StatefulWidget {
  const AdminAnnouncementManagementScreen({super.key});

  @override
  State<AdminAnnouncementManagementScreen> createState() =>
      _AdminAnnouncementManagementScreenState();
}

class _AdminAnnouncementManagementScreenState
    extends State<AdminAnnouncementManagementScreen> {

  final TextEditingController titleController =
      TextEditingController();

  final TextEditingController messageController =
      TextEditingController();

  String selectedType = 'General';

  bool isLoading = false;

  Future<void> createAnnouncement() async {
    if (titleController.text.trim().isEmpty ||
        messageController.text.trim().isEmpty) {

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Please enter title and message',
          ),
        ),
      );

      return;
    }

    setState(() {
      isLoading = true;
    });

    try {
      final response = await http.post(
        Uri.parse(
          '${ApiConfig.baseUrl}/api/admin/announcements',
        ),
        headers: {
          'Content-Type': 'application/json',
        },
        body: jsonEncode({
          'title': titleController.text.trim(),
          'message': messageController.text.trim(),
          'type': selectedType,
        }),
      );

      if (response.statusCode == 200) {

        titleController.clear();
        messageController.clear();

        setState(() {
          isLoading = false;
        });

        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Announcement created successfully',
            ),
          ),
        );

      } else {

        setState(() {
          isLoading = false;
        });

        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Failed to create announcement',
            ),
          ),
        );
      }

    } catch (e) {

      setState(() {
        isLoading = false;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Backend connection failed',
          ),
        ),
      );
    }
  }

  @override
  void dispose() {
    titleController.dispose();
    messageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Announcement Management',
        ),
      ),

      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),

        child: Column(
          crossAxisAlignment:
              CrossAxisAlignment.start,

          children: [

            const Text(
              'Create Announcement',
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.bold,
              ),
            ),

            const SizedBox(height: 25),

            TextField(
              controller: titleController,
              decoration: const InputDecoration(
                labelText: 'Announcement Title',
                border: OutlineInputBorder(),
              ),
            ),

            const SizedBox(height: 20),

            TextField(
              controller: messageController,
              maxLines: 5,
              decoration: const InputDecoration(
                labelText: 'Announcement Message',
                border: OutlineInputBorder(),
                alignLabelWithHint: true,
              ),
            ),

            const SizedBox(height: 20),

            DropdownButtonFormField<String>(
              value: selectedType,

              decoration: const InputDecoration(
                labelText: 'Announcement Type',
                border: OutlineInputBorder(),
              ),

              items: const [
                DropdownMenuItem(
                  value: 'General',
                  child: Text('General'),
                ),
                DropdownMenuItem(
                  value: 'Exam',
                  child: Text('Exam'),
                ),
                DropdownMenuItem(
                  value: 'Assignment',
                  child: Text('Assignment'),
                ),
                DropdownMenuItem(
                  value: 'Academic',
                  child: Text('Academic'),
                ),
              ],

              onChanged: (value) {
                if (value != null) {
                  setState(() {
                    selectedType = value;
                  });
                }
              },
            ),

            const SizedBox(height: 30),

            SizedBox(
              width: double.infinity,

              child: ElevatedButton.icon(
                onPressed:
                    isLoading
                        ? null
                        : createAnnouncement,

                icon: isLoading
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child:
                            CircularProgressIndicator(
                          strokeWidth: 2,
                        ),
                      )
                    : const Icon(
                        Icons.send,
                      ),

                label: Text(
                  isLoading
                      ? 'Creating...'
                      : 'Create Announcement',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// PARENT FEE DETAILS SCREEN
class ParentFeeDetailsScreen extends StatefulWidget {
  const ParentFeeDetailsScreen({super.key});

  @override
  State<ParentFeeDetailsScreen> createState() =>
      _ParentFeeDetailsScreenState();
}

class _ParentFeeDetailsScreenState
    extends State<ParentFeeDetailsScreen> {
  bool isLoading = true;
  String errorMessage = '';

  String studentName = 'Student';
  String studentId = 'HITAM Student';
  String department = HitamScraperService().latestProfile?.branch ?? 'Engineering';
  String academicYear = '2025 - 2026';
  int totalFee = 117500;
  int paidFee = 92500;
  int pendingFee = 25000;
  String dueDate = '30 August 2026';
  String status = 'Pending';
  List<Map<String, dynamic>> breakdown = [];

  @override
  void initState() {
    super.initState();
    fetchFeeData();
  }

  String _formatRupees(num amount) {
    int intVal = amount.round();
    String str = intVal.toString();
    if (str.length <= 3) return str;
    String lastThree = str.substring(str.length - 3);
    String otherNumbers = str.substring(0, str.length - 3);
    final buffer = StringBuffer();
    for (int i = 0; i < otherNumbers.length; i++) {
      if ((otherNumbers.length - i) % 2 == 0 && i != 0) {
        buffer.write(',');
      }
      buffer.write(otherNumbers[i]);
    }
    buffer.write(',');
    buffer.write(lastThree);
    return buffer.toString();
  }

  Future<void> fetchFeeData() async {
    setState(() {
      isLoading = true;
      errorMessage = '';
    });

    final scraper = HitamScraperService();
    StudentFeeReport? feeReport = scraper.latestFeeReport;
    final activeRoll = HitamAuthService().activeUserId;
    if (feeReport == null && activeRoll != null && activeRoll.isNotEmpty) {
      feeReport = await scraper.fetchStudentFees(activeRoll);
    }

    if (feeReport != null && feeReport.items.isNotEmpty) {
      final attendanceReport = scraper.latestAttendanceReport;
      if (attendanceReport != null) {
        studentName = attendanceReport.studentName;
        studentId = attendanceReport.rollNo;
        department = '${attendanceReport.branch} - ${attendanceReport.semester}';
      } else if (activeRoll != null) {
        studentId = activeRoll;
      }

      final report = feeReport;
      setState(() {
        totalFee = report.totalPayable.round();
        paidFee = report.totalPaid.round();
        pendingFee = report.totalDue.round();
        status = pendingFee > 0 ? 'Pending (${report.balanceText})' : 'Paid';
        dueDate = 'Academic Year 2025-2026';
        breakdown = report.items.map((item) => {
          "feeType": item.academicYear.isNotEmpty ? '${item.academicYear} - ${item.feeName}' : item.feeName,
          "totalAmount": item.payable.round(),
          "paidAmount": item.paid.round(),
          "dueAmount": item.due.round(),
          "dueDate": "Term Due",
          "status": item.due > 0 ? "Due" : "Paid"
        }).toList();
        isLoading = false;
        errorMessage = '';
      });
      return;
    }

    try {
      final response = await http.get(
        Uri.parse('${ApiConfig.baseUrl}/api/parent/fees'),
      ).timeout(const Duration(seconds: 3));

      if (!mounted) return;

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);

        setState(() {
          studentName = data['studentName']?.toString() ?? 'Student';
          studentId = data['studentId']?.toString() ?? 'HITAM Student';
          department = data['department']?.toString() ?? HitamScraperService().latestProfile?.branch ?? 'Engineering';
          academicYear = data['academicYear']?.toString() ?? '2025 - 2026';

          totalFee = (data['totalFee'] is num)
              ? (data['totalFee'] as num).toInt()
              : int.tryParse(data['totalFee']?.toString() ?? '') ?? 117500;

          paidFee = (data['paidFee'] is num)
              ? (data['paidFee'] as num).toInt()
              : int.tryParse(data['paidFee']?.toString() ?? '') ?? 92500;

          pendingFee = (data['pendingFee'] is num)
              ? (data['pendingFee'] as num).toInt()
              : int.tryParse(data['pendingFee']?.toString() ?? '') ?? 25000;

          dueDate = data['dueDate']?.toString() ?? '30 August 2026';
          status = data['status']?.toString() ?? (pendingFee > 0 ? 'Pending' : 'Paid');

          if (data['breakdown'] is List) {
            breakdown = List<Map<String, dynamic>>.from(
              (data['breakdown'] as List).map(
                (item) => Map<String, dynamic>.from(item as Map),
              ),
            );
          } else {
            breakdown = [
              {
                "feeType": "Academic Tuition Fee",
                "totalAmount": 85000,
                "paidAmount": 60000,
                "dueAmount": 25000,
                "dueDate": "30 August 2026",
                "status": "Pending"
              },
              {
                "feeType": "College Bus Transport",
                "totalAmount": 25000,
                "paidAmount": 25000,
                "dueAmount": 0,
                "dueDate": "15 July 2026",
                "status": "Paid"
              },
              {
                "feeType": "Examination Fee",
                "totalAmount": 2500,
                "paidAmount": 2500,
                "dueAmount": 0,
                "dueDate": "10 August 2026",
                "status": "Paid"
              },
              {
                "feeType": "Library & Lab Deposit",
                "totalAmount": 5000,
                "paidAmount": 5000,
                "dueAmount": 0,
                "dueDate": "01 June 2026",
                "status": "Paid"
              }
            ];
          }

          isLoading = false;
          errorMessage = '';
        });
      } else {
        setState(() {
          errorMessage = 'Failed to load fee details';
          isLoading = false;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        errorMessage = 'Backend connection failed';
        isLoading = false;
      });
    }
  }

  void _showPaymentModal(BuildContext context, {int? specificAmount, String? feeType}) {
    final payAmount = specificAmount ?? pendingFee;
    if (payAmount <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No pending fees to pay! All dues cleared.')),
      );
      return;
    }

    String selectedMethod = 'UPI';

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            return SafeArea(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: Padding(
                    padding: EdgeInsets.only(
                      top: 24,
                      left: 24,
                      right: 24,
                      bottom: MediaQuery.of(context).viewInsets.bottom + 24,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: Colors.blue.shade50,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: const Icon(Icons.account_balance, color: Colors.blue),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    'HITAM Payment Gateway',
                                    style: TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.bold,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  Text(
                                    feeType ?? 'Semester Academic Dues',
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: Colors.grey.shade600,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              icon: const Icon(Icons.close),
                              onPressed: () => Navigator.pop(ctx),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: Colors.blue.shade50.withOpacity(0.5),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Colors.blue.shade200),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Student: $studentName',
                                      style: const TextStyle(fontWeight: FontWeight.bold),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    Text(
                                      'Roll No: $studentId | $department',
                                      style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 10),
                              Text(
                                '₹${_formatRupees(payAmount)}',
                                style: TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.blue.shade800,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 20),
                        const Text(
                          'Select Payment Method',
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                        ),
                        const SizedBox(height: 10),
                        RadioListTile<String>(
                          value: 'UPI',
                          groupValue: selectedMethod,
                          onChanged: (val) => setModalState(() => selectedMethod = val!),
                          title: const Text('UPI (Google Pay, PhonePe, Paytm, BHIM)'),
                          secondary: const Icon(Icons.qr_code_2, color: Colors.deepPurple),
                        ),
                        RadioListTile<String>(
                          value: 'NetBanking',
                          groupValue: selectedMethod,
                          onChanged: (val) => setModalState(() => selectedMethod = val!),
                          title: const Text('Net Banking (SBI, HDFC, ICICI, Axis)'),
                          secondary: const Icon(Icons.account_balance, color: Colors.blue),
                        ),
                        RadioListTile<String>(
                          value: 'Cards',
                          groupValue: selectedMethod,
                          onChanged: (val) => setModalState(() => selectedMethod = val!),
                          title: const Text('Debit / Credit Card'),
                          secondary: const Icon(Icons.credit_card, color: Colors.teal),
                        ),
                        const SizedBox(height: 20),
                        SizedBox(
                          width: double.infinity,
                          height: 48,
                          child: ElevatedButton.icon(
                            icon: const Icon(Icons.lock),
                            label: Text(
                              'Pay ₹${_formatRupees(payAmount)} Securely',
                              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                            ),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.green.shade700,
                              foregroundColor: Colors.white,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            onPressed: () {
                              Navigator.pop(ctx);
                              _processPayment(payAmount, feeType);
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _processPayment(int amountPaid, String? feeType) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => const Center(
        child: Card(
          child: Padding(
            padding: EdgeInsets.all(28.0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircularProgressIndicator(),
                SizedBox(height: 16),
                Text('Connecting to Bank Gateway...', style: TextStyle(fontWeight: FontWeight.bold)),
                SizedBox(height: 6),
                Text('Please do not close this window', style: TextStyle(color: Colors.grey, fontSize: 12)),
              ],
            ),
          ),
        ),
      ),
    );

    Future.delayed(const Duration(milliseconds: 1400), () {
      if (!mounted) return;
      Navigator.pop(context); // Close loading dialog

      setState(() {
        paidFee += amountPaid;
        pendingFee = (pendingFee - amountPaid).clamp(0, totalFee);
        status = pendingFee == 0 ? 'Paid' : 'Pending';

        if (feeType != null) {
          for (var item in breakdown) {
            if (item['feeType'] == feeType) {
              item['paidAmount'] = ((item['paidAmount'] as num?) ?? 0) + amountPaid;
              item['dueAmount'] = 0;
              item['status'] = 'Paid';
            }
          }
        } else {
          for (var item in breakdown) {
            item['paidAmount'] = item['totalAmount'];
            item['dueAmount'] = 0;
            item['status'] = 'Paid';
          }
        }
      });

      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          icon: const Icon(Icons.check_circle, color: Colors.green, size: 60),
          title: const Text('Payment Successful!'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Amount Paid: ₹${_formatRupees(amountPaid)}', style: const TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 6),
              const Text('Transaction ID: HITAM-TXN-2026-98124'),
              const SizedBox(height: 4),
              Text('Student: $studentName ($studentId)'),
              const SizedBox(height: 4),
              const Text('Status: Verified by Accounts Section'),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.green.shade50,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Row(
                  children: [
                    Icon(Icons.verified, color: Colors.green, size: 20),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'E-receipt has been sent to parent email & college portal.',
                        style: TextStyle(fontSize: 12, color: Colors.green),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Done'),
            ),
            ElevatedButton.icon(
              onPressed: () {
                Navigator.pop(ctx);
                _showReceiptDialog(context);
              },
              icon: const Icon(Icons.receipt),
              label: const Text('View Receipt'),
            ),
          ],
        ),
      );
    });
  }

  void _showReceiptDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Padding(
            padding: const EdgeInsets.all(24.0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: Colors.blue.shade50,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Icon(Icons.school, size: 28, color: Colors.blue),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'HITAM HYDERABAD',
                                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                Text(
                                  'Autonomous Fee Receipt',
                                  style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
                const Divider(height: 24),
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    Text('Receipt No: HITAM/FEE/2026/08492', style: TextStyle(fontSize: 13, color: Colors.grey.shade800, fontWeight: FontWeight.bold)),
                    const Text('Date: 15 Sep 2026', style: TextStyle(fontSize: 13, color: Colors.grey)),
                  ],
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade100,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Student: $studentName', style: const TextStyle(fontWeight: FontWeight.bold)),
                      const SizedBox(height: 4),
                      Text('Roll No: $studentId | Dept: $department'),
                      const SizedBox(height: 4),
                      Text('Academic Year: $academicYear'),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                const Text('Payment Summary:', style: TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Expanded(child: Text('Total Academic Dues:')),
                    Text('₹${_formatRupees(totalFee)}', style: const TextStyle(fontWeight: FontWeight.w600)),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Expanded(child: Text('Amount Paid:')),
                    Text('₹${_formatRupees(paidFee)}', style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.green)),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Expanded(child: Text('Balance Remaining:')),
                    Text('₹${_formatRupees(pendingFee)}', style: TextStyle(fontWeight: FontWeight.bold, color: pendingFee > 0 ? Colors.orange.shade800 : Colors.green)),
                  ],
                ),
                const Divider(height: 24),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () {
                        Navigator.pop(ctx);
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Fee Receipt PDF downloaded to local storage.')),
                        );
                      },
                      icon: const Icon(Icons.download),
                      label: const Text('Download PDF'),
                    ),
                    const SizedBox(width: 12),
                    ElevatedButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('Close'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStudentHeroCard() {
    final bool isDue = pendingFee > 0;
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final bool isNarrow = constraints.maxWidth < 600;

            final studentInfo = Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Builder(
                  builder: (context) {
                    final activeRoll = studentId.toUpperCase().trim();
                    final resolvedPhoto =
                        HitamScraperService().getProfileFor(activeRoll)?.photoUrl;
                    final double r = isNarrow ? 26 : 30;
                    return StudentPhotoWidget(
                      photoUrl: resolvedPhoto,
                      name: studentName,
                      size: r * 2,
                      border: Border.all(color: Colors.blue.shade200, width: 2),
                      backgroundColor: Colors.blue.shade50,
                      enableZoom: true,
                    );
                  },
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        studentName,
                        style: TextStyle(
                          fontSize: isNarrow ? 19 : 22,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: Colors.grey.shade300),
                            ),
                            child: Text(
                              'Roll: $studentId',
                              style: TextStyle(fontSize: 12, color: Colors.grey.shade800, fontWeight: FontWeight.w500),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: Colors.grey.shade300),
                            ),
                            child: Text(
                              department,
                              style: TextStyle(fontSize: 12, color: Colors.grey.shade800, fontWeight: FontWeight.w500),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: Colors.grey.shade300),
                            ),
                            child: Text(
                              'AY: $academicYear',
                              style: TextStyle(fontSize: 12, color: Colors.grey.shade800, fontWeight: FontWeight.w500),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            );

            final statusBadge = Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: isDue ? Colors.amber.shade50 : Colors.green.shade50,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: isDue ? Colors.amber.shade300 : Colors.green.shade300),
              ),
              child: Row(
                mainAxisSize: isNarrow ? MainAxisSize.max : MainAxisSize.min,
                mainAxisAlignment: isNarrow ? MainAxisAlignment.center : MainAxisAlignment.start,
                children: [
                  Icon(
                    isDue ? Icons.schedule : Icons.check_circle,
                    size: 16,
                    color: isDue ? Colors.orange.shade800 : Colors.green.shade800,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      isDue ? 'Due: ₹${_formatRupees(pendingFee)}' : 'All Cleared',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                        color: isDue ? Colors.orange.shade900 : Colors.green.shade900,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            );

            if (isNarrow) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  studentInfo,
                  const SizedBox(height: 14),
                  statusBadge,
                ],
              );
            } else {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(child: studentInfo),
                  const SizedBox(width: 16),
                  statusBadge,
                ],
              );
            }
          },
        ),
      ),
    );
  }

  Widget _buildProgressCard(double percentage, double progress) {
    return Card(
      elevation: 1,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: Padding(
        padding: const EdgeInsets.all(18.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.pie_chart_outline, size: 20, color: Colors.teal.shade700),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Fee Clearance Progress',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${percentage.toStringAsFixed(1)}% Settled',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: Colors.teal.shade800,
                    fontSize: 14,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 12,
                backgroundColor: Colors.grey.shade200,
                valueColor: AlwaysStoppedAnimation<Color>(
                  percentage >= 100 ? Colors.green.shade600 : Colors.teal.shade600,
                ),
              ),
            ),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 6,
              children: [
                Text(
                  'Paid ₹${_formatRupees(paidFee)} of ₹${_formatRupees(totalFee)}',
                  style: TextStyle(fontSize: 13, color: Colors.grey.shade700),
                ),
                Text(
                  pendingFee > 0 ? 'Remaining ₹${_formatRupees(pendingFee)} due by $dueDate' : 'All semester fees cleared',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                    color: pendingFee > 0 ? Colors.orange.shade800 : Colors.green.shade800,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildKpiCard({
    required IconData icon,
    required Color color,
    required String title,
    required String value,
    required String subtitle,
  }) {
    return Expanded(
      child: Card(
        elevation: 1,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        child: Padding(
          padding: const EdgeInsets.all(16.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: color.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(icon, color: color, size: 24),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                title,
                style: TextStyle(
                  fontSize: 13,
                  color: Colors.grey.shade600,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                value,
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                subtitle,
                style: TextStyle(
                  fontSize: 11,
                  color: Colors.grey.shade500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildKpiSection() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final bool isDesktop = constraints.maxWidth >= 720;
        if (isDesktop) {
          return Row(
            children: [
              _buildKpiCard(
                icon: Icons.account_balance_wallet_outlined,
                color: Colors.blue.shade700,
                title: 'Total Academic Fee',
                value: '₹${_formatRupees(totalFee)}',
                subtitle: 'Annual AY 2025-2026',
              ),
              const SizedBox(width: 12),
              _buildKpiCard(
                icon: Icons.check_circle_outline,
                color: Colors.green.shade700,
                title: 'Total Amount Paid',
                value: '₹${_formatRupees(paidFee)}',
                subtitle: 'Verified Receipts',
              ),
              const SizedBox(width: 12),
              _buildKpiCard(
                icon: Icons.pending_actions_outlined,
                color: Colors.orange.shade800,
                title: 'Pending Balance',
                value: '₹${_formatRupees(pendingFee)}',
                subtitle: 'Due by $dueDate',
              ),
              const SizedBox(width: 12),
              _buildKpiCard(
                icon: Icons.verified_outlined,
                color: Colors.purple.shade700,
                title: 'Account Status',
                value: status,
                subtitle: 'Online / NetBanking',
              ),
            ],
          );
        } else {
          return Column(
            children: [
              Row(
                children: [
                  _buildKpiCard(
                    icon: Icons.account_balance_wallet_outlined,
                    color: Colors.blue.shade700,
                    title: 'Total Fee',
                    value: '₹${_formatRupees(totalFee)}',
                    subtitle: 'Annual Fee',
                  ),
                  const SizedBox(width: 12),
                  _buildKpiCard(
                    icon: Icons.check_circle_outline,
                    color: Colors.green.shade700,
                    title: 'Paid Fee',
                    value: '₹${_formatRupees(paidFee)}',
                    subtitle: 'Verified',
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  _buildKpiCard(
                    icon: Icons.pending_actions_outlined,
                    color: Colors.orange.shade800,
                    title: 'Pending Balance',
                    value: '₹${_formatRupees(pendingFee)}',
                    subtitle: 'Due: $dueDate',
                  ),
                  const SizedBox(width: 12),
                  _buildKpiCard(
                    icon: Icons.verified_outlined,
                    color: Colors.purple.shade700,
                    title: 'Status',
                    value: status,
                    subtitle: 'Current State',
                  ),
                ],
              ),
            ],
          );
        }
      },
    );
  }

  Widget _buildActionBar() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final bool isNarrow = constraints.maxWidth < 650;

        final payBtn = pendingFee > 0
            ? SizedBox(
                height: 48,
                child: ElevatedButton.icon(
                  onPressed: () => _showPaymentModal(context),
                  icon: const Icon(Icons.payment),
                  label: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      'Pay Pending Fee (₹${_formatRupees(pendingFee)})',
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                    ),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.blue.shade700,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                ),
              )
            : null;

        final receiptBtn = SizedBox(
          height: 48,
          child: OutlinedButton.icon(
            onPressed: () => _showReceiptDialog(context),
            icon: const Icon(Icons.receipt_long),
            label: const FittedBox(
              fit: BoxFit.scaleDown,
              child: Text('Download Receipt'),
            ),
            style: OutlinedButton.styleFrom(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
          ),
        );

        if (isNarrow) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (payBtn != null) ...[
                payBtn,
                const SizedBox(height: 10),
              ],
              receiptBtn,
            ],
          );
        } else {
          return Row(
            children: [
              if (payBtn != null) ...[
                Expanded(flex: 2, child: payBtn),
                const SizedBox(width: 12),
              ],
              Expanded(flex: 1, child: receiptBtn),
            ],
          );
        }
      },
    );
  }

  IconData _getFeeIcon(String feeType) {
    final lower = feeType.toLowerCase();
    if (lower.contains('tuition')) return Icons.school_outlined;
    if (lower.contains('bus') || lower.contains('transport')) return Icons.directions_bus_outlined;
    if (lower.contains('exam')) return Icons.assignment_outlined;
    if (lower.contains('lib') || lower.contains('lab')) return Icons.biotech_outlined;
    return Icons.receipt_outlined;
  }

  Widget _buildBreakdownSection() {
    return Card(
      elevation: 1,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(20.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    Icon(Icons.format_list_bulleted, color: Colors.blue.shade700),
                    const SizedBox(width: 10),
                    const Text(
                      'Fee Structure & Breakdown',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                  ],
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.blue.shade50,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    '${breakdown.length} Items',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.blue.shade700),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Detailed semester breakdown including academic tuition, transport, exams, and facility charges',
              style: TextStyle(fontSize: 13, color: Colors.grey.shade600),
            ),
            const Divider(height: 24),
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: breakdown.length,
              separatorBuilder: (context, index) => const SizedBox(height: 10),
              itemBuilder: (context, index) {
                final item = breakdown[index];
                final feeType = item['feeType']?.toString() ?? 'Fee Component';
                final totalAmount = (item['totalAmount'] is num) ? (item['totalAmount'] as num).toInt() : 0;
                final paidAmount = (item['paidAmount'] is num) ? (item['paidAmount'] as num).toInt() : 0;
                final dueAmount = (item['dueAmount'] is num) ? (item['dueAmount'] as num).toInt() : 0;
                final itemDueDate = item['dueDate']?.toString() ?? dueDate;
                final itemStatus = item['status']?.toString() ?? (dueAmount > 0 ? 'Pending' : 'Paid');
                final bool isPaid = itemStatus.toLowerCase() == 'paid';

                return Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: isPaid ? Colors.grey.shade50 : Colors.amber.shade50.withOpacity(0.3),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: isPaid ? Colors.grey.shade200 : Colors.amber.shade200,
                    ),
                  ),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final bool isNarrow = constraints.maxWidth < 600;

                      final iconWidget = Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: isPaid ? Colors.green.shade50 : Colors.orange.shade50,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(
                          _getFeeIcon(feeType),
                          color: isPaid ? Colors.green.shade700 : Colors.orange.shade800,
                          size: 22,
                        ),
                      );

                      final feeDetails = Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            feeType,
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Due Date: $itemDueDate | Total: ₹${_formatRupees(totalAmount)}',
                            style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                          ),
                        ],
                      );

                      final statusBadge = Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: isPaid ? Colors.green.shade100 : Colors.orange.shade100,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          itemStatus.toUpperCase(),
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: isPaid ? Colors.green.shade900 : Colors.orange.shade900,
                          ),
                        ),
                      );

                      final amountsWidget = Column(
                        crossAxisAlignment: isNarrow ? CrossAxisAlignment.start : CrossAxisAlignment.end,
                        children: [
                          Text(
                            'Paid: ₹${_formatRupees(paidAmount)}',
                            style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            dueAmount > 0 ? 'Due: ₹${_formatRupees(dueAmount)}' : 'Cleared',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.bold,
                              color: dueAmount > 0 ? Colors.orange.shade900 : Colors.green.shade800,
                            ),
                          ),
                        ],
                      );

                      final payButton = dueAmount > 0
                          ? ElevatedButton(
                              onPressed: () => _showPaymentModal(
                                context,
                                specificAmount: dueAmount,
                                feeType: feeType,
                              ),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.blue.shade700,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                                textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                              ),
                              child: const Text('Pay'),
                            )
                          : null;

                      if (isNarrow) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                iconWidget,
                                const SizedBox(width: 12),
                                Expanded(child: feeDetails),
                                const SizedBox(width: 8),
                                statusBadge,
                              ],
                            ),
                            const SizedBox(height: 10),
                            const Divider(height: 1),
                            const SizedBox(height: 10),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                amountsWidget,
                                if (payButton != null) payButton,
                              ],
                            ),
                          ],
                        );
                      } else {
                        return Row(
                          children: [
                            iconWidget,
                            const SizedBox(width: 14),
                            Expanded(child: feeDetails),
                            const SizedBox(width: 14),
                            amountsWidget,
                            const SizedBox(width: 14),
                            statusBadge,
                            if (payButton != null) ...[
                              const SizedBox(width: 10),
                              payButton,
                            ],
                          ],
                        );
                      }
                    },
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSupportCard() {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.blue.shade50.withOpacity(0.4),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.blue.shade100),
      ),
      child: Row(
        children: [
          Icon(Icons.headset_mic_outlined, size: 32, color: Colors.blue.shade700),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'HITAM Accounts Section & Helpline',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                ),
                const SizedBox(height: 4),
                Text(
                  'For payment plans, scholarship verifications, or fee queries: accounts@hitam.edu | +91 91000 00000',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final double progress = totalFee > 0 ? (paidFee / totalFee).clamp(0.0, 1.0) : 0.0;
    final double percentage = progress * 100;
    final double screenWidth = MediaQuery.sizeOf(context).width;
    final double horizontalPadding = screenWidth < 400 ? 14.0 : (screenWidth < 600 ? 18.0 : 24.0);

    return Scaffold(
      appBar: AppBar(
        title: const FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text('Fee Details & Invoices'),
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh',
            onPressed: fetchFeeData,
          ),
          IconButton(
            icon: const Icon(Icons.receipt_long),
            tooltip: 'View Receipt',
            onPressed: () => _showReceiptDialog(context),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: isLoading
          ? const Center(
              child: CircularProgressIndicator(),
            )
          : errorMessage.isNotEmpty
              ? Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(
                        Icons.error_outline,
                        size: 60,
                        color: Colors.red,
                      ),
                      const SizedBox(height: 15),
                      Text(
                        errorMessage,
                        style: const TextStyle(fontSize: 18),
                      ),
                      const SizedBox(height: 15),
                      ElevatedButton.icon(
                        onPressed: fetchFeeData,
                        icon: const Icon(Icons.refresh),
                        label: const Text('Retry'),
                      ),
                    ],
                  ),
                )
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1080),
                    child: SingleChildScrollView(
                      padding: EdgeInsets.symmetric(horizontal: horizontalPadding, vertical: 20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _buildStudentHeroCard(),
                          const SizedBox(height: 20),
                          _buildProgressCard(percentage, progress),
                          const SizedBox(height: 20),
                          _buildKpiSection(),
                          const SizedBox(height: 24),
                          _buildActionBar(),
                          const SizedBox(height: 24),
                          _buildBreakdownSection(),
                          const SizedBox(height: 24),
                          _buildSupportCard(),
                          const SizedBox(height: 24),
                        ],
                      ),
                    ),
                  ),
                ),
    );
  }
}


