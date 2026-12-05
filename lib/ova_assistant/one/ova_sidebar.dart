import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent_workspace/ova_agent_sync_controller.dart';
import '../../shared/theme/app_theme.dart';
import '../services/ova_shared_history_service.dart';
import 'ova_parts.dart';

/// Slide-in menu: new chat, the three modes, recent chats and Ova settings.
class OvaSidebar extends ConsumerStatefulWidget {
  final OvaMode mode;
  final String? activeChatId;
  final ValueChanged<OvaMode> onMode;
  final VoidCallback onNewChat;
  final ValueChanged<OvaSharedThread> onOpenChat;
  final ValueChanged<String> onOpenAgentSession;
  final void Function(String route) onOpenRoute;

  const OvaSidebar({
    super.key,
    required this.mode,
    required this.activeChatId,
    required this.onMode,
    required this.onNewChat,
    required this.onOpenChat,
    required this.onOpenAgentSession,
    required this.onOpenRoute,
  });

  @override
  ConsumerState<OvaSidebar> createState() => _OvaSidebarState();
}

class _OvaSidebarState extends ConsumerState<OvaSidebar> {
  String _query = '';

  Future<bool> _confirmDelete(String title) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ctx.surface,
        title: Text('Delete this chat?', style: ovaText(ctx, size: 16, weight: FontWeight.w700)),
        content: Text('"$title" will be removed from your history.', style: ovaText(ctx, size: 13, color: ctx.textSecondary)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete', style: TextStyle(color: AppColors.brandPink)),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Widget _row({
    required IconData icon,
    required String label,
    String? sub,
    bool selected = false,
    required VoidCallback onTap,
    VoidCallback? onLongPress,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      child: Material(
        color: selected ? AppColors.brandBlue.withValues(alpha: context.isDark ? 0.22 : 0.09) : Colors.transparent,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.sm),
          onTap: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          onLongPress: onLongPress,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            child: Row(
              children: [
                Icon(icon, size: 18, color: selected ? AppColors.brandBlue : context.textSecondary),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: ovaText(context, size: 13, weight: selected ? FontWeight.w600 : FontWeight.w500)),
                      if (sub != null && sub.isNotEmpty)
                        Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: ovaText(context, size: 11, color: context.textMuted)),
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

  Widget _section(String title) => Padding(
        padding: const EdgeInsets.fromLTRB(18, 14, 18, 4),
        child: Text(title, style: ovaText(context, size: 11, weight: FontWeight.w600, color: context.textMuted)),
      );

  @override
  Widget build(BuildContext context) {
    final name = ref.watch(ovaFirstNameProvider);
    final q = _query.trim().toLowerCase();
    final recent = <Widget>[];
    if (widget.mode == OvaMode.agent) {
      final agent = ref.watch(ovaAgentSyncProvider);
      final sessions = agent.sessions.where((s) => q.isEmpty || s.title.toLowerCase().contains(q)).take(40);
      for (final s in sessions) {
        recent.add(_row(
          icon: s.pinned ? Icons.push_pin_rounded : Icons.bolt_rounded,
          label: s.title.trim().isEmpty ? 'Agent task' : s.title,
          sub: s.lastPreview,
          selected: s.id == agent.activeSessionId,
          onTap: () => widget.onOpenAgentSession(s.id),
          onLongPress: () async {
            if (await _confirmDelete(s.title)) {
              await ref.read(ovaAgentSyncProvider.notifier).deleteSession(s.id);
            }
          },
        ));
      }
    } else {
      final threads = ref.watch(ovaSharedHistoryProvider).threads.where(
            (t) => q.isEmpty || t.title.toLowerCase().contains(q) || t.preview.toLowerCase().contains(q),
          );
      for (final t in threads.take(40)) {
        recent.add(_row(
          icon: Icons.chat_bubble_outline_rounded,
          label: t.title,
          sub: t.preview,
          selected: t.id == widget.activeChatId,
          onTap: () => widget.onOpenChat(t),
          onLongPress: () async {
            if (await _confirmDelete(t.title)) {
              await ref.read(ovaSharedHistoryProvider.notifier).deleteThread(t.id);
            }
          },
        ));
      }
    }

    return Drawer(
      width: 288,
      backgroundColor: context.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.horizontal(right: Radius.circular(AppRadius.lg))),
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
              child: Row(
                children: [
                  const OvaUserAvatar(size: 30),
                  const SizedBox(width: 10),
                  Expanded(child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: ovaText(context, size: 15, weight: FontWeight.w700))),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.brandBlue,
                  minimumSize: const Size(0, 40),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.md)),
                ),
                onPressed: widget.onNewChat,
                icon: const Icon(Icons.edit_outlined, size: 17, color: AppColors.brandWhite),
                label: Text(widget.mode == OvaMode.agent ? 'New task' : 'New chat', style: ovaText(context, size: 13, weight: FontWeight.w600, color: AppColors.brandWhite)),
              ),
            ),
            _row(icon: Icons.chat_bubble_outline_rounded, label: 'Chat', selected: widget.mode == OvaMode.chat, onTap: () => widget.onMode(OvaMode.chat)),
            _row(icon: Icons.bolt_rounded, label: 'Agent', sub: 'Tasks on your PC and phone', selected: widget.mode == OvaMode.agent, onTap: () => widget.onMode(OvaMode.agent)),
            _row(icon: Icons.graphic_eq_rounded, label: 'Voice', selected: widget.mode == OvaMode.voice, onTap: () => widget.onMode(OvaMode.voice)),
            Divider(height: 16, thickness: 1, color: context.border, indent: 16, endIndent: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: TextField(
                onChanged: (v) => setState(() => _query = v),
                style: ovaText(context, size: 13),
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: Icon(Icons.search_rounded, size: 17, color: context.textMuted),
                  prefixIconConstraints: const BoxConstraints(minWidth: 34),
                  hintText: 'Search your chats',
                  hintStyle: ovaText(context, size: 13, color: context.textMuted),
                  filled: true,
                  fillColor: context.surfaceMid,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.sm), borderSide: BorderSide.none),
                ),
              ),
            ),
            _section('Recent'),
            Expanded(
              child: recent.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(18, 4, 18, 0),
                      child: Text(
                        q.isEmpty ? 'Your chats with Ova show up here.' : 'Nothing matches that.',
                        style: ovaText(context, size: 12, color: context.textMuted),
                      ),
                    )
                  : ListView(padding: EdgeInsets.zero, children: recent),
            ),
            Divider(height: 1, thickness: 1, color: context.border),
            _row(icon: Icons.shield_outlined, label: 'What Ova can use', onTap: () => widget.onOpenRoute('/ova/abilities')),
            _row(icon: Icons.touch_app_outlined, label: 'Ways to open Ova', onTap: () => widget.onOpenRoute('/ova/triggers')),
            const SizedBox(height: 6),
          ],
        ),
      ),
    );
  }
}
