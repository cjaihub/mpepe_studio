// Chat and the bottom bar of the live shop stage.
//   StageLiveChat     live comments (and gifts) from the live room
//   StageOvaChat      Ova's answers while the seller is away
//   StageBottomBar    "Say something…" with emoji, then gift, share, like, more

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../backend/live_studio/contracts/studio_contracts.dart' show LiveStudioComment, ReactionKind, StudioLimits, SystemLineKind;
import '../../backend/live_studio/fun/studio_fun.dart' show StudioRecentGift, studioGiftFeedProvider;
import '../../backend/live_studio/social/studio_comment_feed_controller.dart';
import '../../backend/live_studio/social/studio_reactions_controller.dart';
import '../../identity/widgets/oneova_verified_badge.dart';
import '../../shared/theme/app_theme.dart';
import '../../social_hub/live/studio_v2/fun/gifts_ui.dart' show showGiftSheet;
import '../../social_hub/live/studio_v2/shell/shell_widgets.dart' show kLiveQuickReactions;
import '../data/shop3d_repository.dart';
import '../models/shop_models.dart';
import 'live_commerce.dart' show ShopAssistant;
import 'stage_chrome.dart';
import 'stage_style.dart';

/// How many recent lines the stage shows (the full live room keeps more).
const int kStageChatLines = 4;

// ───────────────────────────── Rows ─────────────────────────────

/// One chat line: round avatar, then a glass bubble with the name (and a
/// Host tag and verified tick when they apply) over the message.
class StageChatRow extends StatelessWidget {
  const StageChatRow({
    super.key,
    required this.name,
    required this.text,
    required this.style,
    this.avatarUrl = '',
    this.host = false,
    this.verified,
    this.leading,
    this.trailing,
    this.pending = false,
    this.maxLines = 2,
  });

  final String name;
  final String text;
  final StageStyle style;
  final String avatarUrl;

  /// The seller's own messages get the Host tag.
  final bool host;

  /// Verified tick after the name, when the person is verified.
  final Widget? verified;

  /// Replaces the avatar (e.g. Ova's mark).
  final Widget? leading;
  final Widget? trailing;
  final bool pending;

  /// Live comments stay to two lines; Ova's answers may run longer.
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    // Compact: small avatar, name and message in one bubble, two lines at most.
    return Opacity(
      opacity: pending ? 0.7 : 1,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          leading ?? StageAvatar(url: avatarUrl, name: name, size: 20, ring: host ? AppColors.brandBlue : null),
          const SizedBox(width: 5),
          Flexible(
            child: StageGlass(
              style: style,
              radius: AppRadius.sm + 2,
              padding: const EdgeInsets.fromLTRB(7, 4, 9, 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text.rich(
                      TextSpan(children: [
                        if (host)
                          WidgetSpan(
                            alignment: PlaceholderAlignment.middle,
                            child: Container(
                              margin: const EdgeInsets.only(right: 4),
                              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 0.5),
                              decoration: BoxDecoration(color: AppColors.brandBlue, borderRadius: BorderRadius.circular(AppRadius.xs)),
                              child: Text(
                                'Host',
                                style: AppTypography.micro(AppColors.brandWhite).copyWith(fontWeight: FontWeight.w800, fontSize: 8),
                              ),
                            ),
                          ),
                        TextSpan(
                          text: name,
                          style: AppTypography.caption(style.fgSecondary).copyWith(fontWeight: FontWeight.w700, fontSize: 10),
                        ),
                        if (verified != null)
                          WidgetSpan(
                            alignment: PlaceholderAlignment.middle,
                            child: Padding(padding: const EdgeInsets.only(left: 3), child: verified!),
                          ),
                        const TextSpan(text: '  '),
                        TextSpan(
                          text: text,
                          style: AppTypography.small(style.fg).copyWith(fontWeight: FontWeight.w500, fontSize: 11, height: 1.3),
                        ),
                      ]),
                      maxLines: maxLines,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (trailing != null) ...[const SizedBox(width: 5), trailing!],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Fades rows out at the top and scrolls newest-first from the bottom.
class _ChatList extends StatelessWidget {
  const _ChatList({required this.children, required this.label});
  final List<Widget> children;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      label: label,
      child: ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (r) => LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          // A line scrolled half out at the top is fully faded, never cut.
          colors: [AppColors.brandBlack.withValues(alpha: 0), AppColors.brandBlack.withValues(alpha: 0), AppColors.brandBlack],
          stops: const [0, 0.16, 0.42],
        ).createShader(r),
        child: ListView.builder(
          reverse: true,
          padding: const EdgeInsets.only(top: 12),
          physics: const ClampingScrollPhysics(),
          itemCount: children.length,
          itemBuilder: (_, i) => Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Align(alignment: Alignment.centerLeft, child: children[children.length - 1 - i]),
          ),
        ),
      ),
    );
  }
}

/// Entrance for a new chat line: rises 12 px and fades in.
class _RiseIn extends StatelessWidget {
  const _RiseIn({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.of(context).disableAnimations) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
      builder: (_, t, c) => Opacity(opacity: t, child: Transform.translate(offset: Offset(0, 12 * (1 - t)), child: c)),
      child: child,
    );
  }
}

// ───────────────────────────── Live chat ─────────────────────────────

/// Live comments and gifts from the seller's live room, newest at the bottom.
class StageLiveChat extends ConsumerWidget {
  const StageLiveChat({super.key, required this.streamId, required this.shop, required this.style});
  final String streamId;
  final Shop3D shop;
  final StageStyle style;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final comments = ref.watch(studioCommentFeedProvider(streamId).select((s) => s.items));
    final gifts = ref.watch(studioGiftFeedProvider(streamId)).value ?? const <StudioRecentGift>[];
    final items = <Object>[...comments, ...gifts]..sort((a, b) => _ts(a).compareTo(_ts(b)));
    final shown = items.length > kStageChatLines ? items.sublist(items.length - kStageChatLines) : items;
    return _ChatList(
      label: 'Live comments',
      children: [
        for (final it in shown)
          if (it is StudioRecentGift)
            _RiseIn(key: ValueKey('g_${it.id}'), child: _GiftLine(gift: it, style: style))
          else if ((it as StudioFeedItem).isSystem)
            _RiseIn(key: ValueKey(it.id), child: _SystemLine(comment: it.comment, style: style))
          else
            _RiseIn(
              key: ValueKey(it.id),
              child: _CommentLine(item: it, shop: shop, style: style),
            ),
      ],
    );
  }

  static int _ts(Object o) => o is StudioRecentGift ? o.atMs : (o as StudioFeedItem).comment.ts;
}

class _CommentLine extends ConsumerWidget {
  const _CommentLine({required this.item, required this.shop, required this.style});
  final StudioFeedItem item;
  final Shop3D shop;
  final StageStyle style;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = item.comment;
    final host = c.uid == shop.ownerId;
    // The seller's tick is the shop's; for others, their own profile's.
    Widget? tick;
    if (host) {
      if (shop.verified) tick = OneovaVerifiedBadge(kind: VerifiedKind.business, level: shop.verifiedLevel, size: 10, plainCheck: true);
    } else if (c.uid.isNotEmpty) {
      final p = ref.watch(stagePersonProvider(c.uid)).value;
      if (p?.verified ?? false) tick = OneovaVerifiedBadge(level: p!.level, size: 10);
    }
    return StageChatRow(
      name: c.name.isEmpty ? 'Viewer' : c.name,
      text: c.hasGif && c.text == 'GIF' ? 'sent a GIF' : c.text,
      avatarUrl: c.avatarUrl,
      host: host,
      verified: tick,
      pending: item.isPending,
      style: style,
    );
  }
}

class _GiftLine extends StatelessWidget {
  const _GiftLine({required this.gift, required this.style});
  final StudioRecentGift gift;
  final StageStyle style;

  @override
  Widget build(BuildContext context) {
    return StageChatRow(
      name: gift.name,
      text: 'sent ${gift.gift.label}${gift.qty > 1 ? ' ×${gift.qty}' : ''}',
      avatarUrl: gift.avatarUrl,
      trailing: const Icon(Icons.card_giftcard_rounded, size: 13, color: AppColors.brandPink),
      style: style,
    );
  }
}

class _SystemLine extends StatelessWidget {
  const _SystemLine({required this.comment, required this.style});
  final LiveStudioComment comment;
  final StageStyle style;

  @override
  Widget build(BuildContext context) {
    final what = comment.text.isNotEmpty
        ? comment.text
        : switch (comment.system!) {
            SystemLineKind.joined => 'joined',
            SystemLineKind.love => 'sent love',
            SystemLineKind.sparkles => 'sent sparkles',
            SystemLineKind.shared => 'shared this live',
            SystemLineKind.requested => 'asked to join the stage',
            SystemLineKind.onStage => 'joined the stage',
          };
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Text.rich(
        TextSpan(children: [
          TextSpan(text: '${comment.name} ', style: AppTypography.caption(style.fg).copyWith(fontWeight: FontWeight.w700)),
          TextSpan(text: what, style: AppTypography.caption(style.fgSecondary)),
        ]),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(shadows: [Shadow(color: AppColors.brandBlack.withValues(alpha: 0.6), blurRadius: 4)]),
      ),
    );
  }
}

// ───────────────────────────── Ova ─────────────────────────────

/// Ova's side of the conversation while the seller is away.
class StageOvaChat extends StatelessWidget {
  const StageOvaChat({super.key, required this.assistant, required this.style});
  final ShopAssistant assistant;
  final StageStyle style;

  @override
  Widget build(BuildContext context) {
    final ova = Container(
      width: 20,
      height: 20,
      decoration: const BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(colors: [AppColors.brandBlue, AppColors.brandPink]),
      ),
      child: const Icon(Icons.auto_awesome_rounded, size: 11, color: AppColors.brandWhite),
    );
    return ListenableBuilder(
      listenable: assistant,
      builder: (context, _) {
        final all = assistant.lines;
        final lines = all.length > kStageChatLines ? all.sublist(all.length - kStageChatLines) : all;
        return _ChatList(
          label: 'Ova answers',
          children: [
            if (lines.isEmpty)
              StageChatRow(
                name: 'Ova',
                text: 'The seller is away. Ask me about sizes, colours, stock or delivery.',
                leading: ova,
                maxLines: 4,
                style: style,
              ),
            for (var i = 0; i < lines.length; i++)
              _RiseIn(
                key: ValueKey('ova_$i'),
                child: StageChatRow(
                  name: lines[i].mine ? 'You' : 'Ova',
                  text: lines[i].text,
                  leading: lines[i].mine ? null : ova,
                  maxLines: 4,
                  style: style,
                ),
              ),
            if (assistant.busy) StageChatRow(name: 'Ova', text: 'Thinking…', leading: ova, style: style),
          ],
        );
      },
    );
  }
}

// ───────────────────────────── Bottom bar ─────────────────────────────

/// "Say something…" with emoji, then gift (brand pink), share, like and more.
/// On a live the input posts a live comment; otherwise it asks Ova, and the
/// live-only buttons (gift, like) give way to Save.
class StageBottomBar extends ConsumerStatefulWidget {
  const StageBottomBar({
    super.key,
    required this.style,
    required this.onShare,
    required this.onMore,
    this.streamId,
    this.assistant,
    this.onSave,
    this.saved = false,
    this.enabled = true,
  });

  final StageStyle style;
  final VoidCallback onShare;
  final VoidCallback onMore;

  /// The live room to comment in; null when the seller is not live.
  final String? streamId;

  /// Ova, when the seller is not live.
  final ShopAssistant? assistant;
  final VoidCallback? onSave;
  final bool saved;

  /// Seller preview: shown, but inert.
  final bool enabled;

  @override
  ConsumerState<StageBottomBar> createState() => _StageBottomBarState();
}

class _StageBottomBarState extends ConsumerState<StageBottomBar> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  bool _emoji = false;
  bool _typing = false;
  int _likeBump = 0;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() => setState(() => _typing = _focus.hasFocus));
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _send([String? quick]) async {
    final v = (quick ?? _text.text).trim();
    if (v.isEmpty || !widget.enabled) return;
    HapticFeedback.lightImpact();
    final live = widget.streamId;
    if (live != null) {
      if (quick == null) _text.clear();
      final ok = await ref.read(studioCommentFeedProvider(live).notifier).send(v);
      if (!ok && mounted && quick == null && _text.text.isEmpty) _text.text = v;
    } else {
      if (quick == null) _text.clear();
      await widget.assistant?.ask(v);
    }
  }

  void _toggleEmoji() {
    HapticFeedback.selectionClick();
    setState(() => _emoji = !_emoji);
  }

  void _like() {
    final live = widget.streamId;
    if (live == null) return;
    ref.read(studioReactionsProvider(live).notifier).tap(ReactionKind.love);
    setState(() => _likeBump++);
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.style;
    final live = widget.streamId;
    if (live != null) {
      ref.listen(studioCommentFeedProvider(live).select((x) => x.errorSeq), (_, _) {
        final err = ref.read(studioCommentFeedProvider(live)).error;
        if (err != null && mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(err)));
      });
    }
    final on = widget.enabled;
    final compose = _typing || _emoji;

    final input = StageGlass(
      style: s,
      radius: AppRadius.full,
      padding: const EdgeInsets.only(left: 10, right: 2),
      child: SizedBox(
        height: 36,
        child: Row(
          children: [
            Icon(live != null ? Icons.chat_bubble_outline_rounded : Icons.auto_awesome_rounded, size: 15,
                color: live != null ? s.fgSecondary : AppColors.brandPink),
            const SizedBox(width: 6),
            Expanded(
              child: TextField(
                controller: _text,
                focusNode: _focus,
                enabled: on,
                maxLength: StudioLimits.commentMaxLength,
                textInputAction: TextInputAction.send,
                textCapitalization: TextCapitalization.sentences,
                onSubmitted: (_) => _send(),
                onTapOutside: (_) => _focus.unfocus(),
                cursorColor: AppColors.brandPink,
                style: AppTypography.small(s.fg).copyWith(fontSize: 12.5),
                decoration: InputDecoration(
                  isDense: true,
                  counterText: '',
                  border: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(vertical: 8),
                  hintText: live != null ? 'Say something…' : 'Ask Ova about this shop…',
                  hintStyle: AppTypography.small(s.fgSecondary).copyWith(fontSize: 12.5),
                ),
              ),
            ),
            if (live != null)
              IconButton(
                tooltip: _emoji ? 'Close reactions' : 'Quick reactions',
                visualDensity: VisualDensity.compact,
                onPressed: on ? _toggleEmoji : null,
                icon: Icon(_emoji ? Icons.keyboard_arrow_down_rounded : Icons.sentiment_satisfied_alt_rounded, size: 19, color: s.fg),
              ),
            if (_typing)
              IconButton(
                tooltip: 'Send',
                visualDensity: VisualDensity.compact,
                onPressed: on ? _send : null,
                icon: const Icon(Icons.send_rounded, size: 19, color: AppColors.brandPink),
              ),
          ],
        ),
      ),
    );

    final loves = live == null ? 0 : ref.watch(studioReactionsProvider(live).select((r) => r.loves));
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AnimatedSize(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          child: _emoji && live != null
              ? Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: StageGlass(
                    style: s,
                    radius: AppRadius.lg,
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        for (final e in kLiveQuickReactions)
                          Semantics(
                            button: true,
                            label: 'Send $e',
                            excludeSemantics: true,
                            child: InkResponse(
                              radius: 22,
                              onTap: () => _send(e),
                              child: Padding(
                                padding: const EdgeInsets.all(6),
                                child: Text(e, style: const TextStyle(fontSize: 22)),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                )
              : const SizedBox(width: double.infinity),
        ),
        Row(
          children: [
            Expanded(child: input),
            if (!compose) ...[
              if (live != null) ...[
                const SizedBox(width: 6),
                StageRoundButton(
                  icon: Icons.card_giftcard_rounded,
                  label: 'Send a gift',
                  style: s,
                  fill: AppColors.brandPink,
                  iconColor: AppColors.brandWhite,
                  size: 36,
                  iconSize: 17,
                  onTap: on ? () => showGiftSheet(context, live) : null,
                ),
              ] else if (widget.onSave != null) ...[
                const SizedBox(width: 6),
                StageRoundButton(
                  icon: widget.saved ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
                  label: widget.saved ? 'Saved' : 'Save',
                  style: s,
                  iconColor: widget.saved ? AppColors.brandPink : null,
                  size: 36,
                  iconSize: 17,
                  onTap: on ? widget.onSave : null,
                ),
              ],
              const SizedBox(width: 6),
              StageRoundButton(
                icon: Icons.shortcut_rounded,
                label: 'Share',
                style: s,
                size: 36,
                  iconSize: 17,
                onTap: on ? widget.onShare : null,
              ),
              if (live != null) ...[
                const SizedBox(width: 6),
                TweenAnimationBuilder<double>(
                  key: ValueKey(_likeBump),
                  tween: Tween(begin: _likeBump == 0 ? 1 : 1.22, end: 1),
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeOutBack,
                  builder: (_, k, c) => Transform.scale(scale: k, child: c),
                  child: StageRoundButton(
                    icon: Icons.favorite_rounded,
                    label: loves > 0 ? 'Like, ${compactCount(loves)} likes' : 'Like',
                    style: s,
                    iconColor: AppColors.brandPink,
                    size: 36,
                  iconSize: 17,
                    onTap: on ? _like : null,
                  ),
                ),
              ],
              const SizedBox(width: 6),
              StageRoundButton(
                icon: Icons.more_horiz_rounded,
                label: 'More',
                style: s,
                size: 36,
                  iconSize: 17,
                onTap: on ? widget.onMore : null,
              ),
            ],
          ],
        ),
      ],
    );
  }
}
