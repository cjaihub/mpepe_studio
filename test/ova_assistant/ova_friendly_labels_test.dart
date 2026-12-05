import 'package:flutter_test/flutter_test.dart';
import 'package:oneova/agent_workspace/ova_agent_models.dart';
import 'package:oneova/ova_assistant/one/ova_agent_thread.dart';
import 'package:oneova/ova_assistant/services/ova_tool_registry.dart';

/// Ova shows plain action lines while it works, never tool ids.
void main() {
  const tools = [
    'search_oneova', 'gmail_inbox', 'youtube_comments', 'whatsapp_unread', 'facebook_page', 'pc_command',
    'read_screen', 'set_volume', 'open_settings', 'find_nearby', 'send_sms', 'some_new_tool',
  ];

  test('chat action lines are plain words', () {
    for (final t in tools) {
      final label = friendlyOvaStepLabel(t, const {'query': 'cats'});
      expect(label, isNot(contains('_')), reason: t);
      expect(label, isNotEmpty);
    }
    expect(friendlyOvaStepLabel('gmail_search'), 'Checking your Gmail');
    expect(friendlyOvaStepLabel('search_oneova', const {'query': 'cats'}), 'Searching Oneova for cats');
  });

  test('agent action lines name the PC and never show tool ids', () {
    const calls = [
      OvaAgentToolCall(id: '1', name: 'open_mac_app', title: 'open_mac_app', args: {'appName': 'Chrome'}),
      OvaAgentToolCall(id: '2', name: 'run_terminal_command', title: 'run_terminal_command'),
      OvaAgentToolCall(id: '3', name: 'brand_new_tool', title: 'brand_new_tool'),
    ];
    expect(ovaAgentStepLabel(calls[0], pc: 'Studio Mac'), 'Opening Chrome on Studio Mac');
    for (final c in calls) {
      expect(ovaAgentStepLabel(c), isNot(contains('_')));
    }
  });
}
