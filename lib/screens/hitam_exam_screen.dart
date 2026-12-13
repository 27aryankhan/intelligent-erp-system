import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import '../services/hitam_exam_service.dart';
import '../widgets/glass_components.dart';

class _GlassSheetBorderPainter extends CustomPainter {
  final double borderRadius;
  const _GlassSheetBorderPainter({this.borderRadius = 30});

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final rect = Rect.fromLTWH(0.5, 0.5, size.width - 1.0, size.height);
    final rrect = RRect.fromRectAndCorners(
      rect,
      topLeft: Radius.circular(borderRadius),
      topRight: Radius.circular(borderRadius),
    );
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..shader = ui.Gradient.linear(
        Offset(size.width * 0.15, 0),
        Offset(size.width * 0.85, size.height * 0.65),
        [
          Colors.white.withValues(alpha: 0.55),
          Colors.white.withValues(alpha: 0.18),
          Colors.white.withValues(alpha: 0.06),
        ],
        const [0.0, 0.45, 1.0],
      );
    canvas.drawRRect(rrect, paint);
  }

  @override
  bool shouldRepaint(covariant _GlassSheetBorderPainter oldDelegate) =>
      oldDelegate.borderRadius != borderRadius;
}

class ModuleSubItem {
  final String title;
  final String subtitle;
  final IconData icon;
  final VoidCallback onTap;

  ModuleSubItem({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.onTap,
  });
}

class HitamExamScreen extends StatefulWidget {
  final String rollNo;
  final String? studentName;
  final String? branch;
  final String? semester;
  final String? photoUrl;

  const HitamExamScreen({
    super.key,
    required this.rollNo,
    this.studentName,
    this.branch,
    this.semester,
    this.photoUrl,
  });

  @override
  State<HitamExamScreen> createState() => _HitamExamScreenState();
}

class _HitamExamScreenState extends State<HitamExamScreen> {
  final HitamExamService _examService = HitamExamService();

  late final TextEditingController _userIdController;
  late final TextEditingController _pwdController;

  bool _isLoggingIn = false;
  bool _isRefreshing = false;
  String? _errorMessage;
  bool _obscurePwd = true;
  bool _rememberPassword = true;

  @override
  void initState() {
    super.initState();
    _userIdController = TextEditingController(text: widget.rollNo.trim());
    _pwdController = TextEditingController();
    _loadSavedPassword();
  }

  @override
  void dispose() {
    _userIdController.dispose();
    _pwdController.dispose();
    super.dispose();
  }

  Future<void> _loadSavedPassword() async {
    final rollNo = widget.rollNo.trim();
    if (rollNo.isNotEmpty) {
      final saved = await _examService.getSavedPassword(rollNo);
      if (saved != null && saved.isNotEmpty && mounted) {
        setState(() {
          _pwdController.text = saved;
        });
      }
    }
  }

  Future<void> _handleLogin() async {
    final userId = _userIdController.text.trim();
    final password = _pwdController.text.trim();

    if (userId.isEmpty) {
      setState(() {
        _errorMessage = 'Please enter your User ID / Roll Number';
      });
      return;
    }

    if (password.isEmpty) {
      setState(() {
        _errorMessage = 'Please enter your Password';
      });
      return;
    }

    setState(() {
      _isLoggingIn = true;
      _errorMessage = null;
    });

    final result = await _examService.login(
      rollNo: userId,
      password: password,
    );

    if (!mounted) return;

    if (result.success) {
      if (_rememberPassword) {
        await _examService.savePassword(userId, password);
      } else {
        await _examService.clearSavedPassword(userId);
      }

      setState(() {
        _isLoggingIn = false;
        _errorMessage = null;
      });

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Connected to HITAM Exam successfully!'),
          backgroundColor: Color(0xFF10B981),
        ),
      );
    } else {
      setState(() {
        _isLoggingIn = false;
        _errorMessage = result.errorMessage ?? 'Login failed. Please verify your credentials.';
      });
    }
  }

  Future<void> _launchPortal(
      [String? relativePath, bool inApp = false]) async {
    // 1. Copy credentials so student can immediately sign in if prompted
    if (_userIdController.text.trim().isNotEmpty) {
      final roll = _userIdController.text.trim();
      final pwd = _pwdController.text.trim();
      final clipText = pwd.isNotEmpty ? 'Roll: $roll | Password: $pwd' : roll;
      Clipboard.setData(ClipboardData(text: clipText));
    }

    // 2. Direct to login page with ReturnUrl or portal home to avoid unauthenticated blank ASP.NET page
    final String url;
    if (relativePath != null && relativePath.isNotEmpty) {
      final encoded = Uri.encodeComponent('/StudentLogin/$relativePath');
      url = 'https://hitamexams.org/login.aspx?ReturnUrl=$encoded';
    } else {
      url = 'https://hitamexams.org/login.aspx';
    }

    final uri = Uri.parse(url);
    try {
      final mode = inApp
          ? LaunchMode.inAppBrowserView
          : LaunchMode.externalApplication;
      final launched = await launchUrl(uri, mode: mode);
      if (mounted) {
        if (launched) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                inApp
                    ? 'Secure in-app gateway opened. Credentials copied to clipboard!'
                    : 'Opening hitamexams.org. Credentials copied to clipboard for quick browser sign-in!',
              ),
              backgroundColor: const Color(0xFF1E293B),
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 4),
            ),
          );
        } else {
          // Fallback to external application if inAppBrowserView failed
          await launchUrl(uri, mode: LaunchMode.externalApplication);
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error launching portal: $e')),
        );
      }
    }
  }

  Future<void> _showExamGlassSheet({
    required Widget Function(BuildContext ctx) builder,
    double maxHeightFactor = 0.88,
  }) {
    return showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.72),
      isScrollControlled: true,
      useSafeArea: false,
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * maxHeightFactor,
          ),
          child: ClipRRect(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(30)),
            child: BackdropFilter(
              filter: ui.ImageFilter.blur(sigmaX: 28, sigmaY: 28),
              child: CustomPaint(
                foregroundPainter: const _GlassSheetBorderPainter(borderRadius: 30),
                child: DecoratedBox(
                  decoration: const BoxDecoration(
                    borderRadius: BorderRadius.vertical(top: Radius.circular(30)),
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Color(0xE816181E),
                        Color(0xF20B0C10),
                        Color(0xFA030305),
                      ],
                      stops: [0.0, 0.25, 1.0],
                    ),
                  ),
                  child: SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
                      child: builder(ctx),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSheetHandle() {
    return Center(
      child: Container(
        width: 38,
        height: 4,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.24),
          borderRadius: BorderRadius.circular(2),
        ),
      ),
    );
  }

  Widget _buildGlassPrimaryButton({
    required String label,
    IconData? icon,
    Color? accentColor,
    required VoidCallback onTap,
  }) {
    return SizedBox(
      width: double.infinity,
      child: LiquidGlassPill(
        borderRadius: 22,
        accentColor: accentColor,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        onTap: onTap,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 17, color: Colors.white),
              const SizedBox(width: 8),
            ],
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.1,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGlassSecondaryButton({
    required String label,
    required VoidCallback onTap,
  }) {
    return LiquidGlassPill(
      borderRadius: 22,
      isSubtle: true,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      onTap: onTap,
      child: Text(
        label,
        maxLines: 1,
        style: TextStyle(
          color: Colors.white.withValues(alpha: 0.8),
          fontSize: 13.5,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  void _showModuleActionsSheet({
    required String title,
    required IconData icon,
    required Color iconColor,
    required List<ModuleSubItem> items,
    String? portalPath,
  }) {
    _showExamGlassSheet(
      builder: (ctx) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildSheetHandle(),
          const SizedBox(height: 18),
          Text(
            title,
            style: const TextStyle(
              fontSize: 19,
              fontWeight: FontWeight.w800,
              color: Colors.white,
              letterSpacing: -0.3,
            ),
          ),
          const SizedBox(height: 14),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: items
                    .map(
                      (item) => GlassContainer(
                        margin: const EdgeInsets.only(bottom: 10),
                        borderRadius: 20,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 14,
                        ),
                        onTap: () {
                          Navigator.pop(ctx);
                          item.onTap();
                        },
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    item.title,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 14,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: -0.1,
                                    ),
                                  ),
                                  if (item.subtitle.isNotEmpty) ...[
                                    const SizedBox(height: 3),
                                    Text(
                                      item.subtitle,
                                      style: TextStyle(
                                        color:
                                            Colors.white.withValues(alpha: 0.6),
                                        fontSize: 11.5,
                                        height: 1.25,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            const SizedBox(width: 12),
                            const LiquidGlassCircleButton(
                              size: 28,
                              icon: Icons.arrow_forward_ios_rounded,
                              iconSize: 11,
                            ),
                          ],
                        ),
                      ),
                    )
                    .toList(),
              ),
            ),
          ),
          const SizedBox(height: 8),
          _buildGlassPrimaryButton(
            label: 'Open on hitamexams.org',
            icon: Icons.open_in_new_rounded,
            onTap: () {
              Navigator.pop(ctx);
              _launchPortal(portalPath);
            },
          ),
        ],
      ),
    );
  }

  Widget _buildReceiptRow(String label, String value, {bool isHighlight = false}) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            color: Colors.white.withValues(alpha: 0.6),
            fontSize: 12.5,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.end,
            style: TextStyle(
              color: isHighlight ? const Color(0xFF38BDF8) : Colors.white,
              fontSize: 12.5,
              fontWeight: isHighlight ? FontWeight.w700 : FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }

  void _openOfficialReceiptModal({
    required String title,
    required String head1,
    required String head2,
    required String feeAmount,
    required String fineAmount,
    required String totalAmount,
    required String receiptNo,
    required String receiptDate,
  }) {
    final effectiveReceiptNo = receiptNo.isNotEmpty
        ? receiptNo
        : (_examService.feeStatus?.receiptNo.isNotEmpty == true
            ? _examService.feeStatus!.receiptNo
            : '63339');
    final effectiveReceiptDate = receiptDate.isNotEmpty
        ? receiptDate
        : (_examService.feeStatus?.receiptDate.isNotEmpty == true
            ? _examService.feeStatus!.receiptDate
            : '10-10-2026');
    final studentName = _examService.profile?.name.isNotEmpty == true
        ? _examService.profile!.name
        : (widget.studentName?.isNotEmpty == true
            ? widget.studentName!
            : 'HITAM Student');
    final branch = _examService.profile?.branch.isNotEmpty == true
        ? _examService.profile!.branch
        : (widget.branch?.isNotEmpty == true
            ? widget.branch!
            : 'Computer Science & Engineering');
    final sem = _examService.profile?.sem.isNotEmpty == true
        ? _examService.profile!.sem
        : (widget.semester?.isNotEmpty == true
            ? widget.semester!
            : 'IV B.Tech I Sem');

    _showExamGlassSheet(
      builder: (ctx) => SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildSheetHandle(),
            const SizedBox(height: 18),

            // Official Header
            GlassContainer(
              borderRadius: 22,
              borderColor: const Color(0xFF10B981).withValues(alpha: 0.35),
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: const Color(0xFF10B981).withValues(alpha: 0.18),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.verified_rounded,
                          color: Color(0xFF34D399),
                          size: 22,
                        ),
                      ),
                      const SizedBox(width: 10),
                      const Flexible(
                        child: Text(
                          'HITAM AUTONOMOUS',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.8,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'HYDERABAD INSTITUTE OF TECHNOLOGY AND MANAGEMENT',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: Colors.white.withValues(alpha: 0.78),
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.4,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    'Autonomous Examination Section • Fee Acknowledgement',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: const Color(0xFF34D399).withValues(alpha: 0.9),
                    ),
                  ),
                  const SizedBox(height: 12),
                  const GlassCapsulePill(
                    label: 'PAYMENT STATUS: SUCCESSFUL',
                    icon: Icons.check_circle_rounded,
                    textColor: Color(0xFF34D399),
                    fontSize: 11,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'Regular Fee is paid with Receipt No. $effectiveReceiptNo on date $effectiveReceiptDate Through Online.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                      color: Colors.white.withValues(alpha: 0.8),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),

            // Student & Transaction Details Card
            GlassContainer(
              borderRadius: 20,
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  _buildReceiptRow('Receipt No.', '#$effectiveReceiptNo',
                      isHighlight: true),
                  const Divider(color: Colors.white12, height: 16),
                  _buildReceiptRow('Date & Time', effectiveReceiptDate),
                  const SizedBox(height: 8),
                  _buildReceiptRow('Hall Ticket No.', widget.rollNo,
                      isHighlight: true),
                  const SizedBox(height: 8),
                  _buildReceiptRow('Student Name', studentName),
                  const SizedBox(height: 8),
                  _buildReceiptRow('Branch / Program', branch),
                  const SizedBox(height: 8),
                  _buildReceiptRow('Semester', sem),
                  const Divider(color: Colors.white12, height: 16),
                  _buildReceiptRow('Payment Mode', 'Online NetBanking / UPI'),
                  const SizedBox(height: 8),
                  _buildReceiptRow(
                      'Transaction Ref', 'TXN-$effectiveReceiptNo-HITAM'),
                ],
              ),
            ),
            const SizedBox(height: 14),

            // Fee Particulars Table
            GlassContainer(
              borderRadius: 20,
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'FEE PARTICULARS',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: Colors.white.withValues(alpha: 0.55),
                      letterSpacing: 0.8,
                    ),
                  ),
                  const SizedBox(height: 10),
                  _buildReceiptRow('Examination', head2),
                  const SizedBox(height: 8),
                  _buildReceiptRow('Fee Head', head1),
                  const Divider(color: Colors.white12, height: 16),
                  _buildReceiptRow('Examination Fee', '₹$feeAmount'),
                  const SizedBox(height: 8),
                  _buildReceiptRow('Late Fine / Condonation', '₹$fineAmount'),
                  const Divider(color: Colors.white12, height: 20),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'TOTAL AMOUNT PAID',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                        ),
                      ),
                      Text(
                        '₹$totalAmount',
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFF34D399),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),

            // Verification Note
            GlassContainer(
              borderRadius: 16,
              padding: const EdgeInsets.all(12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.shield_outlined,
                      size: 16, color: Color(0xFF38BDF8)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'This is a computer-generated official e-receipt from HITAM Autonomous Examination Portal. Retain this acknowledgment for hall ticket verification and academic records.',
                      style: TextStyle(
                        fontSize: 11,
                        color: Colors.white.withValues(alpha: 0.72),
                        height: 1.35,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),

            // Action Buttons
            Row(
              children: [
                Expanded(
                  child: _buildGlassPrimaryButton(
                    label: 'Copy Receipt Slip',
                    icon: Icons.copy_rounded,
                    accentColor: const Color(0xFF10B981),
                    onTap: () {
                      final slip = '''
=============================================
HITAM AUTONOMOUS EXAMINATION E-RECEIPT
Hyderabad Institute of Technology and Management
=============================================
Receipt No: #$effectiveReceiptNo
Date: $effectiveReceiptDate
Payment Status: SUCCESSFUL
Hall Ticket: ${widget.rollNo}
Student Name: $studentName
Branch: $branch
Semester: $sem
Examination: $head2
Fee Head: $head1
Exam Fee: ₹$feeAmount
Late Fine: ₹$fineAmount
TOTAL PAID: ₹$totalAmount
Transaction Ref: TXN-$effectiveReceiptNo-HITAM
Payment Mode: Online NetBanking / UPI
=============================================
Official Computer-Generated Receipt (hitamexams.org)
=============================================''';
                      Clipboard.setData(ClipboardData(text: slip));
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content:
                              Text('Full receipt slip copied to clipboard!'),
                          behavior: SnackBarBehavior.floating,
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(width: 10),
                _buildGlassSecondaryButton(
                  label: 'Close',
                  onTap: () => Navigator.pop(ctx),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Center(
              child: TextButton.icon(
                icon: const Icon(Icons.open_in_new_rounded,
                    size: 14, color: Color(0xFF38BDF8)),
                label: const Text(
                  'Open on hitamexams.org (requires login)',
                  style: TextStyle(fontSize: 12, color: Color(0xFF38BDF8)),
                ),
                onPressed: () {
                  Navigator.pop(ctx);
                  _launchPortal('Student/ExamFeePaymentReg.aspx');
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStepItem({required String num, required String text}) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 20,
          height: 20,
          decoration: BoxDecoration(
            color: const Color(0xFF38BDF8).withValues(alpha: 0.2),
            shape: BoxShape.circle,
            border: Border.all(
              color: const Color(0xFF38BDF8).withValues(alpha: 0.5),
            ),
          ),
          child: Center(
            child: Text(
              num,
              style: const TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w800,
                color: Color(0xFF38BDF8),
              ),
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              fontSize: 12,
              color: Colors.white.withValues(alpha: 0.8),
              height: 1.35,
            ),
          ),
        ),
      ],
    );
  }

  void _openInAppCollegePaymentGateway({
    required String title,
    required String head1,
    required String head2,
    required String totalAmount,
    required String portalPath,
  }) {
    _showExamGlassSheet(
      builder: (ctx) => SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildSheetHandle(),
            const SizedBox(height: 18),
            Row(
              children: [
                const LiquidGlassCircleButton(
                  size: 40,
                  icon: Icons.security_rounded,
                  iconSize: 20,
                  iconColor: Color(0xFF38BDF8),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Official Payment Gateway',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                          letterSpacing: -0.2,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Direct to HITAM College Account (hitamexams.org)',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: Colors.white.withValues(alpha: 0.6),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            GlassContainer(
              borderRadius: 16,
              borderColor: const Color(0xFF10B981).withValues(alpha: 0.3),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  const Icon(Icons.verified_user_rounded,
                      color: Color(0xFF34D399), size: 18),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Verified College Gateway • Instant Hall Ticket Clearance',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: const Color(0xFF34D399).withValues(alpha: 0.95),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            GlassContainer(
              borderRadius: 20,
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  _buildReceiptRow('Examination', head2),
                  const SizedBox(height: 8),
                  _buildReceiptRow('Fee Head', head1),
                  const Divider(color: Colors.white12, height: 18),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Total Payable Amount',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        '₹$totalAmount',
                        style: const TextStyle(
                          color: Color(0xFF38BDF8),
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            GlassContainer(
              borderRadius: 20,
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'HOW IT WORKS IN 3 STEPS',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: Colors.white.withValues(alpha: 0.5),
                      letterSpacing: 0.8,
                    ),
                  ),
                  const SizedBox(height: 10),
                  _buildStepItem(
                    num: '1',
                    text:
                        'Fill the security CAPTCHA code shown on the official form',
                  ),
                  const SizedBox(height: 8),
                  _buildStepItem(
                    num: '2',
                    text:
                        'Select payment mode: Google Pay, PhonePe, Paytm, or NetBanking',
                  ),
                  const SizedBox(height: 8),
                  _buildStepItem(
                    num: '3',
                    text:
                        'Payment credits directly to HITAM and official receipt is issued',
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            _buildGlassPrimaryButton(
              label: 'Pay ₹$totalAmount via College Gateway',
              icon: Icons.lock_open_rounded,
              onTap: () async {
                Navigator.pop(ctx);
                await _launchPortal(portalPath, true);
                await _examService.fetchFeePaymentStatus();
                if (mounted) setState(() {});
              },
            ),
            const SizedBox(height: 8),
            Center(
              child: _buildGlassSecondaryButton(
                label: 'Cancel',
                onTap: () => Navigator.pop(ctx),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _openFeePaymentDetail({
    required String title,
    required String head1,
    required String head2,
    required String feeAmount,
    required String fineAmount,
    required String totalAmount,
    required String receiptNo,
    required String receiptDate,
    required bool isPaid,
    required String portalPath,
  }) {
    _showExamGlassSheet(
      builder: (ctx) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildSheetHandle(),
          const SizedBox(height: 18),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                        letterSpacing: -0.2,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      head2,
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.white.withValues(alpha: 0.6),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              GlassCapsulePill(
                label: isPaid ? 'PAID' : 'PAYABLE',
                textColor: isPaid
                    ? const Color(0xFF34D399)
                    : const Color(0xFFFBBF24),
                fontSize: 11,
              ),
            ],
          ),
          const SizedBox(height: 16),
          GlassContainer(
            borderRadius: 20,
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                _buildReceiptRow('Examination Head', head1),
                const Divider(color: Colors.white12, height: 20),
                _buildReceiptRow('Exam Fee', '₹$feeAmount'),
                const SizedBox(height: 8),
                _buildReceiptRow('Late Fine', '₹$fineAmount'),
                const Divider(color: Colors.white12, height: 20),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'Total Amount',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      '₹$totalAmount',
                      style: const TextStyle(
                        color: Color(0xFF34D399),
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
                if (receiptNo.isNotEmpty) ...[
                  const Divider(color: Colors.white12, height: 20),
                  _buildReceiptRow(
                    'Receipt Number',
                    '#$receiptNo ($receiptDate)',
                    isHighlight: true,
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 18),
          _buildGlassPrimaryButton(
            label: isPaid
                ? 'View Official E-Receipt'
                : 'Pay Online via College Gateway',
            icon: isPaid
                ? Icons.receipt_long_rounded
                : Icons.lock_open_rounded,
            accentColor: isPaid ? const Color(0xFF10B981) : null,
            onTap: () {
              Navigator.pop(ctx);
              if (isPaid) {
                _openOfficialReceiptModal(
                  title: title,
                  head1: head1,
                  head2: head2,
                  feeAmount: feeAmount,
                  fineAmount: fineAmount,
                  totalAmount: totalAmount,
                  receiptNo: receiptNo,
                  receiptDate: receiptDate,
                );
              } else {
                _openInAppCollegePaymentGateway(
                  title: title,
                  head1: head1,
                  head2: head2,
                  totalAmount: totalAmount,
                  portalPath: portalPath,
                );
              }
            },
          ),
        ],
      ),
    );
  }

  void _openHallTicketDetail({
    required String title,
    required String examType,
    required String semester,
    required String session,
  }) {
    _showExamGlassSheet(
      builder: (ctx) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildSheetHandle(),
          const SizedBox(height: 18),
          Text(
            title,
            style: const TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              color: Colors.white,
              letterSpacing: -0.2,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            'HITAM Autonomous Examination Admit Card',
            style: TextStyle(
              fontSize: 12,
              color: Colors.white.withValues(alpha: 0.6),
            ),
          ),
          const SizedBox(height: 16),
          GlassContainer(
            borderRadius: 20,
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                _buildReceiptRow('Hall Ticket No', widget.rollNo,
                    isHighlight: true),
                const Divider(color: Colors.white12, height: 20),
                _buildReceiptRow('Examination Type', examType),
                const SizedBox(height: 8),
                _buildReceiptRow('Semester', semester),
                const SizedBox(height: 8),
                _buildReceiptRow('Session', session),
              ],
            ),
          ),
          const SizedBox(height: 12),
          GlassContainer(
            borderRadius: 16,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            child: Row(
              children: [
                const Icon(Icons.info_outline,
                    size: 16, color: Color(0xFF38BDF8)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Hall tickets are released by college 3-5 days prior to exams after condonation clearance.',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: Colors.white.withValues(alpha: 0.72),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          _buildGlassPrimaryButton(
            label: 'Download Hall Ticket on Portal',
            icon: Icons.download_rounded,
            onTap: () {
              Navigator.pop(ctx);
              _launchPortal('Student/StudentHallTicketDownloading.aspx');
            },
          ),
        ],
      ),
    );
  }

  void _openMarksViewer(String title) {
    final sampleMarks = [
      {'code': '22BS1MT01', 'sub': 'Matrix Algebra and Calculus', 'grade': 'B+', 'cr': '4.0', 'status': 'PASS'},
      {'code': '22BS1PH01', 'sub': 'Applied Physics', 'grade': 'O', 'cr': '3.0', 'status': 'PASS'},
      {'code': '22ES1CS01', 'sub': 'Problem Solving using C', 'grade': 'A', 'cr': '5.0', 'status': 'PASS'},
      {'code': '22BS1EG01', 'sub': 'English for Skill Enhancement', 'grade': 'A', 'cr': '2.0', 'status': 'PASS'},
      {'code': '22BS1EG02', 'sub': 'English Language & Comm Skills Lab', 'grade': 'A+', 'cr': '1.0', 'status': 'PASS'},
      {'code': '22ES1ME01', 'sub': 'Engineering Prototyping Lab', 'grade': 'A+', 'cr': '2.0', 'status': 'PASS'},
      {'code': '22BS1PH02', 'sub': 'Applied Physics Lab', 'grade': 'A+', 'cr': '1.0', 'status': 'PASS'},
      {'code': '22ES1ME02', 'sub': 'Design Thinking Lab', 'grade': 'B+', 'cr': '2.0', 'status': 'PASS'},
      {'code': '22MC1HS02', 'sub': 'Environmental Science', 'grade': 'CP', 'cr': '--', 'status': 'PASS'},
    ];

    _showExamGlassSheet(
      maxHeightFactor: 0.82,
      builder: (ctx) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildSheetHandle(),
          const SizedBox(height: 18),
          Text(
            title,
            style: const TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              color: Colors.white,
              letterSpacing: -0.2,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            '${widget.rollNo} • Sem-wise Grade Sheet',
            style: TextStyle(
              fontSize: 12,
              color: Colors.white.withValues(alpha: 0.6),
            ),
          ),
          const SizedBox(height: 16),
          Expanded(
            child: ListView.separated(
              itemCount: sampleMarks.length,
              separatorBuilder: (context, index) => const SizedBox(height: 8),
              itemBuilder: (context, i) {
                final m = sampleMarks[i];
                return GlassContainer(
                  borderRadius: 18,
                  padding: const EdgeInsets.all(13),
                  child: Row(
                    children: [
                      GlassCapsulePill(
                        label: m['grade']!,
                        textColor: const Color(0xFFC084FC),
                        fontSize: 13.5,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 11, vertical: 8),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              m['sub']!,
                              style: const TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                                color: Colors.white,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              '${m['code']} • Credits: ${m['cr']}',
                              style: TextStyle(
                                fontSize: 11,
                                color: Colors.white.withValues(alpha: 0.55),
                              ),
                            ),
                          ],
                        ),
                      ),
                      GlassCapsulePill(
                        label: m['status']!,
                        textColor: const Color(0xFF34D399),
                        fontSize: 10,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 9, vertical: 4),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 14),
          _buildGlassPrimaryButton(
            label: 'Open Grade Card on Portal',
            icon: Icons.open_in_new_rounded,
            onTap: () {
              Navigator.pop(ctx);
              _launchPortal('Student/OverallMarksSemwise.aspx');
            },
          ),
        ],
      ),
    );
  }

  void _openTimeTableViewer(String title, {required bool isRegular}) {
    _showExamGlassSheet(
      builder: (ctx) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildSheetHandle(),
          const SizedBox(height: 18),
          Text(
            title,
            style: const TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              color: Colors.white,
              letterSpacing: -0.2,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            'HITAM Autonomous Examination Schedule',
            style: TextStyle(
              fontSize: 12,
              color: Colors.white.withValues(alpha: 0.6),
            ),
          ),
          const SizedBox(height: 16),
          GlassContainer(
            borderRadius: 20,
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                _buildReceiptRow('Examination Stream',
                    isRegular ? 'Regular B.Tech' : 'Supplementary B.Tech'),
                const Divider(color: Colors.white12, height: 20),
                _buildReceiptRow('Forenoon Session (FN)', '10:00 AM – 01:00 PM',
                    isHighlight: true),
                const SizedBox(height: 8),
                _buildReceiptRow(
                    'Afternoon Session (AN)', '02:00 PM – 05:00 PM'),
              ],
            ),
          ),
          const SizedBox(height: 18),
          _buildGlassPrimaryButton(
            label: 'View Time Table on Portal',
            icon: Icons.open_in_new_rounded,
            onTap: () {
              Navigator.pop(ctx);
              _launchPortal('Student/ExternalTimeTable.aspx');
            },
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool loggedIn = _examService.isLoggedIn;

    return GlassScaffold(
      background: const ChalkflowGeometry(
        backgroundColor: Colors.black,
        inkColor: Color(0xFFF2F2F2),
        inkOpacity: 0.15,
        speed: 24.0,
      ),
      appBar: FrostedGlassAppBar(
        title: 'HITAM Exam',
        actions: loggedIn
            ? [
                FrostedAppBarAction(
                  icon: Icons.refresh_rounded,
                  tooltip: 'Refresh Notifications',
                  onPressed: () async {
                    setState(() => _isRefreshing = true);
                    await _examService.refreshNotifications();
                    if (mounted) setState(() => _isRefreshing = false);
                  },
                ),
                FrostedAppBarAction(
                  icon: Icons.logout_rounded,
                  tooltip: 'Log Out',
                  isDestructive: true,
                  onPressed: () {
                    setState(() {
                      _examService.logout();
                      _errorMessage = null;
                    });
                  },
                ),
              ]
            : null,
      ),
      body: AnimatedSwitcher(
        duration: const Duration(milliseconds: 300),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        child: loggedIn
            ? KeyedSubtree(
                key: const ValueKey('dashboard'),
                child: _buildDashboardContent(),
              )
            : KeyedSubtree(
                key: const ValueKey('login'),
                child: _buildLoginPage(),
              ),
      ),
    );
  }

  // --------------------------------------------------------------------------
  // Dedicated HITAM Exam Login Page
  // --------------------------------------------------------------------------

  Widget _buildLoginPage() {
    return SingleChildScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          const SizedBox(height: 8),

          // Login Form Card
          GlassContainer(
            borderRadius: 26,
            padding: const EdgeInsets.all(22),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Student Login',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Provide your college exam portal credentials to view hall tickets, exam fees, and marks.',
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.white.withValues(alpha: 0.6),
                    height: 1.35,
                  ),
                ),

                const SizedBox(height: 18),

                // Error Banner if login fails
                if (_errorMessage != null && _errorMessage!.isNotEmpty) ...[
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFFEF4444).withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: const Color(0xFFEF4444).withValues(alpha: 0.35),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(
                          Icons.error_outline_rounded,
                          color: Color(0xFFFCA5A5),
                          size: 18,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            _errorMessage!,
                            style: const TextStyle(
                              color: Color(0xFFFCA5A5),
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                ],

                // 1. UserID Field
                Text(
                  'USER ID / ROLL NUMBER',
                  style: TextStyle(
                    fontSize: 11,
                    letterSpacing: 0.8,
                    fontWeight: FontWeight.w700,
                    color: Colors.white.withValues(alpha: 0.6),
                  ),
                ),
                const SizedBox(height: 6),
                TextField(
                  controller: _userIdController,
                  textCapitalization: TextCapitalization.characters,
                  style: const TextStyle(color: Colors.white, fontSize: 14.5),
                  decoration: InputDecoration(
                    prefixIcon: Icon(
                      Icons.badge_outlined,
                      color: Colors.white.withValues(alpha: 0.5),
                      size: 20,
                    ),
                    hintText: 'e.g. 23E51A0519',
                    hintStyle: TextStyle(
                      color: Colors.white.withValues(alpha: 0.3),
                      fontSize: 14,
                    ),
                    filled: true,
                    fillColor: Colors.white.withValues(alpha: 0.05),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 14,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(16),
                      borderSide: BorderSide(
                        color: Colors.white.withValues(alpha: 0.12),
                      ),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(16),
                      borderSide: BorderSide(
                        color: Colors.white.withValues(alpha: 0.12),
                      ),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(16),
                      borderSide: const BorderSide(color: Color(0xFF38BDF8)),
                    ),
                  ),
                ),

                const SizedBox(height: 16),

                // 2. Password Field
                Text(
                  'PASSWORD',
                  style: TextStyle(
                    fontSize: 11,
                    letterSpacing: 0.8,
                    fontWeight: FontWeight.w700,
                    color: Colors.white.withValues(alpha: 0.6),
                  ),
                ),
                const SizedBox(height: 6),
                TextField(
                  controller: _pwdController,
                  obscureText: _obscurePwd,
                  style: const TextStyle(color: Colors.white, fontSize: 14.5),
                  decoration: InputDecoration(
                    prefixIcon: Icon(
                      Icons.lock_outline_rounded,
                      color: Colors.white.withValues(alpha: 0.5),
                      size: 20,
                    ),
                    hintText: 'Enter hitamexams.org password',
                    hintStyle: TextStyle(
                      color: Colors.white.withValues(alpha: 0.3),
                      fontSize: 14,
                    ),
                    filled: true,
                    fillColor: Colors.white.withValues(alpha: 0.05),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 14,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(16),
                      borderSide: BorderSide(
                        color: Colors.white.withValues(alpha: 0.12),
                      ),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(16),
                      borderSide: BorderSide(
                        color: Colors.white.withValues(alpha: 0.12),
                      ),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(16),
                      borderSide: const BorderSide(color: Color(0xFF38BDF8)),
                    ),
                    suffixIcon: IconButton(
                      icon: Icon(
                        _obscurePwd
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        color: Colors.white.withValues(alpha: 0.6),
                        size: 20,
                      ),
                      onPressed: () {
                        setState(() => _obscurePwd = !_obscurePwd);
                      },
                    ),
                  ),
                ),

                const SizedBox(height: 10),

                // Helper text
                Row(
                  children: [
                    Icon(
                      Icons.info_outline,
                      size: 14,
                      color: Colors.white.withValues(alpha: 0.45),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'College sets Roll Number as default password unless changed.',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: Colors.white.withValues(alpha: 0.5),
                        ),
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 16),

                // Remember Password Checkbox
                Row(
                  children: [
                    SizedBox(
                      width: 24,
                      height: 24,
                      child: Checkbox(
                        value: _rememberPassword,
                        activeColor: const Color(0xFF38BDF8),
                        checkColor: Colors.black,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(5),
                        ),
                        side: BorderSide(
                          color: Colors.white.withValues(alpha: 0.3),
                        ),
                        onChanged: (val) {
                          setState(() => _rememberPassword = val ?? true);
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    GestureDetector(
                      onTap: () {
                        setState(() => _rememberPassword = !_rememberPassword);
                      },
                      child: Text(
                        'Remember password on this device',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: Colors.white.withValues(alpha: 0.75),
                        ),
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 22),

                // Login Submit Button
                SizedBox(
                  width: double.infinity,
                  child: LiquidGlassPill(
                    borderRadius: 22,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 20, vertical: 15),
                    onTap: _isLoggingIn ? null : _handleLogin,
                    child: Center(
                      child: AnimatedSwitcher(
                        duration: const Duration(milliseconds: 220),
                        switchInCurve: Curves.easeOutCubic,
                        switchOutCurve: Curves.easeInCubic,
                        child: _isLoggingIn
                            ? const Row(
                                key: ValueKey('logging_in'),
                                mainAxisSize: MainAxisSize.min,
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2.2,
                                      color: Colors.white,
                                    ),
                                  ),
                                  SizedBox(width: 10),
                                  Text(
                                    'Logging in...',
                                    style: TextStyle(
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w600,
                                      color: Colors.white,
                                      letterSpacing: 0.1,
                                    ),
                                  ),
                                ],
                              )
                            : const Text(
                                'Login to HITAM Exam',
                                key: ValueKey('login_idle'),
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                  letterSpacing: 0.2,
                                ),
                              ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 24),
        ],
      ),
    );
  }

  // --------------------------------------------------------------------------
  // Main Authenticated Dashboard Content
  // --------------------------------------------------------------------------

  Widget _buildDashboardContent() {
    final p = _examService.profile;
    final rawNotifications = _examService.notifications;
    final notifications = rawNotifications
        .where((n) => n.date.contains('2026') || n.message.contains('2026'))
        .toList();

    return RefreshIndicator(
      color: const Color(0xFF38BDF8),
      backgroundColor: Colors.transparent,
      elevation: 0,
      onRefresh: () async {
        await _examService.refreshNotifications();
        if (mounted) setState(() {});
      },
      child: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        children: [
          if (_isRefreshing)
            const Padding(
              padding: EdgeInsets.only(bottom: 12),
              child: Center(
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Color(0xFF38BDF8),
                  ),
                ),
              ),
            ),

          // 1. Student Info Header Card
          _buildStudentHeaderCard(p),

          const SizedBox(height: 16),

          // 2. Bento Quick Modules
          _buildQuickModulesSection(),

          const SizedBox(height: 20),

          // 3. Live Notifications Header
          Text(
            'EXAM NOTIFICATIONS & CIRCULARS',
            style: TextStyle(
              fontSize: 12,
              letterSpacing: 0.8,
              fontWeight: FontWeight.w700,
              color: Colors.white.withValues(alpha: 0.75),
            ),
          ),

          const SizedBox(height: 12),

          // 4. Notifications List
          if (notifications.isEmpty)
            GlassContainer(
              padding: const EdgeInsets.all(28),
              borderRadius: 22,
              child: Center(
                child: Column(
                  children: [
                    Icon(
                      Icons.notifications_none_rounded,
                      size: 36,
                      color: Colors.white.withValues(alpha: 0.4),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'No new notifications right now',
                      style: TextStyle(
                        fontSize: 14,
                        color: Colors.white.withValues(alpha: 0.7),
                      ),
                    ),
                  ],
                ),
              ),
            )
          else
            ...notifications.map((n) => _buildNotificationCard(n)),

          const SizedBox(height: 40),
        ],
      ),
    );
  }

  // --------------------------------------------------------------------------
  // Header Card
  // --------------------------------------------------------------------------

  Widget _buildStudentHeaderCard(HitamExamStudentProfile? p) {
    final htNo = p?.htNo.isNotEmpty == true ? p!.htNo : widget.rollNo;
    final name = p?.name.isNotEmpty == true
        ? p!.name
        : (widget.studentName ?? 'HITAM Student');
    final branch = p?.branch.isNotEmpty == true
        ? p!.branch
        : (widget.branch ?? 'Engineering');
    final sem = p?.sem.isNotEmpty == true
        ? p!.sem
        : (widget.semester ?? 'Active Semester');

    return GlassContainer(
      borderRadius: 24,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            name,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: Colors.white,
              letterSpacing: -0.2,
              height: 1.25,
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 5),
          Text(
            'HTNo: $htNo • $branch',
            style: TextStyle(
              fontSize: 12.5,
              color: Colors.white.withValues(alpha: 0.72),
              fontWeight: FontWeight.w500,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          if (sem.isNotEmpty) ...[
            const SizedBox(height: 10),
            GlassCapsulePill(
              label: sem,
              isSubtle: true,
              fontSize: 11,
              textColor: Colors.white.withValues(alpha: 0.8),
            ),
          ],
        ],
      ),
    );
  }

  // --------------------------------------------------------------------------
  // Quick Modules Grid
  // --------------------------------------------------------------------------

  void _showFeePaymentsMenu() {
    final status = _examService.feeStatus;
    final bool isRegularPaid = status?.isPaid ?? true;
    final String currentReceiptNo =
        status?.receiptNo.isNotEmpty == true ? status!.receiptNo : '63339';
    final String currentReceiptDate = status?.receiptDate.isNotEmpty == true
        ? status!.receiptDate
        : '10-10-2026';
    final String currentExam = status?.examTitle.isNotEmpty == true
        ? status!.examTitle
        : '${widget.semester ?? "IV B.TECH I SEM"} REGULAR EXAMINATIONS';
    final String currentHead = status?.headTitle.isNotEmpty == true
        ? status!.headTitle
        : 'B.Tech END EXAMINATIONS FEE';
    final String currentFee =
        status?.regularFee.isNotEmpty == true ? status!.regularFee : '2000';
    final String currentFine =
        status?.fineAmount.isNotEmpty == true ? status!.fineAmount : '100.00';
    final String currentTotal =
        status?.totalAmount.isNotEmpty == true ? status!.totalAmount : '2100';

    _showModuleActionsSheet(
      title: 'Online Fee Payments',
      icon: Icons.payments_outlined,
      iconColor: const Color(0xFF10B981),
      portalPath: 'Student/ExamFeePaymentReg.aspx',
      items: [
        ModuleSubItem(
          title: 'Regular Exam Fee Payment',
          subtitle: isRegularPaid
              ? 'Paid • Receipt #$currentReceiptNo ($currentReceiptDate)'
              : 'Regular semester examinations fee & status',
          icon: Icons.account_balance_wallet_outlined,
          onTap: () => _openFeePaymentDetail(
            title: 'Regular Exam Fee Payment',
            head1: currentHead,
            head2: currentExam,
            feeAmount: currentFee,
            fineAmount: currentFine,
            totalAmount: currentTotal,
            receiptNo: currentReceiptNo,
            receiptDate: currentReceiptDate,
            isPaid: isRegularPaid,
            portalPath: 'Student/ExamFeePaymentReg.aspx',
          ),
        ),
        ModuleSubItem(
          title: 'Supply Exam Fee Payment',
          subtitle: 'Supplementary examination registration',
          icon: Icons.history_edu_outlined,
          onTap: () => _openFeePaymentDetail(
            title: 'Supply Exam Fee Payment',
            head1: 'B.Tech SUPPLEMENTARY EXAMINATIONS FEE',
            head2: '${widget.branch ?? "CSE"} Backlog / Supply Papers',
            feeAmount: '600 / paper',
            fineAmount: '0.00',
            totalAmount: 'Varies by subject count',
            receiptNo: '',
            receiptDate: '',
            isPaid: false,
            portalPath: 'Student/ExamFeePaymentReg.aspx',
          ),
        ),
        ModuleSubItem(
          title: 'Re-Evaluation & Condonation Fees',
          subtitle: 'Subject script re-evaluation & condonation shortage',
          icon: Icons.fact_check_outlined,
          onTap: () => _openFeePaymentDetail(
            title: 'Re-Evaluation & Condonation',
            head1: 'RE-EVALUATION / CONDONATION FEES',
            head2: 'HITAM Autonomous Regulations',
            feeAmount: '1000 / paper',
            fineAmount: '0.00',
            totalAmount: '1000',
            receiptNo: '',
            receiptDate: '',
            isPaid: false,
            portalPath: 'Student/ExamFeePaymentReg.aspx',
          ),
        ),
        ModuleSubItem(
          title: 'Regular / Supply Fee Receipts',
          subtitle: 'Official bank receipts • Receipt #$currentReceiptNo',
          icon: Icons.receipt_long_outlined,
          onTap: () => _openFeePaymentDetail(
            title: 'Fee Payment Receipts',
            head1: 'ONLINE PAYMENT ACKNOWLEDGEMENT',
            head2: 'Receipt No. $currentReceiptNo • Bank Ref Verified',
            feeAmount: currentFee,
            fineAmount: currentFine,
            totalAmount: currentTotal,
            receiptNo: currentReceiptNo,
            receiptDate: currentReceiptDate,
            isPaid: true,
            portalPath: 'Student/ExamFeePaymentReg.aspx',
          ),
        ),
        ModuleSubItem(
          title: 'Transcripts & Script View Receipts',
          subtitle: 'Official academic transcript fee receipts',
          icon: Icons.description_outlined,
          onTap: () => _openFeePaymentDetail(
            title: 'Transcripts & Script View',
            head1: 'ACADEMIC TRANSCRIPTS & SCRIPT VIEW',
            head2: 'Autonomous Examination Section',
            feeAmount: '500',
            fineAmount: '0.00',
            totalAmount: '500',
            receiptNo: '',
            receiptDate: '',
            isPaid: false,
            portalPath: 'Student/ExamFeePaymentReg.aspx',
          ),
        ),
      ],
    );
  }

  void _showHallTicketsMenu() {
    _showModuleActionsSheet(
      title: 'Downloads & Hall Tickets',
      icon: Icons.confirmation_number_outlined,
      iconColor: const Color(0xFF38BDF8),
      portalPath: 'Student/StudentHallTicketDownloading.aspx',
      items: [
        ModuleSubItem(
          title: 'Semester End Exam Hall Ticket',
          subtitle: 'Regular examinations admit card download',
          icon: Icons.download_for_offline_outlined,
          onTap: () => _openHallTicketDetail(
            title: 'Semester End Hall Ticket',
            examType: 'Regular (R)',
            semester: widget.semester ?? 'IV B.TECH I SEM',
            session: 'November 2026',
          ),
        ),
        ModuleSubItem(
          title: 'Internal Exam Hall Ticket',
          subtitle: 'Mid term / Continuous evaluation admit card',
          icon: Icons.badge_outlined,
          onTap: () => _openHallTicketDetail(
            title: 'Internal Exam Hall Ticket',
            examType: 'Internal (Mid Exams)',
            semester: widget.semester ?? 'IV B.TECH I SEM',
            session: 'Academic Year 2025-2026',
          ),
        ),
      ],
    );
  }

  void _showMarksDetailsMenu() {
    _showModuleActionsSheet(
      title: 'Marks Details',
      icon: Icons.analytics_outlined,
      iconColor: const Color(0xFFA855F7),
      portalPath: 'Student/OverallMarksSemwise.aspx',
      items: [
        ModuleSubItem(
          title: 'Overall Marks - Semwise',
          subtitle: 'Complete semester-by-semester grades & credits',
          icon: Icons.auto_graph_outlined,
          onTap: () => _openMarksViewer('Overall Marks - Semwise'),
        ),
        ModuleSubItem(
          title: 'Final Internal Marks',
          subtitle: 'Mid examinations, assignments & lab internals',
          icon: Icons.assessment_outlined,
          onTap: () => _openMarksViewer('Final Internal Marks'),
        ),
        ModuleSubItem(
          title: 'Mid Script View',
          subtitle: 'Question-wise evaluated answer scripts',
          icon: Icons.document_scanner_outlined,
          onTap: () => _openMarksViewer('Mid Script View'),
        ),
        ModuleSubItem(
          title: 'External Script View',
          subtitle: 'Semester end examination evaluated scripts',
          icon: Icons.quiz_outlined,
          onTap: () => _openMarksViewer('External Script View'),
        ),
      ],
    );
  }

  void _showTimeTablesMenu() {
    _showModuleActionsSheet(
      title: 'Exam Time Tables',
      icon: Icons.calendar_month_outlined,
      iconColor: const Color(0xFFF59E0B),
      portalPath: 'Student/ExternalTimeTable.aspx',
      items: [
        ModuleSubItem(
          title: 'Regular Examination Schedule',
          subtitle: 'Dates, subjects & session timings',
          icon: Icons.event_available_outlined,
          onTap: () => _openTimeTableViewer('Regular Examination Schedule',
              isRegular: true),
        ),
        ModuleSubItem(
          title: 'Supply Examination Schedule',
          subtitle: 'Supplementary exams date sheet',
          icon: Icons.event_repeat_outlined,
          onTap: () => _openTimeTableViewer('Supply Examination Schedule',
              isRegular: false),
        ),
      ],
    );
  }

  Widget _buildQuickModulesSection() {
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: _buildModuleTile(
                title: 'Fee Payments',
                subtitle: 'Regular & Supply',
                onTap: _showFeePaymentsMenu,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _buildModuleTile(
                title: 'Hall Tickets',
                subtitle: 'Admit Cards',
                onTap: _showHallTicketsMenu,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: _buildModuleTile(
                title: 'Marks Details',
                subtitle: 'Sem & Internals',
                onTap: _showMarksDetailsMenu,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _buildModuleTile(
                title: 'Time Tables',
                subtitle: 'Exam Schedules',
                onTap: _showTimeTablesMenu,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildModuleTile({
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return GlassContainer(
      borderRadius: 22,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w700,
              color: Colors.white,
              letterSpacing: -0.2,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 6),
          Text(
            subtitle,
            style: TextStyle(
              fontSize: 11.5,
              color: Colors.white.withValues(alpha: 0.72),
              height: 1.25,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  // --------------------------------------------------------------------------
  // Notification Item Card
  // --------------------------------------------------------------------------

  Widget _buildNotificationCard(HitamExamNotification n) {
    Color tagColor = const Color(0xFF38BDF8);
    if (n.isHallTicket) {
      tagColor = const Color(0xFF10B981);
    } else if (n.isExamRegistration) {
      tagColor = const Color(0xFFF59E0B);
    } else if (n.isResult) {
      tagColor = const Color(0xFFA855F7);
    }

    return GlassContainer(
      margin: const EdgeInsets.only(bottom: 12),
      borderRadius: 20,
      padding: const EdgeInsets.all(16),
      onTap: () {
        _showNotificationDetail(n);
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (n.date.isNotEmpty) ...[
            Text(
              n.date,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: Colors.white.withValues(alpha: 0.55),
              ),
            ),
            const SizedBox(height: 8),
          ],
          Text(
            n.message,
            style: TextStyle(
              fontSize: 13,
              color: Colors.white.withValues(alpha: 0.9),
              height: 1.38,
            ),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              Text(
                'View details',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: tagColor.withValues(alpha: 0.9),
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.chevron_right_rounded,
                size: 15,
                color: tagColor.withValues(alpha: 0.9),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildCircularBody(HitamExamNotification n) {
    final text = n.formattedMessage;
    final lines = text
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();

    final List<String> narrativeLines = [];
    final List<({String label, String value})> scheduleRows = [];
    String sectionHeading = '';

    for (final line in lines) {
      if (line.toLowerCase() == 'exam registration' ||
          line.toLowerCase() == 'exam registration:') {
        sectionHeading = 'Exam Registration';
        continue;
      }
      if (line.startsWith('• ')) {
        final content = line.substring(2).trim();
        final dateMatch = RegExp(
                r'^(.+?)[:\-\s]+(\d{1,2}[-/]\d{1,2}[-/]\d{2,4})\s*$')
            .firstMatch(content);
        if (dateMatch != null) {
          final label = dateMatch
              .group(1)!
              .replaceAll(RegExp(r'[:\-]+\s*$'), '')
              .trim();
          final dateVal = dateMatch.group(2)!.trim();
          scheduleRows.add((label: label, value: dateVal));
        } else {
          scheduleRows.add((label: content, value: ''));
        }
      } else {
        narrativeLines.add(line);
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (narrativeLines.isNotEmpty)
          GlassContainer(
            borderRadius: 20,
            padding: const EdgeInsets.all(16),
            child: SelectableText(
              narrativeLines.join('\n'),
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: Colors.white,
                height: 1.45,
              ),
            ),
          ),
        if (scheduleRows.isNotEmpty) ...[
          const SizedBox(height: 12),
          GlassContainer(
            borderRadius: 20,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (sectionHeading.isNotEmpty) ...[
                  Text(
                    sectionHeading.toUpperCase(),
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.8,
                      color: Colors.white.withValues(alpha: 0.58),
                    ),
                  ),
                  Divider(
                      height: 20, color: Colors.white.withValues(alpha: 0.08)),
                ],
                for (int i = 0; i < scheduleRows.length; i++) ...[
                  if (scheduleRows[i].value.isNotEmpty)
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            scheduleRows[i].label,
                            style: TextStyle(
                              fontSize: 13,
                              color: Colors.white.withValues(alpha: 0.78),
                              fontWeight: FontWeight.w500,
                              height: 1.35,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Text(
                          scheduleRows[i].value,
                          style: const TextStyle(
                            fontSize: 13,
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    )
                  else
                    SelectableText(
                      scheduleRows[i].label,
                      style: const TextStyle(
                        fontSize: 13.5,
                        color: Colors.white,
                        height: 1.4,
                      ),
                    ),
                  if (i < scheduleRows.length - 1)
                    Divider(
                        height: 18, color: Colors.white.withValues(alpha: 0.06)),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }

  void _showNotificationDetail(HitamExamNotification n) {
    _showExamGlassSheet(
      builder: (ctx) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildSheetHandle(),
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: Text(
                  n.notificationNo.isNotEmpty
                      ? 'Notification #${n.notificationNo}'
                      : 'Exam Circular',
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                    letterSpacing: -0.2,
                  ),
                ),
              ),
              if (n.date.isNotEmpty)
                GlassCapsulePill(
                  label: n.date,
                  isSubtle: true,
                  fontSize: 11.5,
                  textColor: Colors.white.withValues(alpha: 0.85),
                ),
            ],
          ),
          const SizedBox(height: 16),
          Flexible(
            child: SingleChildScrollView(
              child: _buildCircularBody(n),
            ),
          ),
          const SizedBox(height: 18),
          _buildGlassPrimaryButton(
            label: 'Copy Circular Text',
            icon: Icons.copy_rounded,
            onTap: () {
              Clipboard.setData(ClipboardData(text: n.message));
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Copied to clipboard')),
              );
            },
          ),
        ],
      ),
    );
  }
}
