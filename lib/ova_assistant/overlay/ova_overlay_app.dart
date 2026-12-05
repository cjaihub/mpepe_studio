import 'dart:async';
import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart' hide FirebaseService;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../auth/security/login_security.dart';
import '../../backend/firebase_service.dart';
import '../../firebase_options.dart';
import '../../shared/theme/app_theme.dart';
import '../../shared/theme/theme_provider.dart';
import '../services/ova_native_service.dart';
import '../one/ova_parts.dart' show OvaMode;
import '../one/ova_screen.dart';
import 'ova_screen_translate_overlay.dart';

/// Runs Ova over other apps, the home screen and the lock screen (Android
/// `OvaAssistActivity`, Dart entrypoint `ovaOverlayMain` in `main.dart`). It
/// shows the same full-screen Ova view as the app; links hand off to the app.
Future<void> runOvaOverlayApp() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await dotenv.load(fileName: '.env');
  } catch (e) {
    debugPrint('[OvaOverlay] dotenv notice: $e');
  }
  try {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
    }
  } catch (e) {
    debugPrint('[OvaOverlay] Firebase notice: $e');
  }
  FirebaseService.activateAppCheck().catchError((e) => debugPrint('[OvaOverlay] App Check notice: $e'));
  debugPrint('[OvaOverlay] runApp');
  runApp(const ProviderScope(child: OvaOverlayApp()));
}

class OvaOverlayApp extends ConsumerStatefulWidget {
  const OvaOverlayApp({super.key});

  @override
  ConsumerState<OvaOverlayApp> createState() => _OvaOverlayAppState();
}

class _OvaOverlayAppState extends ConsumerState<OvaOverlayApp> {
  static const _channel = MethodChannel('com.oneova.app/ova_overlay');
  final OvaNativeService _native = OvaNativeService();

  bool _unlocked = false;
  bool _voiceMode = false;
  String _assistAction = 'default';
  String? _initialPrompt;
  Uint8List? _regionContextBytes;

  // Holla / Gemini Screen Translate + Highlight layer state
  OvaScreenMode? _screenMode;
  Uint8List? _snapshotBytes;
  List<OvaScreenBlock> _screenBlocks = const [];

  /// Bumped on every open so each one starts a fresh panel.
  int _session = 0;

  late final Future<bool> _signedIn = _checkAccount();

  @override
  void initState() {
    super.initState();
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onShow') {
        _apply(call.arguments, newSession: true);
      } else if (call.method == 'onSnapshotUpdated') {
        _applySnapshotMap(call.arguments);
      }
    });
    _channel
        .invokeMethod<Map>('getLaunchState')
        .then((s) => _apply(s, newSession: false))
        .catchError((Object e) => debugPrint('[OvaOverlay] launch state: $e'));
  }

  void _apply(Object? state, {required bool newSession}) {
    debugPrint('[OvaOverlay] state $state');
    if (state is! Map || !mounted) return;
    final action = (state['action'] ?? 'default').toString();
    setState(() {
      _unlocked = state['unlocked'] == true;
      _voiceMode = state['voiceMode'] == true;
      _assistAction = action;
      _initialPrompt = null;
      _regionContextBytes = null;
      _screenMode = switch (action) {
        'translate_screen' => OvaScreenMode.translate,
        'highlight' => OvaScreenMode.highlight,
        _ => null,
      };
      if (newSession) _session++;
    });
    if (_unlocked) {
      unawaited(_loadLatestSnapshot());
    }
  }

  Future<void> _loadLatestSnapshot() async {
    final map = await _native.getAssistSnapshot();
    if (!mounted) return;
    _applySnapshotMap(map);
  }

  void _applySnapshotMap(Object? raw) {
    if (raw is! Map || !mounted) return;
    final b64 = (raw['imageBase64'] ?? '').toString();
    Uint8List? bytes;
    if (b64.isNotEmpty) {
      try {
        bytes = base64Decode(b64);
      } catch (_) {}
    }
    final rawBlocks = raw['blocks'] is List ? (raw['blocks'] as List) : const [];
    final blocks = <OvaScreenBlock>[];
    for (int i = 0; i < rawBlocks.length; i++) {
      final item = rawBlocks[i];
      if (item is Map) {
        final blk = OvaScreenBlock.fromMap(item, i);
        if (blk.text.isNotEmpty) blocks.add(blk);
      }
    }
    setState(() {
      if (bytes != null) _snapshotBytes = bytes;
      if (blocks.isNotEmpty || _screenBlocks.isEmpty) _screenBlocks = blocks;
    });
  }

  Future<void> _enterScreenMode(OvaScreenMode mode) async {
    HapticFeedback.lightImpact();
    setState(() => _screenMode = mode);
    if (_snapshotBytes == null && _screenBlocks.isEmpty) {
      final fresh = await _native.captureAssistSnapshot();
      _applySnapshotMap(fresh);
    }
  }

  /// Ova only runs for an account that passed the two-check sign-in on this
  /// device, same rule as inside the app.
  Future<bool> _checkAccount() async {
    try {
      final user = await FirebaseAuth.instance.authStateChanges().first;
      if (user == null) return false;
      await LoginSecurity.instance.restore();
      return LoginSecurity.instance.isVerified(user);
    } catch (e) {
      debugPrint('[OvaOverlay] account check: $e');
      return false;
    }
  }

  void _close() {
    HapticFeedback.lightImpact();
    _channel.invokeMethod('close');
  }

  void _openFullApp([String? route]) {
    HapticFeedback.selectionClick();
    _channel.invokeMethod('openFullApp', {'route': route});
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Oneova',
      debugShowCheckedModeBanner: false,
      color: Colors.transparent,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: ref.watch(themeProvider),
      home: Builder(builder: _buildOverlay),
    );
  }

  Widget _buildOverlay(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      // The Ova view pads itself for the keyboard.
      resizeToAvoidBottomInset: false,
      body: !_unlocked
          // Locked: nothing is shown until the user unlocks.
          ? const SizedBox.expand()
          : _screenMode != null
              ? OvaScreenTranslateHighlightLayer(
                  screenshotBytes: _snapshotBytes,
                  initialBlocks: _screenBlocks,
                  initialMode: _screenMode!,
                  onClose: () => setState(() => _screenMode = null),
                  onAskOva: (prompt, bytes) {
                    setState(() {
                      _screenMode = null;
                      _initialPrompt = prompt;
                      _regionContextBytes = bytes;
                      _session++;
                    });
                  },
                )
              : FutureBuilder<bool>(
                  future: _signedIn,
                  builder: (context, snap) {
                    if (!snap.hasData) {
                      return const Center(
                        child: SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.brandBlue),
                        ),
                      );
                    }
                    if (snap.data != true) {
                      return Stack(children: [
                        Positioned.fill(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: _close,
                            child: ColoredBox(color: AppColors.brandBlack.withValues(alpha: 0.14)),
                          ),
                        ),
                        Align(
                          alignment: Alignment.bottomCenter,
                          child: _SignInCard(onOpen: () => _openFullApp(), onClose: _close),
                        ),
                      ]);
                    }
                    // The same full-screen Ova as inside the app.
                    return OvaView(
                      key: ValueKey('${_session}_$_assistAction'),
                      launch: OvaLaunch(
                        initialPrompt: _initialPrompt,
                        sendInitialPrompt: _initialPrompt != null,
                        screenBytes: _regionContextBytes ?? _snapshotBytes,
                        screenLabel: _regionContextBytes != null ? 'Circled area' : (_snapshotBytes != null ? 'Your screen' : null),
                        mode: _voiceMode ? OvaMode.voice : OvaMode.chat,
                      ),
                      onClose: _close,
                      onOpenRoute: _openFullApp,
                      onTranslateScreen: () => unawaited(_enterScreenMode(OvaScreenMode.translate)),
                      onCircleToAsk: () => unawaited(_enterScreenMode(OvaScreenMode.highlight)),
                    );
                  },
                ),
    );
  }
}

/// Shown when no verified Oneova account is signed in on this device.
class _SignInCard extends StatelessWidget {
  final VoidCallback onOpen;
  final VoidCallback onClose;
  const _SignInCard({required this.onOpen, required this.onClose});

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Container(
        margin: const EdgeInsets.all(14),
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        decoration: BoxDecoration(
          color: context.surface,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(color: context.border, width: 1),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.lock_person_rounded, size: 18, color: AppColors.brandBlue),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Sign in to use Ova',
                    style: GoogleFonts.inter(fontSize: 15, fontWeight: FontWeight.w700, color: context.textPrimary),
                  ),
                ),
                IconButton(
                  tooltip: 'Close',
                  onPressed: onClose,
                  icon: Icon(Icons.close_rounded, size: 18, color: context.textSecondary),
                ),
              ],
            ),
            Text(
              'Ova works over other apps once you have signed in to Oneova on this phone.',
              style: GoogleFonts.inter(fontSize: 12.5, height: 1.35, color: context.textSecondary),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              height: 40,
              child: FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.brandBlue,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
                ),
                onPressed: onOpen,
                child: Text(
                  'Open Oneova',
                  style: GoogleFonts.inter(fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.brandWhite),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
