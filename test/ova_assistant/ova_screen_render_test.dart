import 'package:firebase_core/firebase_core.dart';
// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oneova/backend/ai_brain_service.dart';
import 'package:oneova/backend/tiktok_automation_service.dart';
import 'package:oneova/backend/project_repository.dart';
import 'package:oneova/backend/remote_connect_service.dart';
import 'package:oneova/backend/security/secure_api_key_vault.dart';
import 'package:oneova/ova_assistant/core/ova_tool_result.dart';
import 'package:oneova/ova_assistant/one/ova_parts.dart';
import 'package:oneova/ova_assistant/one/ova_screen.dart';
import 'package:oneova/ova_assistant/services/ova_chat_controller.dart';
import 'package:oneova/ova_assistant/services/ova_llm_client.dart';
import 'package:oneova/shared/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Renders the one Ova screen in light and dark (empty, a reply, Agent mode).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(const {});
  GoogleFonts.config.allowRuntimeFetching = false;
  setupFirebaseCoreMocks();
  setUpAll(() async => Firebase.initializeApp());

  late ProviderContainer base;
  ProviderContainer makeContainer() {
    base = ProviderContainer();
    final brain = AIBrainService(
      base.read(remoteConnectProvider.notifier),
      TikTokAutomationService(),
      ProjectRepository(),
      SecureKeyVault(),
      MockClient((_) async => http.Response('{}', 503)),
    );
    final c = ProviderContainer(overrides: [
      ovaFirstNameProvider.overrideWithValue('Amani'),
      ovaUserPhotoProvider.overrideWithValue(null),
      ovaLlmClientProvider.overrideWith((ref) => OvaLlmClient(brain, SecureKeyVault())),
    ]);
    return c;
  }

  for (final mode in [('light', AppTheme.lightTheme), ('dark', AppTheme.darkTheme)]) {
    testWidgets('Ova screen renders in ${mode.$1} mode', (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 860));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final c = makeContainer();
      Future<void> pumpOva(OvaLaunch launch) async {
        await tester.pumpWidget(UncontrolledProviderScope(
          container: c,
          child: MaterialApp(debugShowCheckedModeBanner: false, theme: mode.$2, home: OvaScreen(launch: launch)),
        ));
        await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 400));
      }

      await pumpOva(const OvaLaunch());
      expect(find.text('Hi Amani'), findsOneWidget);
      expect(find.text('Chat'), findsOneWidget);
      expect(find.text('Agent'), findsOneWidget);

      c.read(ovaChatProvider).recordVoiceTurn(
            userText: 'What is near me?',
            toolResult: const OvaToolResult(
              ok: true,
              title: '3 cafés near you',
              summary: '3 cafés near you',
              icon: Icons.local_cafe_outlined,
              items: [
                OvaResultItem(title: 'Java House', subtitle: '350 m · open now', icon: Icons.local_cafe_outlined),
                OvaResultItem(title: 'Artcaffé', subtitle: '600 m · open now', icon: Icons.local_cafe_outlined),
              ],
            ),
            assistantText: 'I found **3 cafés** close to you. Java House is the nearest and open now.',
          );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Amani'), findsOneWidget);
      expect(find.text('Ova'), findsWidgets);
      expect(find.text('Show 1 step'), findsOneWidget);

      await tester.tap(find.text('Agent'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Connect a PC'), findsOneWidget);
      c.read(ovaChatProvider).reset();
      await tester.pumpWidget(const SizedBox());
      c.dispose();
      base.dispose();
      await tester.pump(const Duration(seconds: 20));
    });
  }
}
