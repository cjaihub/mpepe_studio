import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../shared/theme/app_theme.dart';
import '../core/ova_tool_result.dart';
import '../services/ova_chat_controller.dart';
import '../widgets/ova_confirm_card.dart';
import '../widgets/ova_live_map_card.dart';
import '../widgets/ova_youtube_inline_card.dart';
import 'ova_composer.dart';
import 'ova_parts.dart';

/// Markdown in Ova's voice: compact, readable in light and dark.
MarkdownStyleSheet ovaMarkdownStyle(BuildContext context) {
  final s = ovaText(context, size: 13.5, height: 1.45);
  return MarkdownStyleSheet(
    p: s,
    listBullet: s,
    strong: s.copyWith(fontWeight: FontWeight.w700),
    h1: s.copyWith(fontSize: 16, fontWeight: FontWeight.w700),
    h2: s.copyWith(fontSize: 15, fontWeight: FontWeight.w700),
    h3: s.copyWith(fontSize: 14, fontWeight: FontWeight.w700),
    a: s.copyWith(color: AppColors.brandBlue, decoration: TextDecoration.underline),
    code: s.copyWith(fontFamily: 'monospace', fontSize: 12, backgroundColor: context.surfaceMid),
    codeblockDecoration: BoxDecoration(
      color: context.surfaceMid,
      borderRadius: BorderRadius.circular(AppRadius.sm),
      border: Border.all(color: context.border),
    ),
    tableBorder: TableBorder.all(color: context.border),
    tableBody: s.copyWith(fontSize: 12),
    tableHead: s.copyWith(fontSize: 12, fontWeight: FontWeight.w700),
  );
}

/// One person message plus everything Ova did for it.
class _Turn {
  final OvaItem? user;
  final List<OvaItem> ova = [];
  _Turn(this.user);
}

/// The chat conversation. Each Ova reply shows the answer, any results and
/// media, and a "Show steps" tap for what happened behind the scenes.
class OvaChatThread extends ConsumerStatefulWidget {
  final OvaChatController chat;
  final ScrollController scroll;
  final Map<String, List<OvaAttachment>> attachments;
  final void Function(OvaResultAction action) onAction;
  final void Function(String prompt) onPrompt;
  final void Function(String text)? onInsertIntoChat;

  const OvaChatThread({
    super.key,
    required this.chat,
    required this.scroll,
    required this.attachments,
    required this.onAction,
    required this.onPrompt,
    this.onInsertIntoChat,
  });

  @override
  ConsumerState<OvaChatThread> createState() => _OvaChatThreadState();
}

class _OvaChatThreadState extends ConsumerState<OvaChatThread> {
  final Set<String> _openSteps = {};

  List<_Turn> _turns() {
    final out = <_Turn>[];
    for (final i in widget.chat.items) {
      if (i.kind == OvaItemKind.user) {
        out.add(_Turn(i));
      } else {
        if (out.isEmpty) out.add(_Turn(null));
        out.last.ova.add(i);
      }
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final turns = _turns();
    final name = ref.watch(ovaFirstNameProvider);
    return ListView.builder(
      controller: widget.scroll,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      itemCount: turns.length,
      itemBuilder: (context, i) {
        final t = turns[i];
        final last = i == turns.length - 1;
        return Column(
          key: ValueKey(t.user?.id ?? 'start_$i'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (t.user != null) _userMessage(context, t.user!, name),
            if (t.ova.isNotEmpty || (last && widget.chat.busy)) _ovaReply(context, t, live: last && widget.chat.busy),
          ],
        );
      },
    );
  }

  // ── person ──────────────────────────────────────────────────────────────

  Widget _userMessage(BuildContext context, OvaItem item, String name) {
    final files = widget.attachments[item.id] ?? const <OvaAttachment>[];
    final yt = OvaYouTubeInlineCard.extractVideoId(item.text);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14, left: 48),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          OvaSpeakerLabel(name: name, avatar: const OvaUserAvatar(size: 18), alignEnd: true),
          if (files.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 6,
                runSpacing: 6,
                children: [for (final f in files) _attachmentTile(context, f)],
              ),
            ),
          if (item.text.trim().isNotEmpty)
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
              child: SelectableText(item.text, style: ovaText(context, size: 13.5, height: 1.4)),
            ),
          if (yt != null) OvaYouTubeInlineCard(videoId: yt),
        ],
      ),
    ).animate().fadeIn(duration: 180.ms).slideY(begin: 0.04, end: 0, curve: Curves.easeOut);
  }

  Widget _attachmentTile(BuildContext context, OvaAttachment a) {
    final hasPicture = a.imageBytes != null;
    return GestureDetector(
      onTap: hasPicture ? () => _openPicture(context, a) : null,
      child: Container(
        constraints: BoxConstraints(maxWidth: hasPicture ? 150 : 200),
        decoration: BoxDecoration(
          color: context.surfaceMid,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: context.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: hasPicture
            ? Stack(children: [
                Image.memory(a.imageBytes!, width: 150, height: 110, fit: BoxFit.cover),
                if (a.kind == OvaAttachKind.video)
                  const Positioned.fill(child: Center(child: Icon(Icons.play_circle_fill_rounded, size: 28, color: AppColors.brandWhite))),
                if (a.kind == OvaAttachKind.file)
                  Positioned(
                    left: 6,
                    bottom: 6,
                    right: 6,
                    child: Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: ovaText(context, size: 10.5, weight: FontWeight.w600, color: AppColors.brandWhite)),
                  ),
              ])
            : Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(a.icon, size: 16, color: AppColors.brandBlue),
                  const SizedBox(width: 6),
                  Flexible(child: Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: ovaText(context, size: 12, weight: FontWeight.w500))),
                ]),
              ),
      ),
    );
  }

  void _openPicture(BuildContext context, OvaAttachment a) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(12),
        child: GestureDetector(
          onTap: () => Navigator.pop(ctx),
          child: InteractiveViewer(child: ClipRRect(borderRadius: BorderRadius.circular(AppRadius.md), child: Image.memory(a.imageBytes!))),
        ),
      ),
    );
  }

  // ── Ova ─────────────────────────────────────────────────────────────────

  static bool _isRich(OvaToolResult r) =>
      r.map != null || r.items.isNotEmpty || r.imagePath != null || r.actions.isNotEmpty || r.unsupported;

  Widget _ovaReply(BuildContext context, _Turn t, {required bool live}) {
    final key = t.user?.id ?? 'first';
    final texts = t.ova.where((i) => i.kind == OvaItemKind.assistant && i.text.trim().isNotEmpty).toList();
    final steps = t.ova.where((i) => i.kind == OvaItemKind.result || i.kind == OvaItemKind.notice).toList();
    final rich = t.ova.where((i) => i.kind == OvaItemKind.result && i.result != null && _isRich(i.result!)).toList();
    final confirms = t.ova.where((i) => i.kind == OvaItemKind.confirm).toList();
    final notices = t.ova.where((i) => i.kind == OvaItemKind.notice).toList();
    final streamingText = texts.isNotEmpty && texts.last.streaming;

    // What Ova is doing right now, in one plain line.
    String? activity;
    if (live && !streamingText) {
      OvaItem? running;
      for (final i in t.ova.reversed) {
        if (i.kind == OvaItemKind.result && i.streaming) {
          running = i;
          break;
        }
      }
      if (running != null) {
        activity = running.text.replaceAll('…', '').trim();
      } else if (confirms.any((c) => c.confirmState == OvaConfirmState.pending)) {
        activity = 'Waiting for your OK';
      } else {
        activity = 'Thinking';
      }
    }

    // A finished task with no written reply: say what happened in one line.
    String? fallback;
    if (!live && texts.isEmpty) {
      final plain = t.ova.where((i) => i.kind == OvaItemKind.result && i.result != null && !_isRich(i.result!)).toList();
      if (plain.isNotEmpty) fallback = plain.last.result!.summary.split('\n').first;
    }

    final open = _openSteps.contains(key);
    final allText = texts.map((e) => e.text.trim()).join('\n\n');

    return Padding(
      padding: const EdgeInsets.only(bottom: 18, right: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          OvaSpeakerLabel(name: 'Ova', avatar: OvaMark(size: 18, busy: live && activity != null)),
          if (steps.isNotEmpty && !live)
            OvaStepsToggle(count: steps.length, open: open, onTap: () => setState(() => open ? _openSteps.remove(key) : _openSteps.add(key))),
          if (open)
            Container(
              margin: const EdgeInsets.only(bottom: 6, top: 2),
              padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
              decoration: BoxDecoration(
                border: Border(left: BorderSide(color: AppColors.brandBlue.withValues(alpha: 0.35), width: 2)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final s in steps)
                    if (s.kind == OvaItemKind.notice)
                      OvaStepRow(label: 'Ova could not finish this', failed: true, detail: s.text)
                    else
                      OvaStepRow(
                        label: s.result?.title ?? s.text.replaceAll('…', ''),
                        running: s.streaming,
                        done: s.result?.ok == true,
                        failed: s.result != null && !s.result!.ok,
                        detail: s.result?.summary,
                      ),
                ],
              ),
            ).animate().fadeIn(duration: 160.ms),
          for (final c in confirms)
            Padding(padding: const EdgeInsets.only(bottom: 8), child: OvaConfirmCard(item: c, chat: widget.chat)),
          for (final x in texts) _markdown(context, x),
          if (fallback != null) Text(fallback, style: ovaText(context, size: 13.5, height: 1.45)),
          for (final r in rich) Padding(padding: const EdgeInsets.only(top: 8), child: _resultCard(context, r.result!)),
          if (notices.isNotEmpty && !live)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (texts.isEmpty)
                    Text('I couldn\'t finish that just now.', style: ovaText(context, size: 13.5, height: 1.45)),
                  const SizedBox(height: 6),
                  OvaPill(icon: Icons.refresh_rounded, label: 'Try again', onTap: () => widget.chat.retryLast()),
                ],
              ),
            ),
          if (activity != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: OvaActivityLine(label: activity, onStop: widget.chat.stop),
            ),
          if (!live && allText.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Row(
                children: [
                  _mini(context, Icons.content_copy_rounded, 'Copy', () {
                    Clipboard.setData(ClipboardData(text: allText));
                    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                      const SnackBar(content: Text('Copied'), behavior: SnackBarBehavior.floating, duration: Duration(seconds: 1)),
                    );
                  }),
                  if (widget.onInsertIntoChat != null)
                    _mini(context, Icons.reply_rounded, 'Use in chat', () => widget.onInsertIntoChat!(allText)),
                ],
              ),
            ),
        ],
      ),
    ).animate().fadeIn(duration: 200.ms);
  }

  Widget _mini(BuildContext context, IconData icon, String tip, VoidCallback onTap) => IconButton(
        tooltip: tip,
        visualDensity: VisualDensity.compact,
        iconSize: 15,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
        onPressed: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        icon: Icon(icon, color: context.textMuted),
      );

  Widget _markdown(BuildContext context, OvaItem item) {
    final yt = OvaYouTubeInlineCard.extractVideoId(item.text);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        MarkdownBody(
          data: item.text + (item.streaming ? ' ▍' : ''),
          selectable: !item.streaming,
          styleSheet: ovaMarkdownStyle(context),
          onTapLink: (_, href, _) {
            if (href != null) launchUrl(Uri.parse(href), mode: LaunchMode.externalApplication);
          },
        ),
        if (yt != null) OvaYouTubeInlineCard(videoId: yt),
      ],
    );
  }

  Widget _resultCard(BuildContext context, OvaToolResult r) {
    final color = r.unsupported ? context.textMuted : (r.ok ? AppColors.brandBlue : AppColors.brandPink);
    final title = r.title ?? r.summary.split('\n').first;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: context.surfaceMid,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: context.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(r.icon, size: 16, color: color),
              const SizedBox(width: 8),
              Expanded(child: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: ovaText(context, size: 12.5, weight: FontWeight.w600))),
            ],
          ),
          if (r.unsupported)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(r.summary, style: ovaText(context, size: 12, color: context.textSecondary)),
            ),
          if (r.imagePath != null) ...[
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.sm),
              child: Image.file(File(r.imagePath!), height: 170, width: double.infinity, fit: BoxFit.cover),
            ),
          ],
          if (r.map != null) ...[
            const SizedBox(height: 8),
            OvaLiveMapCard(spec: r.map!, onPrompt: widget.onPrompt),
          ],
          if (r.items.isNotEmpty) ...[
            const SizedBox(height: 6),
            for (final it in r.items.take(8)) _resultRow(context, it),
          ],
          if (r.actions.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final a in r.actions)
                  // Settings for AI keys are a back-end detail: Ova offers "Try again" instead.
                  if (a.route != '/settings/ai') OvaPill(icon: a.icon, label: a.label, onTap: () => widget.onAction(a)),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _resultRow(BuildContext context, OvaResultItem it) {
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadius.sm),
      onTap: it.onTap == null ? null : () => widget.onAction(it.onTap!),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          children: [
            CircleAvatar(
              radius: 13,
              backgroundColor: context.surface,
              backgroundImage: it.imageUrl != null ? NetworkImage(it.imageUrl!) : null,
              child: it.imageUrl == null ? Icon(it.icon, size: 13, color: AppColors.brandBlue) : null,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(it.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: ovaText(context, size: 12.5, weight: FontWeight.w600)),
                  if (it.subtitle != null)
                    Text(it.subtitle!, maxLines: 1, overflow: TextOverflow.ellipsis, style: ovaText(context, size: 11, color: context.textSecondary)),
                ],
              ),
            ),
            if (it.onTap != null) Icon(Icons.chevron_right_rounded, size: 16, color: context.textMuted),
          ],
        ),
      ),
    );
  }
}
