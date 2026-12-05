import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../agent_workspace/ova_agent_models.dart';
import '../../agent_workspace/ova_agent_sync_controller.dart';
import '../../shared/theme/app_theme.dart';
import 'ova_chat_thread.dart' show ovaMarkdownStyle;
import 'ova_parts.dart';

/// What Ova is doing on a connected device, in plain words.
String ovaAgentStepLabel(OvaAgentToolCall c, {String pc = 'your PC'}) {
  String arg(List<String> keys) {
    for (final k in keys) {
      final v = (c.args[k] ?? '').toString().trim();
      if (v.isNotEmpty) return v;
    }
    return '';
  }

  final app = arg(['appName', 'app', 'name']);
  switch (c.name) {
    case 'inspect_workstation':
      return 'Checking $pc';
    case 'capture_screen_context':
      return 'Looking at $pc screen';
    case 'list_open_windows':
      return 'Seeing what is open on $pc';
    case 'open_mac_app':
      return app.isNotEmpty ? 'Opening $app on $pc' : 'Opening an app on $pc';
    case 'manage_app':
      final action = arg(['action']);
      if (action == 'quit') return app.isNotEmpty ? 'Closing $app' : 'Closing an app';
      return app.isNotEmpty ? 'Opening $app on $pc' : 'Opening an app on $pc';
    case 'navigate_app_menu':
      return app.isNotEmpty ? 'Using the menu in $app' : 'Using an app menu';
    case 'click_ui_element':
    case 'mouse_action':
      return 'Clicking on $pc';
    case 'keyboard_action':
    case 'type_on_workstation':
      return 'Typing on $pc';
    case 'press_hotkey':
    case 'send_mac_hotkey':
      return 'Pressing a shortcut on $pc';
    case 'clipboard_action':
      return 'Using the clipboard on $pc';
    case 'list_workspace_files':
    case 'search_workspace':
      return 'Looking through your files';
    case 'read_file_snippet':
      return 'Reading a file';
    case 'write_workspace_file':
      return 'Saving a file';
    case 'search_web':
      final q = arg(['query']);
      return q.isNotEmpty ? 'Searching the web for $q' : 'Searching the web';
    case 'save_memory':
    case 'recall_memories':
    case 'delete_memory':
      return 'Remembering that for you';
    case 'creative_suite_skill':
    case 'nle_bridge_action':
      return 'Working in your editing app';
    case 'manage_computer_system':
    case 'system_control':
      return 'Changing a setting on $pc';
    case 'power_workstation':
      return 'Changing power on $pc';
    case 'run_terminal_command':
    case 'run_applescript':
      return 'Running a task on $pc';
    case 'dispatch_computer_command':
      return 'Sending a task to $pc';
    case 'list_connected_computers':
      return 'Finding your devices';
    default:
      final t = c.title.trim();
      if (t.isNotEmpty && !t.contains('_') && t.length < 60) return t;
      return 'Working on $pc';
  }
}

/// Agent mode: Ova works on your connected devices and shows the plan,
/// each step and the results here. Raw output stays behind "Show steps".
class OvaAgentThread extends ConsumerStatefulWidget {
  final ScrollController scroll;
  final void Function(String route) onOpenRoute;
  final void Function(String prompt) onPrompt;

  const OvaAgentThread({super.key, required this.scroll, required this.onOpenRoute, required this.onPrompt});

  @override
  ConsumerState<OvaAgentThread> createState() => _OvaAgentThreadState();
}

class _OvaAgentThreadState extends ConsumerState<OvaAgentThread> {
  final Set<String> _openSteps = {};
  bool _planOpen = true;

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(ovaAgentSyncProvider);
    final name = ref.watch(ovaFirstNameProvider);
    final pc = (s.workstationName ?? '').trim().isEmpty ? 'your PC' : s.workstationName!.trim();
    final plan = s.activePlan;
    final turns = s.turns;
    final children = <Widget>[
      OvaDevicesStrip(onOpenRoute: widget.onOpenRoute),
      if (s.errorBanner != null && s.errorBanner!.trim().isNotEmpty) _errorLine(context, s.errorBanner!),
      if (plan.isNotEmpty) _planCard(context, plan),
      if (turns.isEmpty && !s.loading) _agentEmpty(context, s, name),
      for (final t in turns)
        t.isUser ? _userTurn(context, t, name) : _ovaTurn(context, t, s, pc),
      if (s.sending && (turns.isEmpty || turns.last.isUser))
        const Padding(padding: EdgeInsets.only(top: 4, bottom: 12), child: OvaActivityLine(label: 'Thinking')),
    ];
    return ListView(
      controller: widget.scroll,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      children: children,
    );
  }

  Widget _errorLine(BuildContext context, String msg) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          const Icon(Icons.info_outline_rounded, size: 14, color: AppColors.brandPink),
          const SizedBox(width: 6),
          Expanded(child: Text(msg, style: ovaText(context, size: 12, color: context.textSecondary))),
          IconButton(
            visualDensity: VisualDensity.compact,
            iconSize: 14,
            tooltip: 'Dismiss',
            onPressed: () => ref.read(ovaAgentSyncProvider.notifier).clearError(),
            icon: Icon(Icons.close_rounded, color: context.textMuted),
          ),
        ],
      ),
    );
  }

  Widget _agentEmpty(BuildContext context, OvaAgentWorkspaceState s, String name) {
    final online = s.workstationOnline;
    final ideas = online
        ? const ['Open Chrome on my PC', 'What is on my PC screen right now?', 'Find my newest video on my PC', 'Mute my PC']
        : const ['Plan my week of posts', 'Research ideas for my next reel', 'Write a script for a 30 second video'];
    return Padding(
      padding: const EdgeInsets.only(top: 28, bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('$name, what should Ova do?', style: ovaText(context, size: 20, weight: FontWeight.w700)),
          const SizedBox(height: 4),
          Text(
            online
                ? 'Ova plans the steps, works on your devices and shows you each one.'
                : 'Ova plans the steps and shows each one. Connect your PC to let Ova work on it.',
            style: ovaText(context, size: 12.5, color: context.textSecondary, height: 1.4),
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [for (final i in ideas) OvaPill(icon: Icons.bolt_rounded, label: i, onTap: () => widget.onPrompt(i))],
          ),
        ],
      ),
    ).animate().fadeIn(duration: 220.ms);
  }

  Widget _planCard(BuildContext context, List<OvaAgentPlanStep> plan) {
    final done = plan.where((p) => p.status == OvaPlanStepStatus.completed).length;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: context.surfaceMid,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: context.border),
      ),
      child: Column(
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(AppRadius.md),
            onTap: () => setState(() => _planOpen = !_planOpen),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 9, 8, 9),
              child: Row(
                children: [
                  const Icon(Icons.checklist_rounded, size: 15, color: AppColors.brandBlue),
                  const SizedBox(width: 8),
                  Text('Plan', style: ovaText(context, size: 12.5, weight: FontWeight.w700)),
                  const SizedBox(width: 6),
                  Text('$done of ${plan.length} done', style: ovaText(context, size: 11, color: context.textMuted)),
                  const Spacer(),
                  Icon(_planOpen ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 18, color: context.textMuted),
                ],
              ),
            ),
          ),
          if (_planOpen)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Column(
                children: [
                  for (final p in plan)
                    OvaStepRow(
                      label: p.title,
                      done: p.status == OvaPlanStepStatus.completed,
                      running: p.status == OvaPlanStepStatus.inProgress,
                    ),
                ],
              ),
            ),
          ClipRRect(
            borderRadius: const BorderRadius.vertical(bottom: Radius.circular(AppRadius.md)),
            child: LinearProgressIndicator(
              value: plan.isEmpty ? 0 : done / plan.length,
              minHeight: 2,
              backgroundColor: Colors.transparent,
              color: AppColors.brandBlue,
            ),
          ),
        ],
      ),
    );
  }

  Widget _userTurn(BuildContext context, OvaAgentTurn t, String name) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14, left: 48),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          OvaSpeakerLabel(name: name, avatar: const OvaUserAvatar(size: 18), alignEnd: true),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: AppColors.brandBlue.withValues(alpha: context.isDark ? 0.28 : 0.10),
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(18),
                topRight: Radius.circular(6),
                bottomLeft: Radius.circular(18),
                bottomRight: Radius.circular(18),
              ),
            ),
            child: SelectableText(t.text, style: ovaText(context, size: 13.5, height: 1.4)),
          ),
        ],
      ),
    );
  }

  Widget _ovaTurn(BuildContext context, OvaAgentTurn t, OvaAgentWorkspaceState s, String pc) {
    final open = _openSteps.contains(t.id);
    final running = t.toolCalls.where((c) => c.status == OvaToolCallStatus.running || c.status == OvaToolCallStatus.pendingMac || c.status == OvaToolCallStatus.approved).toList();
    final approvals = t.toolCalls.where((c) => c.status == OvaToolCallStatus.awaitingApproval).toList();
    String? activity;
    if (t.isBusy) {
      if (running.isNotEmpty) {
        activity = ovaAgentStepLabel(running.first, pc: pc);
      } else if (t.status == 'synthesizing') {
        activity = 'Putting it together';
      } else {
        activity = 'Thinking';
      }
    } else if (approvals.isNotEmpty) {
      activity = 'Waiting for your OK';
    }
    final stepCount = t.toolCalls.length + t.thinkingSteps.length;
    final failed = t.status == 'error';

    return Padding(
      padding: const EdgeInsets.only(bottom: 18, right: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          OvaSpeakerLabel(name: 'Ova', avatar: OvaMark(size: 18, busy: t.isBusy)),
          if (stepCount > 0)
            OvaStepsToggle(count: stepCount, open: open, onTap: () => setState(() => open ? _openSteps.remove(t.id) : _openSteps.add(t.id))),
          if (open)
            Container(
              margin: const EdgeInsets.only(bottom: 6, top: 2),
              padding: const EdgeInsets.fromLTRB(10, 4, 10, 4),
              decoration: BoxDecoration(
                border: Border(left: BorderSide(color: AppColors.brandBlue.withValues(alpha: 0.35), width: 2)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final th in t.thinkingSteps) OvaStepRow(label: th, done: true),
                  for (final c in t.toolCalls)
                    OvaStepRow(
                      label: ovaAgentStepLabel(c, pc: pc),
                      running: c.status == OvaToolCallStatus.running || c.status == OvaToolCallStatus.pendingMac || c.status == OvaToolCallStatus.approved,
                      done: c.status == OvaToolCallStatus.completed,
                      failed: c.status == OvaToolCallStatus.error || c.status == OvaToolCallStatus.denied,
                      detail: c.status == OvaToolCallStatus.denied ? 'You said no to this step.' : c.output,
                    ),
                ],
              ),
            ).animate().fadeIn(duration: 160.ms),
          for (final c in approvals) _approvalCard(context, s, t, c, pc),
          if (t.text.trim().isNotEmpty)
            MarkdownBody(
              data: t.text,
              selectable: !t.isBusy,
              styleSheet: ovaMarkdownStyle(context),
              onTapLink: (_, href, _) {
                if (href != null) launchUrl(Uri.parse(href), mode: LaunchMode.externalApplication);
              },
            ),
          if (failed && t.text.trim().isEmpty)
            Text('I couldn\'t finish that just now.', style: ovaText(context, size: 13.5)),
          if (t.artifacts.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [for (final a in t.artifacts) _artifactTile(context, a)],
              ),
            ),
          if (activity != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: OvaActivityLine(
                label: activity,
                onStop: t.isBusy ? () => ref.read(ovaAgentSyncProvider.notifier).stopCurrentTurn() : null,
              ),
            ),
          if (!t.isBusy && t.followUps.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [for (final f in t.followUps.take(3)) OvaPill(icon: Icons.subdirectory_arrow_right_rounded, label: f, onTap: () => widget.onPrompt(f))],
              ),
            ),
          if (!t.isBusy && t.text.trim().isNotEmpty)
            IconButton(
              tooltip: 'Copy',
              visualDensity: VisualDensity.compact,
              iconSize: 15,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
              onPressed: () {
                HapticFeedback.selectionClick();
                Clipboard.setData(ClipboardData(text: t.text));
              },
              icon: Icon(Icons.content_copy_rounded, color: context.textMuted),
            ),
        ],
      ),
    );
  }

  Widget _approvalCard(BuildContext context, OvaAgentWorkspaceState s, OvaAgentTurn t, OvaAgentToolCall c, String pc) {
    final notifier = ref.read(ovaAgentSyncProvider.notifier);
    final sessionId = s.activeSessionId;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: context.surfaceMid,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: AppColors.brandPink.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(c.icon, size: 16, color: AppColors.brandPink),
              const SizedBox(width: 8),
              Expanded(child: Text('Can Ova do this?', style: ovaText(context, size: 12.5, weight: FontWeight.w700))),
            ],
          ),
          const SizedBox(height: 4),
          Text(ovaAgentStepLabel(c, pc: pc), style: ovaText(context, size: 12.5, color: context.textSecondary)),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 36),
                    side: BorderSide(color: context.border),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
                  ),
                  onPressed: sessionId == null
                      ? null
                      : () => notifier.decideToolApproval(sessionId: sessionId, turn: t, toolCallId: c.id, approved: false),
                  child: Text('Not now', style: ovaText(context, size: 12.5, weight: FontWeight.w600)),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 36),
                    backgroundColor: AppColors.brandBlue,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
                  ),
                  onPressed: sessionId == null
                      ? null
                      : () {
                          HapticFeedback.mediumImpact();
                          notifier.decideToolApproval(sessionId: sessionId, turn: t, toolCallId: c.id, approved: true);
                        },
                  child: Text('Allow', style: ovaText(context, size: 12.5, weight: FontWeight.w600, color: AppColors.brandWhite)),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _artifactTile(BuildContext context, OvaAgentArtifact a) {
    return OvaPill(
      icon: a.icon,
      label: a.title,
      onTap: () => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        backgroundColor: context.surface,
        builder: (ctx) => DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.7,
          maxChildSize: 0.95,
          builder: (ctx, sc) => ListView(
            controller: sc,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            children: [
              Row(
                children: [
                  Expanded(child: Text(a.title, style: ovaText(ctx, size: 15, weight: FontWeight.w700))),
                  IconButton(
                    tooltip: 'Copy',
                    onPressed: () => Clipboard.setData(ClipboardData(text: a.content)),
                    icon: Icon(Icons.content_copy_rounded, size: 17, color: ctx.textSecondary),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              a.kind == 'markdown' || a.kind == 'plan'
                  ? MarkdownBody(data: a.content, selectable: true, styleSheet: ovaMarkdownStyle(ctx))
                  : Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: ctx.surfaceMid,
                        borderRadius: BorderRadius.circular(AppRadius.sm),
                        border: Border.all(color: ctx.border),
                      ),
                      child: SelectableText(a.content, style: ovaText(ctx, size: 12, height: 1.4).copyWith(fontFamily: 'monospace')),
                    ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One line showing your connected devices: the PC and this phone.
class OvaDevicesStrip extends ConsumerWidget {
  final void Function(String route) onOpenRoute;
  const OvaDevicesStrip({super.key, required this.onOpenRoute});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(ovaAgentSyncProvider);
    final hasPc = (s.workstationDeviceId ?? '').isNotEmpty || (s.workstationName ?? '').isNotEmpty;
    final online = s.workstationOnline;
    final pcName = (s.workstationName ?? '').trim().isEmpty ? 'Your PC' : s.workstationName!.trim();
    Widget chip({required IconData icon, required String label, required String sub, required Color dot, required VoidCallback onTap}) {
      return Expanded(
        child: Material(
          color: context.surfaceMid,
          borderRadius: BorderRadius.circular(AppRadius.md),
          child: InkWell(
            borderRadius: BorderRadius.circular(AppRadius.md),
            onTap: () {
              HapticFeedback.selectionClick();
              onTap();
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppRadius.md),
                border: Border.all(color: context.border),
              ),
              child: Row(
                children: [
                  Icon(icon, size: 17, color: AppColors.brandBlue),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: ovaText(context, size: 12, weight: FontWeight.w600)),
                        Row(children: [
                          Container(width: 6, height: 6, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
                          const SizedBox(width: 4),
                          Flexible(child: Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: ovaText(context, size: 10.5, color: context.textMuted))),
                        ]),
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

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          chip(
            icon: Icons.computer_rounded,
            label: hasPc ? pcName : 'Connect a PC',
            sub: hasPc ? (online ? 'Online · see screen' : 'Offline') : 'Let Ova work on it',
            dot: online ? AppColors.brandBlue : context.textMuted,
            onTap: () => onOpenRoute(online ? '/remote_control' : '/connect'),
          ),
          const SizedBox(width: 8),
          chip(
            icon: Icons.smartphone_rounded,
            label: 'This phone',
            sub: 'What Ova can use',
            dot: AppColors.brandPink,
            onTap: () => onOpenRoute('/ova/abilities'),
          ),
        ],
      ),
    );
  }
}
