import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../agent_workspace/ova_agent_models.dart';
import '../../agent_workspace/ova_agent_sync_controller.dart';
import '../../shared/theme/app_theme.dart';
import '../core/ova_tool_result.dart';
import '../services/ova_chat_controller.dart';
import '../services/ova_shared_history_service.dart';
import '../services/ova_tool_registry.dart' show OvaInvocationContext;
import '../services/ova_voice_session_controller.dart';
import '../widgets/ova_assistant_sheet.dart' show OvaAssistantSheet, runOvaInternalUrl;
import 'ova_agent_thread.dart';
import 'ova_chat_thread.dart';
import 'ova_composer.dart';
import 'ova_parts.dart';
import 'ova_sidebar.dart';
import 'ova_voice_mode.dart';

/// How Ova was opened: from a reel, a chat, a circled area, or a link.
class OvaLaunch {
  final OvaInvocationContext invocation;
  final String? initialPrompt;
  final bool sendInitialPrompt;
  final Uint8List? screenBytes;
  final String? screenLabel;
  final OvaMode mode;
  final String? agentSessionId;
  final void Function(String text)? onInsertIntoChat;

  const OvaLaunch({
    this.invocation = const OvaInvocationContext(),
    this.initialPrompt,
    this.sendInitialPrompt = false,
    this.screenBytes,
    this.screenLabel,
    this.mode = OvaMode.chat,
    this.agentSessionId,
    this.onInsertIntoChat,
  });

  static OvaMode parseMode(String? raw) => switch (raw) {
        'agent' => OvaMode.agent,
        'voice' => OvaMode.voice,
        _ => OvaMode.chat,
      };
}

/// The one Ova screen (`/ova`). Every Ova button, link and gesture opens it.
class OvaScreen extends StatelessWidget {
  final OvaLaunch launch;
  const OvaScreen({super.key, this.launch = const OvaLaunch()});

  @override
  Widget build(BuildContext context) => OvaView(launch: launch);
}

/// The Ova interface. The app shows it as the `/ova` page; the system overlay
/// (Ova over other apps) hosts the same view with its own [onOpenRoute] and [onClose].
class OvaView extends ConsumerStatefulWidget {
  final OvaLaunch launch;
  final void Function(String route)? onOpenRoute;
  final VoidCallback? onClose;

  /// Only the system overlay can see other apps' screens.
  final VoidCallback? onTranslateScreen;
  final VoidCallback? onCircleToAsk;

  const OvaView({
    super.key,
    this.launch = const OvaLaunch(),
    this.onOpenRoute,
    this.onClose,
    this.onTranslateScreen,
    this.onCircleToAsk,
  });

  @override
  ConsumerState<OvaView> createState() => _OvaViewState();
}

class _OvaViewState extends ConsumerState<OvaView> {
  final GlobalKey<ScaffoldState> _scaffold = GlobalKey<ScaffoldState>();
  final GlobalKey<OvaComposerState> _composer = GlobalKey<OvaComposerState>();
  final ScrollController _chatScroll = ScrollController();
  final ScrollController _agentScroll = ScrollController();

  /// Media the person sent, keyed by their message, shown in the chat.
  final Map<String, List<OvaAttachment>> _attachments = {};
  late OvaChatController _chat;
  late OvaMode _mode = widget.launch.mode;

  /// Where to go back to when voice ends.
  OvaMode _beforeVoice = OvaMode.chat;

  @override
  void initState() {
    super.initState();
    // Not during build: the bottom bar listens to this flag.
    scheduleMicrotask(() => OvaAssistantSheet.openState.value = true);
    _chat = ref.read(ovaChatProvider)
      ..invocation = widget.launch.invocation
      ..onNavigate = _openRoute
      ..addListener(_onChat);
    if (_mode == OvaMode.voice) _beforeVoice = OvaMode.chat;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final l = widget.launch;
      if (l.screenBytes != null) {
        _composer.currentState?.attachImage(l.screenBytes!, l.screenLabel ?? 'Your screen');
      }
      if (l.agentSessionId != null) {
        ref.read(ovaAgentSyncProvider.notifier).selectSession(l.agentSessionId!);
      }
      final p = l.initialPrompt?.trim() ?? '';
      if (p.isNotEmpty) {
        if (l.sendInitialPrompt) {
          _sendText(p, const []);
        } else {
          _composer.currentState?.setText(p);
        }
      }
      _jumpToEnd();
    });
  }

  @override
  void dispose() {
    _chat.removeListener(_onChat);
    if (_chat.onNavigate == _openRoute) _chat.onNavigate = null;
    scheduleMicrotask(() => OvaAssistantSheet.openState.value = false);
    _chatScroll.dispose();
    _agentScroll.dispose();
    super.dispose();
  }

  void _onChat() {
    if (!mounted) return;
    setState(() {});
    _jumpToEnd();
  }

  void _jumpToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final c = _mode == OvaMode.agent ? _agentScroll : _chatScroll;
      if (c.hasClients) c.animateTo(c.position.maxScrollExtent, duration: 220.ms, curve: Curves.easeOut);
    });
  }

  // ── navigation ──────────────────────────────────────────────────────────

  void _openRoute(String route) {
    HapticFeedback.selectionClick();
    _closeDrawer();
    if (widget.onOpenRoute != null) {
      widget.onOpenRoute!(route);
    } else {
      context.push(route);
    }
  }

  /// Closes the sidebar if it is open (safe to call twice).
  void _closeDrawer() => _scaffold.currentState?.closeDrawer();

  void _exitVoice() {
    ref.read(ovaOverlayVoiceSessionProvider.notifier).endSession();
    setState(() => _mode = _beforeVoice);
  }

  void _close() {
    HapticFeedback.lightImpact();
    if (widget.onClose != null) {
      widget.onClose!();
    } else if (context.canPop()) {
      context.pop();
    } else {
      context.go('/hub/home');
    }
  }

  void _setMode(OvaMode next) {
    _closeDrawer();
    if (next == _mode) return;
    HapticFeedback.selectionClick();
    setState(() {
      if (next == OvaMode.voice) _beforeVoice = _mode;
      _mode = next;
    });
    _jumpToEnd();
  }

  void _newChat() {
    _closeDrawer();
    HapticFeedback.lightImpact();
    if (_mode == OvaMode.agent) {
      ref.read(ovaAgentSyncProvider.notifier).startNewSession();
    } else {
      _chat.reset();
      _attachments.clear();
    }
    setState(() {});
  }

  Future<void> _runAction(OvaResultAction a) async {
    HapticFeedback.selectionClick();
    if (a.url == 'ova://retry_last') {
      await _chat.retryLast();
    } else if (a.route != null) {
      _openRoute(a.route!);
    } else if (a.url != null && a.url!.startsWith('ova://')) {
      await runOvaInternalUrl(ref, a.url!);
    } else if (a.url != null) {
      await launchUrl(Uri.parse(a.url!), mode: LaunchMode.externalApplication);
    } else if (a.prompt != null) {
      _sendText(a.prompt!, const []);
    }
  }

  // ── sending ─────────────────────────────────────────────────────────────

  void _stop() {
    HapticFeedback.lightImpact();
    if (_mode == OvaMode.agent) {
      ref.read(ovaAgentSyncProvider.notifier).stopCurrentTurn();
    } else {
      _chat.stop();
    }
  }

  String _withFiles(String text, List<OvaAttachment> files, {required bool pictureSent}) {
    final b = StringBuffer(text);
    for (final f in files) {
      if (f.text != null) {
        b.write('\n\n[File "${f.name}"]\n${f.text}');
      } else if (f.kind == OvaAttachKind.video) {
        b.write('\n\n(I added a video, "${f.name}".${pictureSent ? ' The picture is a frame from it.' : ''})');
      } else if (f.kind == OvaAttachKind.file) {
        b.write('\n\n(I added "${f.name}".${f.imageBytes != null && pictureSent ? ' The picture is its first page.' : ''})');
      }
    }
    return b.toString().trim();
  }

  void _sendText(String text, List<OvaAttachment> files) {
    if (_mode == OvaMode.agent) {
      final prompt = _withFiles(text, files, pictureSent: false);
      if (prompt.isEmpty) return;
      ref.read(ovaAgentSyncProvider.notifier).sendPrompt(prompt);
      _jumpToEnd();
      return;
    }
    if (_chat.busy) return;
    OvaAttachment? picture;
    for (final f in files) {
      if (f.imageBytes != null) {
        picture = f;
        break;
      }
    }
    var prompt = _withFiles(text, files, pictureSent: picture != null);
    if (prompt.isEmpty && picture != null) prompt = 'What can you tell me about this?';
    if (prompt.isEmpty) return;
    final before = _chat.items.length;
    _chat.permissionContext = context;
    unawaited(_chat.send(prompt, imageBase64: picture == null ? null : base64Encode(picture.imageBytes!)));
    // The bubble shows what the person typed and their media, not the file text.
    if (_chat.items.length > before) {
      final mine = _chat.items[before];
      if (mine.kind == OvaItemKind.user) {
        if (files.isNotEmpty) _attachments[mine.id] = files;
        mine.text = text;
      }
    }
    setState(() {});
    _jumpToEnd();
  }

  // ── tools menu ──────────────────────────────────────────────────────────

  Future<void> _openTools() async {
    HapticFeedback.selectionClick();
    FocusScope.of(context).unfocus();
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      backgroundColor: context.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xl))),
      builder: (ctx) => Consumer(builder: (ctx, ref, _) {
        final agent = ref.watch(ovaAgentSyncProvider);
        Widget head(String t) => Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
              child: Text(t, style: ovaText(ctx, size: 11, weight: FontWeight.w600, color: ctx.textMuted)),
            );
        Widget row(IconData icon, String label, {String? sub, bool selected = false, Widget? trailing, required VoidCallback onTap}) => ListTile(
              dense: true,
              visualDensity: VisualDensity.compact,
              contentPadding: const EdgeInsets.symmetric(horizontal: 16),
              leading: Icon(icon, size: 19, color: selected ? AppColors.brandBlue : ctx.textSecondary),
              title: Text(label, style: ovaText(ctx, size: 13, weight: FontWeight.w600)),
              subtitle: sub == null ? null : Text(sub, style: ovaText(ctx, size: 11, color: ctx.textMuted)),
              trailing: trailing ?? (selected ? const Icon(Icons.check_rounded, size: 18, color: AppColors.brandBlue) : null),
              onTap: onTap,
            );
        void prompt(String p) {
          Navigator.pop(ctx);
          _composer.currentState?.setText(p);
        }

        return SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                head('Mode'),
                row(Icons.chat_bubble_outline_rounded, 'Chat', sub: 'Ask, write, find and do things in Oneova', selected: _mode == OvaMode.chat, onTap: () {
                  Navigator.pop(ctx);
                  _setMode(OvaMode.chat);
                }),
                row(Icons.bolt_rounded, 'Agent', sub: 'Ova plans and works on your PC and phone', selected: _mode == OvaMode.agent, onTap: () {
                  Navigator.pop(ctx);
                  _setMode(OvaMode.agent);
                }),
                row(Icons.graphic_eq_rounded, 'Voice', sub: 'Talk with Ova hands-free', onTap: () {
                  Navigator.pop(ctx);
                  _setMode(OvaMode.voice);
                }),
                if (_mode == OvaMode.agent) ...[
                  head('How Ova works'),
                  row(
                    Icons.public_rounded,
                    'Search the web',
                    trailing: Switch.adaptive(
                      value: agent.webSearchEnabled,
                      activeTrackColor: AppColors.brandBlue,
                      onChanged: (v) => ref.read(ovaAgentSyncProvider.notifier).setWebSearchEnabled(v),
                    ),
                    onTap: () => ref.read(ovaAgentSyncProvider.notifier).toggleWebSearch(),
                  ),
                  row(
                    Icons.psychology_outlined,
                    'Think longer',
                    sub: 'Slower, for bigger tasks',
                    trailing: Switch.adaptive(
                      value: agent.selectedEffort == OvaAgentEffort.deepThink,
                      activeTrackColor: AppColors.brandBlue,
                      onChanged: (v) => ref.read(ovaAgentSyncProvider.notifier).setEffort(v ? OvaAgentEffort.deepThink : OvaAgentEffort.balanced),
                    ),
                    onTap: () => ref.read(ovaAgentSyncProvider.notifier).setEffort(
                          agent.selectedEffort == OvaAgentEffort.deepThink ? OvaAgentEffort.balanced : OvaAgentEffort.deepThink,
                        ),
                  ),
                  head('Your devices'),
                  row(Icons.computer_rounded, agent.workstationOnline ? 'See your PC screen' : 'Connect your PC', onTap: () {
                    Navigator.pop(ctx);
                    _openRoute(agent.workstationOnline ? '/remote_control' : '/connect');
                  }),
                ] else ...[
                  head('Try'),
                  row(Icons.mark_chat_unread_outlined, 'Catch me up on my messages', onTap: () => prompt('Catch me up on my messages')),
                  row(Icons.place_outlined, 'What is near me?', onTap: () => prompt('What is near me?')),
                  row(Icons.alarm_rounded, 'Remind me later', onTap: () => prompt('Remind me at ')),
                  row(Icons.edit_note_rounded, 'Write a caption for my next reel', onTap: () => prompt('Write a caption for my next reel about ')),
                ],
                if (widget.onTranslateScreen != null || widget.onCircleToAsk != null) ...[
                  head('This screen'),
                  if (widget.onTranslateScreen != null)
                    row(Icons.translate_rounded, 'Translate my screen', onTap: () {
                      Navigator.pop(ctx);
                      widget.onTranslateScreen!();
                    }),
                  if (widget.onCircleToAsk != null)
                    row(Icons.gesture_rounded, 'Circle to ask', onTap: () {
                      Navigator.pop(ctx);
                      widget.onCircleToAsk!();
                    }),
                ],
                const SizedBox(height: 8),
              ],
            ),
          ),
        );
      }),
    );
  }

  // ── build ───────────────────────────────────────────────────────────────

  Widget _topBar(BuildContext context) {
    Widget seg(String label, OvaMode m) {
      final on = _mode == m;
      return GestureDetector(
        onTap: () => _setMode(m),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          decoration: BoxDecoration(
            color: on ? context.surface : Colors.transparent,
            borderRadius: BorderRadius.circular(AppRadius.full),
            boxShadow: on ? [BoxShadow(color: AppColors.brandBlack.withValues(alpha: 0.08), blurRadius: 6, offset: const Offset(0, 1))] : null,
          ),
          child: Text(label, style: ovaText(context, size: 12.5, weight: on ? FontWeight.w700 : FontWeight.w500, color: on ? context.textPrimary : context.textSecondary)),
        ),
      );
    }

    return SizedBox(
      height: 50,
      child: Row(
        children: [
          IconButton(
            tooltip: 'Back',
            onPressed: _close,
            icon: Icon(Icons.arrow_back_rounded, size: 22, color: context.textPrimary),
          ),
          IconButton(
            tooltip: 'Menu',
            onPressed: () {
              HapticFeedback.selectionClick();
              _scaffold.currentState?.openDrawer();
            },
            icon: Icon(Icons.menu_rounded, size: 22, color: context.textPrimary),
          ),
          const Spacer(),
          Container(
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(color: context.surfaceMid, borderRadius: BorderRadius.circular(AppRadius.full)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [seg('Chat', OvaMode.chat), seg('Agent', OvaMode.agent)]),
          ),
          const Spacer(),
          IconButton(
            tooltip: _mode == OvaMode.agent ? 'New task' : 'New chat',
            onPressed: _newChat,
            icon: Icon(Icons.edit_square, size: 20, color: context.textPrimary),
          ),
          const SizedBox(width: 48),
        ],
      ),
    );
  }

  Widget _chatEmpty(BuildContext context) {
    final name = ref.watch(ovaFirstNameProvider);
    const ideas = [
      (Icons.mark_chat_unread_outlined, 'Catch me up on my messages'),
      (Icons.place_outlined, 'What is near me?'),
      (Icons.edit_note_rounded, 'Write a caption for my next reel'),
      (Icons.event_note_outlined, 'Help me plan today'),
    ];
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 40, 20, 12),
      children: [
        const Align(alignment: Alignment.centerLeft, child: OvaMark(size: 34)),
        const SizedBox(height: 14),
        Text(
          name == 'You' ? 'Hi, I\'m Ova' : 'Hi $name',
          style: ovaText(context, size: 24, weight: FontWeight.w800).copyWith(letterSpacing: -0.4),
        ).animate().fadeIn(duration: 260.ms).slideY(begin: 0.08, end: 0),
        Text(
          'What can I do for you?',
          style: ovaText(context, size: 24, weight: FontWeight.w800, color: context.textSecondary).copyWith(letterSpacing: -0.4),
        ).animate().fadeIn(delay: 80.ms, duration: 260.ms),
        const SizedBox(height: 22),
        for (final (icon, text) in ideas)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Material(
              color: context.surfaceMid,
              borderRadius: BorderRadius.circular(AppRadius.md),
              child: InkWell(
                borderRadius: BorderRadius.circular(AppRadius.md),
                onTap: () => _sendText(text, const []),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                  child: Row(children: [
                    Icon(icon, size: 17, color: AppColors.brandBlue),
                    const SizedBox(width: 10),
                    Expanded(child: Text(text, style: ovaText(context, size: 13, weight: FontWeight.w500))),
                  ]),
                ),
              ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final agent = ref.watch(ovaAgentSyncProvider);
    ref.listen(ovaAgentSyncProvider, (prev, next) {
      if (_mode == OvaMode.agent && (prev?.turns.length != next.turns.length || prev?.isBusy != next.isBusy)) _jumpToEnd();
    });

    if (_mode == OvaMode.voice) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _exitVoice();
        },
        child: Scaffold(
          backgroundColor: context.bg,
          body: OvaVoiceMode(
            invocation: widget.launch.invocation,
            onExit: () => setState(() => _mode = _beforeVoice),
            onOpenRoute: _openRoute,
          ),
        ),
      );
    }

    final isAgent = _mode == OvaMode.agent;
    final Widget body = isAgent
        ? OvaAgentThread(scroll: _agentScroll, onOpenRoute: _openRoute, onPrompt: (p) => _sendText(p, const []))
        : (_chat.isEmpty
            ? _chatEmpty(context)
            : OvaChatThread(
                chat: _chat,
                scroll: _chatScroll,
                attachments: _attachments,
                onAction: _runAction,
                onPrompt: (p) => _sendText(p, const []),
                onInsertIntoChat: widget.launch.onInsertIntoChat == null
                    ? null
                    : (t) {
                        widget.launch.onInsertIntoChat!(t);
                        _close();
                      },
              ));

    final chips = <Widget>[
      if (isAgent && agent.webSearchEnabled)
        _chip(context, Icons.public_rounded, 'Web search', () => ref.read(ovaAgentSyncProvider.notifier).setWebSearchEnabled(false)),
      if (isAgent && agent.selectedEffort == OvaAgentEffort.deepThink)
        _chip(context, Icons.psychology_outlined, 'Think longer', () => ref.read(ovaAgentSyncProvider.notifier).setEffort(OvaAgentEffort.balanced)),
    ];

    return Scaffold(
      key: _scaffold,
      backgroundColor: context.bg,
      resizeToAvoidBottomInset: true,
      drawer: OvaSidebar(
        mode: _mode,
        activeChatId: _chat.activeThreadId,
        onMode: _setMode,
        onNewChat: _newChat,
        onOpenChat: (OvaSharedThread t) {
          _attachments.clear();
          _chat.loadSharedThread(t);
          _setMode(OvaMode.chat);
          _jumpToEnd();
        },
        onOpenAgentSession: (id) {
          ref.read(ovaAgentSyncProvider.notifier).selectSession(id);
          _setMode(OvaMode.agent);
          _jumpToEnd();
        },
        onOpenRoute: _openRoute,
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Column(
              children: [
                _topBar(context),
                Expanded(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 200),
                    child: KeyedSubtree(key: ValueKey(_mode), child: body),
                  ),
                ),
                OvaComposer(
                  key: _composer,
                  mode: _mode,
                  busy: isAgent ? agent.isBusy : _chat.busy,
                  hint: isAgent ? 'Tell Ova what to do' : 'Ask Ova',
                  mediaAllowed: !isAgent,
                  showScreenTools: widget.launch.screenBytes != null,
                  onAskAboutScreen: widget.launch.screenBytes == null
                      ? null
                      : () => _composer.currentState?.attachImage(widget.launch.screenBytes!, widget.launch.screenLabel ?? 'Your screen'),
                  chips: chips,
                  onSend: _sendText,
                  onStop: _stop,
                  onVoiceMode: () => _setMode(OvaMode.voice),
                  onOpenTools: _openTools,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _chip(BuildContext context, IconData icon, String label, VoidCallback onRemove) {
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 3, 4, 3),
      decoration: BoxDecoration(
        color: AppColors.brandBlue.withValues(alpha: context.isDark ? 0.2 : 0.08),
        borderRadius: BorderRadius.circular(AppRadius.full),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 12, color: AppColors.brandBlue),
        const SizedBox(width: 4),
        Text(label, style: ovaText(context, size: 11, weight: FontWeight.w600, color: AppColors.brandBlue)),
        InkWell(
          onTap: onRemove,
          customBorder: const CircleBorder(),
          child: const Padding(padding: EdgeInsets.all(2), child: Icon(Icons.close_rounded, size: 12, color: AppColors.brandBlue)),
        ),
      ]),
    );
  }

}
