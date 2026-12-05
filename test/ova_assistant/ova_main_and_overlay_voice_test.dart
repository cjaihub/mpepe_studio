import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:oneova/ova_assistant/services/ova_shared_history_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(const {});
  GoogleFonts.config.allowRuntimeFetching = false;

  group('Unified Ova Shared History & Library Service', () {
    test('merges Main, Overlay, and Voice turns into shared threads & filters workspaces', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final notifier = container.read(ovaSharedHistoryProvider.notifier);

      final mainThreadId = await notifier.recordTurn(
        query: 'Plan my weekly creator calendar',
        response: 'Here is a 5-day reel and livestream plan.',
        source: OvaOriginSource.main,
        workspace: OvaWorkspaceId.work,
        persistToFirestore: false,
      );

      await notifier.recordTurn(
        query: 'Turn on flashlight',
        response: 'Flashlight is on.',
        source: OvaOriginSource.overlay,
        workspace: OvaWorkspaceId.personal,
        persistToFirestore: false,
      );

      await notifier.recordTurn(
        query: 'Help me plan a focused week around my priorities.',
        response: 'Absolutely. I am organizing your priorities now.',
        source: OvaOriginSource.voice,
        workspace: OvaWorkspaceId.research,
        persistToFirestore: false,
      );

      final state = container.read(ovaSharedHistoryProvider);
      expect(state.turns.length, 3);
      expect(state.threads.length, 3);
      expect(state.threadsForWorkspace(OvaWorkspaceId.work).length, 1);
      expect(state.threadsForWorkspace(OvaWorkspaceId.personal).length, 1);
      expect(state.threadsForWorkspace(OvaWorkspaceId.research).length, 1);

      // Save to library & delete thread
      await notifier.saveToLibrary(
        title: 'Weekly Creator Calendar',
        content: '5-day reel and livestream plan',
        category: 'Output',
        workspace: OvaWorkspaceId.work,
      );
      expect(container.read(ovaSharedHistoryProvider).library.length, 1);

      await notifier.deleteThread(mainThreadId);
      expect(container.read(ovaSharedHistoryProvider).threads.length, 2);
    });
  });
}
