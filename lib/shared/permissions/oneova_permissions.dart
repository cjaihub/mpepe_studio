import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_callkit_incoming/flutter_callkit_incoming.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../theme/app_theme.dart';

/// The phone permissions Oneova uses, with the plain reason shown before Android asks.
enum AppPermission {
  notifications(
    'Notifications',
    Icons.notifications_rounded,
    'So Oneova can tell you about messages, calls, orders and payments.',
  ),
  fullScreenCalls(
    'Full-screen calls',
    Icons.ring_volume_rounded,
    'So an incoming call fills the screen and rings, even when the phone is locked.',
  ),
  microphone(
    'Microphone',
    Icons.mic_rounded,
    'For voice messages, calls, going live, voice typing and talking to Ova.',
  ),
  camera(
    'Camera',
    Icons.photo_camera_rounded,
    'For photos, reels, video calls, going live and scanning QR codes.',
  ),
  photos(
    'Photos and videos',
    Icons.photo_library_rounded,
    'So you can pick photos and clips for posts, stories and Studio.',
  ),
  location(
    'Location',
    Icons.location_on_rounded,
    'For maps, nearby shops, sharing your live location in chat and showing payout options for your country.',
  ),
  contacts(
    'Contacts',
    Icons.contacts_rounded,
    'So Ova can find the person you name. Only that contact is sent to the AI; your list is never uploaded.',
  ),
  bluetooth(
    'Nearby devices',
    Icons.bluetooth_audio_rounded,
    'So calls can use your Bluetooth headset or car.',
  );

  final String title;
  final IconData icon;
  final String why;
  const AppPermission(this.title, this.icon, this.why);

  Permission? get _handler => switch (this) {
        AppPermission.notifications => Permission.notification,
        AppPermission.fullScreenCalls => null,
        AppPermission.microphone => Permission.microphone,
        AppPermission.camera => Permission.camera,
        AppPermission.photos => Permission.photos,
        AppPermission.location => Permission.locationWhenInUse,
        AppPermission.contacts => Permission.contacts,
        AppPermission.bluetooth => Permission.bluetoothConnect,
      };
}

/// Where a permission stands for the signed-in person on this phone.
enum PermissionStanding {
  /// Allowed (or allowed for some photos only).
  allowed,

  /// Oneova has never asked this person on this phone.
  notAsked,

  /// Asked before and refused; Android can still ask again.
  refused,

  /// Turned off in a way only Android Settings can change.
  blocked,

  /// Not used on this phone (older Android, web, desktop).
  notNeeded;

  String get label => switch (this) {
        PermissionStanding.allowed => 'Allowed',
        PermissionStanding.notAsked => 'Not asked yet',
        PermissionStanding.refused => 'Not allowed',
        PermissionStanding.blocked => 'Turned off',
        PermissionStanding.notNeeded => 'Not needed',
      };
}

/// One place for every permission request in Oneova.
///
/// It remembers, for each signed-in person on this phone, which permissions
/// were already asked and what they answered, so:
/// * things Oneova asks for by itself (notifications, full-screen calls) are
///   asked once per person, never again on every launch;
/// * things the person taps for (mic, camera…) explain once, then ask Android;
///   when Android won't ask any more, they offer Settings instead;
/// * Settings → App permissions can show exactly what is allowed and what is not.
class OneovaPermissions {
  OneovaPermissions._();
  static final OneovaPermissions instance = OneovaPermissions._();

  static const _prefix = 'oneova_perm_v1';
  static bool get _onDevice => !kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS);

  String get _uid => FirebaseAuth.instance.currentUser?.uid ?? 'guest';
  String _key(String name) => '$_prefix.$_uid.$name';

  Future<Map<String, dynamic>?> _memory(String name) async {
    final raw = (await SharedPreferences.getInstance()).getString(_key(name));
    if (raw == null) return null;
    try {
      return jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  Future<void> _remember(String name, String answer, {bool explained = false}) async {
    final prefs = await SharedPreferences.getInstance();
    final old = await _memory(name);
    await prefs.setString(
      _key(name),
      jsonEncode({
        'answer': answer,
        'askedAt': DateTime.now().millisecondsSinceEpoch,
        'explained': explained || (old?['explained'] == true),
      }),
    );
  }

  // ── Reading ─────────────────────────────────────────────────────────────

  Future<PermissionStanding> standing(AppPermission p) async {
    if (!_onDevice) return PermissionStanding.notNeeded;
    if (p == AppPermission.fullScreenCalls) {
      if (defaultTargetPlatform != TargetPlatform.android) return PermissionStanding.notNeeded;
      try {
        if (await FlutterCallkitIncoming.canUseFullScreenIntent()) return PermissionStanding.allowed;
      } catch (_) {
        return PermissionStanding.notNeeded;
      }
      return (await _memory(p.name)) == null ? PermissionStanding.notAsked : PermissionStanding.blocked;
    }
    final perm = p._handler!;
    final s = await perm.status;
    return _fromStatus(s, await _memory(p.name));
  }

  Future<PermissionStanding> _rawStanding(Permission perm, String key) async {
    if (!_onDevice) return PermissionStanding.notNeeded;
    return _fromStatus(await perm.status, await _memory(key));
  }

  PermissionStanding _fromStatus(PermissionStatus s, Map<String, dynamic>? memory) {
    if (s.isGranted || s.isLimited || s.isProvisional) return PermissionStanding.allowed;
    if (s.isPermanentlyDenied || s.isRestricted) return PermissionStanding.blocked;
    return memory == null ? PermissionStanding.notAsked : PermissionStanding.refused;
  }

  Future<Map<AppPermission, PermissionStanding>> all() async => {
        for (final p in AppPermission.values) p: await standing(p),
      };

  // ── Asking because the person tapped something ─────────────────────────

  /// Use when the person starts something that needs [p] (record a voice note,
  /// open the camera…). Explains the first time, asks Android, and when Android
  /// can't ask any more offers to open Settings. Returns true when allowed.
  Future<bool> ensure(BuildContext? context, AppPermission p, {String? why}) {
    if (p == AppPermission.fullScreenCalls) return _ensureFullScreen(context, userAsked: true);
    return ensureRaw(context, p._handler!, key: p.name, title: 'Allow ${p.title.toLowerCase()}', why: why ?? p.why);
  }

  /// Same as [ensure] for a permission not in [AppPermission].
  Future<bool> ensureRaw(
    BuildContext? context,
    Permission permission, {
    required String key,
    required String title,
    required String why,
  }) async {
    if (!_onDevice) return true;
    final standingNow = await _rawStanding(permission, key);
    if (standingNow == PermissionStanding.allowed) return true;

    if (standingNow == PermissionStanding.blocked) {
      if (context == null || !context.mounted) return false;
      final open = await _explain(context,
          title: title, why: '$why\n\nIt is turned off for Oneova. You can turn it on in Settings.', cta: 'Open Settings');
      if (open == true) await openAppSettings();
      return (await permission.status).isGranted;
    }

    // Explain only the first time; after that, go straight to Android's question.
    final memory = await _memory(key);
    if (memory?['explained'] != true && context != null && context.mounted) {
      final go = await _explain(context, title: title, why: why, cta: 'Continue');
      await _remember(key, go == true ? 'explained' : 'later', explained: true);
      if (go != true) return false;
    }
    final s = await permission.request();
    await _remember(key, _answerOf(s), explained: true);
    return s.isGranted || s.isLimited || s.isProvisional;
  }

  /// Asks Android for [p] right away (the screen shows its own message) and
  /// remembers the answer for this person. Returns Android's answer.
  Future<PermissionStatus> request(AppPermission p) async {
    final perm = p._handler;
    if (perm == null) return PermissionStatus.granted;
    final s = await perm.request();
    await _remember(p.name, _answerOf(s), explained: true);
    return s;
  }

  // ── Asking by itself (startup) ─────────────────────────────────────────

  /// Whether Oneova may ask for [p] without the person tapping anything:
  /// only when it is not allowed yet and was never asked for this person here.
  Future<bool> mayAutoAsk(AppPermission p) async {
    if (!_onDevice) return false;
    if (await standing(p) != PermissionStanding.notAsked) return false;
    return true;
  }

  /// Asks for notifications once per person through Firebase Messaging and
  /// returns the current settings. Later launches only read the answer.
  Future<NotificationSettings> notificationsOnce(FirebaseMessaging messaging) async {
    final current = await messaging.getNotificationSettings();
    final ok = current.authorizationStatus == AuthorizationStatus.authorized ||
        current.authorizationStatus == AuthorizationStatus.provisional;
    if (ok || !await mayAutoAsk(AppPermission.notifications)) return current;
    final asked = await messaging.requestPermission(alert: true, badge: true, sound: true);
    final granted = asked.authorizationStatus == AuthorizationStatus.authorized ||
        asked.authorizationStatus == AuthorizationStatus.provisional;
    await _remember(AppPermission.notifications.name, granted ? 'granted' : 'denied', explained: true);
    return asked;
  }

  /// Full-screen incoming calls (Android 14+). Android only allows this from its
  /// Settings page, so Oneova explains first and goes there at most once on its
  /// own. After that only Settings → App permissions offers it again.
  Future<void> fullScreenCallsOnce(BuildContext? context) async {
    if (!await mayAutoAsk(AppPermission.fullScreenCalls)) return;
    if (context == null || !context.mounted) return; // never open Settings without explaining
    await _ensureFullScreen(context, userAsked: false);
  }

  Future<bool> _ensureFullScreen(BuildContext? context, {required bool userAsked}) async {
    if (!_onDevice || defaultTargetPlatform != TargetPlatform.android) return true;
    try {
      if (await FlutterCallkitIncoming.canUseFullScreenIntent()) return true;
    } catch (_) {
      return true;
    }
    if (context == null || !context.mounted) return false;
    final p = AppPermission.fullScreenCalls;
    final go = await _explain(context,
        title: 'Ring full screen for calls?',
        why: '${p.why}\n\nAndroid opens a page next: turn on "Allow full screen notifications" for Oneova.',
        cta: 'Open Settings');
    await _remember(p.name, go == true ? 'opened_settings' : 'later', explained: true);
    if (go != true) return false;
    await FlutterCallkitIncoming.requestFullIntentPermission();
    return FlutterCallkitIncoming.canUseFullScreenIntent();
  }

  /// Opens the right place to change [p]: Android's question when it can still
  /// ask, otherwise Oneova's page in Android Settings.
  Future<void> change(BuildContext context, AppPermission p) async {
    final s = await standing(p);
    if (!context.mounted) return;
    if (s == PermissionStanding.allowed || s == PermissionStanding.blocked) {
      if (p == AppPermission.fullScreenCalls) {
        await FlutterCallkitIncoming.requestFullIntentPermission();
      } else {
        await openAppSettings();
      }
      return;
    }
    await ensure(context, p);
  }

  String _answerOf(PermissionStatus s) {
    if (s.isGranted || s.isLimited || s.isProvisional) return 'granted';
    if (s.isPermanentlyDenied) return 'blocked';
    return 'denied';
  }

  static Future<bool?> _explain(
    BuildContext context, {
    required String title,
    required String why,
    required String cta,
  }) {
    HapticFeedback.lightImpact();
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ctx.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.xl),
          side: BorderSide(color: ctx.border, width: 1),
        ),
        titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 4),
        contentPadding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
        title: Row(
          children: [
            const Icon(Icons.lock_open_rounded, size: 18, color: AppColors.brandBlue),
            const SizedBox(width: 8),
            Expanded(
              child: Text(title,
                  style: GoogleFonts.inter(fontSize: 15, fontWeight: FontWeight.w700, color: ctx.textPrimary)),
            ),
          ],
        ),
        content: Text(why, style: GoogleFonts.inter(fontSize: 12.5, height: 1.4, color: ctx.textSecondary)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('Not now', style: GoogleFonts.inter(fontSize: 13, color: ctx.textSecondary)),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.brandBlue,
              minimumSize: const Size(0, 38),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(cta, style: GoogleFonts.inter(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.brandWhite)),
          ),
        ],
      ),
    );
  }
}
