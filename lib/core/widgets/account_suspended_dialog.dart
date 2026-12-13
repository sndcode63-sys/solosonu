import 'package:flutter/material.dart';
import 'package:solo_app/core/network/ban_guard.dart';
import 'package:solo_app/core/storage/token_storage.dart';
import 'package:solo_app/home/contact_us_page.dart';
import 'package:solo_app/loginWithNumber/login_page.dart';

/// Standard "Account Suspended" modal matching the Figma design spec (P02 & P06).
/// Used everywhere a banned/suspended account state is detected.
class AccountSuspendedDialog extends StatelessWidget {
  final bool hasAppealed;
  final NavigatorState? rootNavigator;

  const AccountSuspendedDialog({
    super.key,
    required this.hasAppealed,
    this.rootNavigator,
  });

  static Future<void> show(
    BuildContext context, {
    bool appealSubmittedFromServer = false,
    NavigatorState? rootNavigator,
  }) async {
    final localAppealed = await TokenStorage.getSuspendedAppealSubmitted();
    final hasAppealed = appealSubmittedFromServer || localAppealed;
    if (!context.mounted) return;

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: 0.45),
      builder: (_) => AccountSuspendedDialog(
        hasAppealed: hasAppealed,
        rootNavigator: rootNavigator,
      ),
    );
  }

  Future<void> _handleSignOut(BuildContext dialogContext) async {
    final nav = rootNavigator ?? Navigator.maybeOf(dialogContext, rootNavigator: true);
    BanGuard.beginSignOut();
    Navigator.of(dialogContext).pop();
    await TokenStorage.clear();

    nav?.pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const LoginPage()),
      (route) => false,
    );
  }

  void _handleSupport(BuildContext dialogContext) {
    final nav = rootNavigator ?? Navigator.maybeOf(dialogContext, rootNavigator: true);
    nav?.push(
      MaterialPageRoute(
        builder: (_) => const ContactUsPage(fromSuspendedModal: true),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Dialog(
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(28),
        ),
        insetPadding: const EdgeInsets.symmetric(horizontal: 20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 26, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    _WarningTriangleIcon(size: 38),
                    SizedBox(width: 12),
                    Text(
                      "Account\nSuspended",
                      textAlign: TextAlign.left,
                      style: TextStyle(
                        fontFamily: 'Inter',
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF002C3E),
                        height: 1.15,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                Text(
                  hasAppealed
                      ? "Your support request\nhas been submitted."
                      : "Contact support if you\nbelieve this is a mistake",
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontFamily: 'Inter',
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF002C3E),
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 24),
                Row(
                  children: [
                    Expanded(
                      child: SizedBox(
                        height: 44,
                        child: ElevatedButton(
                          onPressed: () => _handleSignOut(context),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF8A99A6),
                            foregroundColor: Colors.white,
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(50),
                            ),
                            padding: EdgeInsets.zero,
                          ),
                          child: const Text(
                            "Sign Out",
                            style: TextStyle(
                              fontFamily: 'Inter',
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: SizedBox(
                        height: 44,
                        child: ElevatedButton(
                          onPressed: () => _handleSupport(context),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF002C3E),
                            foregroundColor: Colors.white,
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(50),
                            ),
                            padding: EdgeInsets.zero,
                          ),
                          child: const Text(
                            "Support",
                            style: TextStyle(
                              fontFamily: 'Inter',
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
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
    );
  }
}

class _WarningTriangleIcon extends StatelessWidget {
  final double size;

  const _WarningTriangleIcon({this.size = 38});

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size(size, size),
      painter: _WarningTrianglePainter(),
    );
  }
}

class _WarningTrianglePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    // Rounded amber warning triangle
    final path = Path();
    final top = Offset(w * 0.5, h * 0.08);
    final bottomRight = Offset(w * 0.94, h * 0.88);
    final bottomLeft = Offset(w * 0.06, h * 0.88);
    const r = 4.0;

    path.moveTo(top.dx - r * 0.6, top.dy + r);
    path.quadraticBezierTo(top.dx, top.dy - r * 0.4, top.dx + r * 0.6, top.dy + r);
    path.lineTo(bottomRight.dx - r * 0.6, bottomRight.dy - r);
    path.quadraticBezierTo(bottomRight.dx + r * 0.3, bottomRight.dy + r * 0.3, bottomRight.dx - r, bottomRight.dy);
    path.lineTo(bottomLeft.dx + r, bottomLeft.dy);
    path.quadraticBezierTo(bottomLeft.dx - r * 0.3, bottomLeft.dy + r * 0.3, bottomLeft.dx + r * 0.6, bottomLeft.dy - r);
    path.close();

    final trianglePaint = Paint()
      ..color = const Color(0xFFFFC13B)
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    canvas.drawPath(path, trianglePaint);

    // Exclamation mark bar
    final markPaint = Paint()
      ..color = const Color(0xFF002C3E)
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    final barRect = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: Offset(w * 0.5, h * 0.50),
        width: w * 0.11,
        height: h * 0.28,
      ),
      Radius.circular(w * 0.055),
    );
    canvas.drawRRect(barRect, markPaint);

    // Exclamation mark dot
    canvas.drawCircle(
      Offset(w * 0.5, h * 0.74),
      w * 0.062,
      markPaint,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
