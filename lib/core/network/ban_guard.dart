import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:solo_app/core/storage/token_storage.dart';
import 'package:solo_app/core/widgets/account_suspended_dialog.dart';
import 'package:solo_app/home/checkin/notification_service.dart' show navigatorKey;
import 'package:solo_app/loginWithNumber/login_page.dart';

/// Exception thrown by login/auth APIs when the backend indicates the account
/// is banned or suspended.
class AccountSuspendedException implements Exception {
  final bool appealSubmitted;
  final String message;

  AccountSuspendedException({
    this.appealSubmitted = false,
    this.message = 'Account Suspended',
  });

  @override
  String toString() => message;
}

/// ================= BAN GUARD =================
/// Central place that detects "this account has been banned/suspended by
/// admin" from any API response and presents the Account Suspended modal.
class BanGuard {
  static bool _isHandling = false;
  static DateTime? _signOutIgnoreUntil;

  static bool get isSuspendedActive => _isHandling;

  /// Call right before intentional Sign Out so any in-flight API responses
  /// returning 401/403 after token clear do NOT trigger the banned popup.
  static void beginSignOut() {
    _signOutIgnoreUntil = DateTime.now().add(const Duration(seconds: 5));
    _isHandling = false;
  }

  /// Call when a user successfully signs in.
  static void resetSignOut() {
    _signOutIgnoreUntil = null;
    _isHandling = false;
  }

  /// Call this right after getting an http.Response back from any
  /// authenticated call. Returns true if the account was found to be
  /// banned/suspended and the Account Suspended flow was triggered.
  static bool checkAndHandle(http.Response response) {
    if (_signOutIgnoreUntil != null &&
        DateTime.now().isBefore(_signOutIgnoreUntil!)) {
      return false;
    }

    if (!isBannedResponse(response)) return false;

    debugPrint(
      "[BAN_GUARD] Banned/suspended account detected -> showing Account Suspended modal. "
      "status=${response.statusCode} body=${response.body}",
    );

    final appealFromServer = extractAppealSubmitted(response);
    _handleSuspended(appealFromServer: appealFromServer);
    return true;
  }

  static bool isBannedResponse(http.Response response) {
    if (response.statusCode == 403) return true;
    if (response.body.isEmpty) return false;

    try {
      final decoded = jsonDecode(response.body);
      if (decoded is! Map) return false;
      return isBannedMap(decoded);
    } catch (_) {
      return false;
    }
  }

  static bool isBannedMap(Map decoded) {
    final user = decoded['user'];
    final userMap = user is Map ? user : null;

    if (decoded['banned'] == true ||
        decoded['isBanned'] == true ||
        decoded['blocked'] == true ||
        decoded['suspended'] == true ||
        userMap?['banned'] == true ||
        userMap?['isBanned'] == true ||
        userMap?['blocked'] == true ||
        userMap?['suspended'] == true) {
      return true;
    }

    final status =
        (decoded['status'] ?? userMap?['status'])?.toString().toLowerCase();
    if (status == 'banned' || status == 'blocked' || status == 'suspended') {
      return true;
    }

    final msg =
        (decoded['message'] ?? decoded['error'] ?? '').toString().toLowerCase();
    if (msg.contains('banned') ||
        msg.contains('blocked') ||
        msg.contains('suspended')) {
      return true;
    }

    return false;
  }

  static bool extractAppealSubmitted(http.Response response) {
    if (response.body.isEmpty) return false;
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is! Map) return false;
      final user = decoded['user'];
      final userMap = user is Map ? user : null;
      return decoded['appealSubmitted'] == true ||
          decoded['supportSubmitted'] == true ||
          decoded['hasAppealed'] == true ||
          userMap?['appealSubmitted'] == true ||
          userMap?['supportSubmitted'] == true;
    } catch (_) {
      return false;
    }
  }

  static Future<void> _handleSuspended({bool appealFromServer = false}) async {
    if (_isHandling) return;
    _isHandling = true;

    try {
      // If there is no active token (already signed out), do not show modal.
      final token = await TokenStorage.getToken();
      if (token == null || token.isEmpty) {
        _isHandling = false;
        return;
      }

      if (_signOutIgnoreUntil != null &&
          DateTime.now().isBefore(_signOutIgnoreUntil!)) {
        _isHandling = false;
        return;
      }

      final ctx = navigatorKey.currentState?.overlay?.context;
      if (ctx == null || !ctx.mounted) {
        await TokenStorage.clear();
        navigatorKey.currentState?.pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => const LoginPage()),
          (route) => false,
        );
        return;
      }

      await AccountSuspendedDialog.show(
        ctx,
        appealSubmittedFromServer: appealFromServer,
        rootNavigator: navigatorKey.currentState,
      );
    } finally {
      _isHandling = false;
    }
  }
}
