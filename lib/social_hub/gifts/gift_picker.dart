// Oneova gifts — the gift picker used everywhere (lives, chats, profiles,
// reels, comments).
//
//  · balance with a live count and one-tap top-up
//  · a spotlight that previews the selected gift moving, with what the
//    receiver will see and its price
//  · shelves (All · Sweet · Party · Shine · Legend)
//  · quantity, and in lives a combo button: after sending, tap it again
//    within 3 seconds to keep the streak going (or hold any gift)
//
// The picker never sets a price: it shows GiftType.coins and the server
// charges its own catalogue price.

import 'dart:async';
import 'dart:math' as math;

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../../backend/coins/gift_catalog.dart';
import '../../shared/theme/app_theme.dart';
import 'gift_look.dart';
import 'gift_orb.dart';
import 'gift_particles.dart';

/// Sends [qty] × [gift] once; returns the new coin balance. Throw to show
/// an error. Reuse [requestId] for retries so the server charges once.
typedef GiftSendFn = Future<int> Function(GiftType gift, int qty, String requestId, String message);

/// What was sent when the picker closes after one send.
typedef GiftPickResult = ({GiftType gift, int qty, String requestId});

class GiftPicker extends StatefulWidget {
  const GiftPicker({
    super.key,
    required this.balance,
    required this.onSend,
    required this.onTopUp,
    this.toName,
    this.toAvatar = '',
    this.header,
    this.banner,
    this.combos = false,
    this.allowMessage = false,
    this.initial,
  });

  /// Coins on the server right now.
  final int balance;
  final GiftSendFn onSend;
  final VoidCallback onTopUp;
  final String? toName;
  final String toAvatar;

  /// Extra row under the title (e.g. who on stage receives it).
  final Widget? header;

  /// Optional banner above the spotlight (e.g. a shop deal).
  final Widget? banner;

  /// Live mode: keep the sheet open and offer combos. Otherwise the sheet
  /// closes after one send and returns a [GiftPickResult].
  final bool combos;
  final bool allowMessage;
  final GiftType? initial;

  @override
  State<GiftPicker> createState() => _GiftPickerState();
}

class _GiftPickerState extends State<GiftPicker> with TickerProviderStateMixin {
  late GiftType _gift = widget.initial ?? giftCatalog.first;
  GiftShelf? _shelf; // null = all
  int _qty = 1;
  bool _busy = false;
  String? _msg;
  bool _msgIsError = false;
  bool _showNote = false;
  final _note = TextEditingController();

  // Combos.
  late final AnimationController _comboClock = AnimationController(vsync: this, duration: const Duration(seconds: 3));
  late final AnimationController _ambient = AnimationController(vsync: this, duration: const Duration(milliseconds: 3600));
  Timer? _repeat;
  Timer? _flush;
  int _pendingQty = 0;
  int _combo = 0;
  int _comboBump = 0;
  GiftType? _comboGift;
  int _spentLocal = 0; // coins tapped but not yet confirmed by the server
  int? _serverBalance;

  int get _balance => math.max(0, (_serverBalance ?? widget.balance) - _spentLocal);

  @override
  void didUpdateWidget(GiftPicker old) {
    super.didUpdateWidget(old);
    if (old.balance != widget.balance) _serverBalance = null;
  }

  @override
  void initState() {
    super.initState();
    _comboClock.addStatusListener((s) {
      if (s == AnimationStatus.completed) _endCombo();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The spotlight's drifting sparkles only run when the phone allows motion.
    if (giftCalm(context)) {
      _ambient.stop();
    } else if (!_ambient.isAnimating) {
      _ambient.repeat();
    }
  }

  @override
  void dispose() {
    _repeat?.cancel();
    _flush?.cancel();
    if (_pendingQty > 0) _sendBatch(); // never lose taps when the sheet closes
    _comboClock.dispose();
    _ambient.dispose();
    _note.dispose();
    super.dispose();
  }

  void _say(String? m, {bool error = false}) {
    if (!mounted) return;
    setState(() {
      _msg = m;
      _msgIsError = error;
    });
  }

  String _errorText(Object e) {
    if (e is FirebaseFunctionsException && (e.message ?? '').isNotEmpty) return e.message!;
    if (e is StateError) return e.message;
    return 'Could not send the gift. Try again.';
  }

  // ── single send ──
  Future<void> _send() async {
    final g = _gift;
    final qty = _qty;
    if (_balance < g.coins * qty) {
      HapticFeedback.heavyImpact();
      widget.onTopUp();
      return;
    }
    setState(() => _busy = true);
    _say(null);
    HapticFeedback.mediumImpact();
    final requestId = const Uuid().v4();
    try {
      final bal = await widget.onSend(g, qty, requestId, _note.text.trim());
      if (!mounted) return;
      if (!widget.combos) {
        Navigator.of(context).pop<GiftPickResult>((gift: g, qty: qty, requestId: requestId));
        return;
      }
      setState(() => _serverBalance = bal + _spentLocal);
      _startCombo(g, qty);
    } catch (e) {
      _say(_errorText(e), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ── combos (lives) ──
  void _startCombo(GiftType g, int alreadySent) {
    setState(() {
      _comboGift = g;
      _combo = alreadySent;
      _comboBump++;
    });
    _comboClock.forward(from: 0);
  }

  void _comboTap() {
    final g = _comboGift;
    if (g == null) return;
    final cost = g.coins * _qty;
    if (_balance < cost) {
      HapticFeedback.heavyImpact();
      _say('Out of coins. Top up to keep the streak going.', error: true);
      return;
    }
    HapticFeedback.selectionClick();
    setState(() {
      _spentLocal += cost;
      _pendingQty += _qty;
      _combo += _qty;
      _comboBump++;
    });
    _comboClock.forward(from: 0);
    _flush ??= Timer(const Duration(milliseconds: 650), () {
      _flush = null;
      _sendBatch();
    });
  }

  void _holdStart(GiftType g) {
    if (!widget.combos) return;
    HapticFeedback.mediumImpact();
    setState(() {
      _gift = g;
      if (_comboGift != g) {
        _comboGift = g;
        _combo = 0;
      }
    });
    _comboTap();
    _repeat = Timer.periodic(const Duration(milliseconds: 210), (_) => _comboTap());
  }

  void _holdEnd() {
    _repeat?.cancel();
    _repeat = null;
  }

  void _endCombo() {
    _holdEnd();
    if (_pendingQty > 0) _sendBatch();
    if (mounted) setState(() => _comboGift = null);
  }

  void _sendBatch() {
    final g = _comboGift ?? _gift;
    while (_pendingQty > 0) {
      final q = math.min(_pendingQty, 99);
      _pendingQty -= q;
      final cost = g.coins * q;
      widget
          .onSend(g, q, const Uuid().v4(), '')
          .then(
            (bal) {
              if (!mounted) return;
              setState(() {
                _spentLocal = math.max(0, _spentLocal - cost);
                _serverBalance = bal + _spentLocal;
              });
            },
            onError: (Object e) {
              if (!mounted) return;
              _repeat?.cancel();
              setState(() {
                _spentLocal = math.max(0, _spentLocal - cost);
                _combo = math.max(0, _combo - q);
              });
              _say(_errorText(e), error: true);
            },
          );
    }
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final gifts = _shelf == null
        ? giftCatalog
        : [
            for (final g in giftCatalog)
              if (giftShelf(g) == _shelf) g,
          ];
    final cost = _gift.coins * _qty;
    final enough = _balance >= cost;
    return Padding(
      padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
      child: Container(
        constraints: BoxConstraints(maxHeight: media.size.height * 0.84),
        decoration: BoxDecoration(
          gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [GiftTones.sheetTop, GiftTones.sheetBottom]),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
          border: Border(top: BorderSide(color: GiftTones.blueLight.withValues(alpha: 0.25))),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(colors: [AppColors.brandBlue, AppColors.brandPink]),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(height: 12),
                _titleRow(),
                if (widget.header != null) ...[const SizedBox(height: 10), widget.header!],
                if (widget.banner != null) ...[const SizedBox(height: 10), widget.banner!],
                const SizedBox(height: 12),
                _Spotlight(gift: _gift, ambient: _ambient, qty: _qty),
                const SizedBox(height: 12),
                _ShelfTabs(shelf: _shelf, onPick: (s) => setState(() => _shelf = s)),
                const SizedBox(height: 10),
                Flexible(
                  child: GridView.builder(
                    shrinkWrap: true,
                    padding: const EdgeInsets.only(top: 4, bottom: 4),
                    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 5,
                      mainAxisSpacing: 8,
                      crossAxisSpacing: 7,
                      childAspectRatio: 0.74,
                    ),
                    itemCount: gifts.length,
                    itemBuilder: (_, i) {
                      final g = gifts[i];
                      return _GiftTile(
                        gift: g,
                        selected: g == _gift,
                        affordable: _balance >= g.coins,
                        onTap: () {
                          HapticFeedback.selectionClick();
                          setState(() {
                            _gift = g;
                            if (_comboGift != null && _comboGift != g) _endCombo();
                          });
                        },
                        onHoldStart: widget.combos ? () => _holdStart(g) : null,
                        onHoldEnd: widget.combos ? _holdEnd : null,
                      );
                    },
                  ),
                ),
                if (widget.allowMessage) _noteRow(),
                const SizedBox(height: 10),
                _bottomBar(cost, enough),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 260),
                  child: Padding(
                    key: ValueKey('${_msg ?? ''}$enough'),
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      _msg ??
                          (enough
                              ? (widget.combos ? 'Hold a gift to fire a streak.' : 'They get 80% of it as earnings.')
                              : 'You need ${formatCoins(cost - _balance)} more coins. Tap Top up.'),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: _msgIsError || (!enough && _msg == null) ? GiftTones.pinkLight : GiftTones.textDim,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _titleRow() => Row(
    children: [
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Send a gift',
              style: TextStyle(fontSize: 19, fontWeight: FontWeight.w900, color: GiftTones.text),
            ),
            if (widget.toName != null)
              Text(
                'to ${widget.toName}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: GiftTones.textDim),
              ),
          ],
        ),
      ),
      _BalancePill(balance: _balance, onTopUp: widget.onTopUp),
    ],
  );

  Widget _noteRow() => AnimatedSize(
    duration: const Duration(milliseconds: 220),
    curve: Curves.easeOutCubic,
    child: Padding(
      padding: const EdgeInsets.only(top: 8),
      child: _showNote
          ? TextField(
              controller: _note,
              maxLength: 120,
              autofocus: true,
              style: const TextStyle(fontSize: 14, color: GiftTones.text),
              cursorColor: AppColors.brandPink,
              decoration: InputDecoration(
                isDense: true,
                counterText: '',
                hintText: 'Add a note: it shows big when the gift lands',
                hintStyle: const TextStyle(fontSize: 12.5, color: GiftTones.textFaint),
                filled: true,
                fillColor: GiftTones.tile,
                prefixIcon: const Icon(Icons.edit_note_rounded, color: GiftTones.textDim, size: 20),
                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
              ),
            )
          : Align(
              alignment: Alignment.centerLeft,
              child: GestureDetector(
                onTap: () => setState(() => _showNote = true),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: GiftTones.tile,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: GiftTones.tileBorder),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.edit_note_rounded, size: 18, color: GiftTones.textDim),
                      SizedBox(width: 6),
                      Text(
                        'Add a note',
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: GiftTones.textDim),
                      ),
                    ],
                  ),
                ),
              ),
            ),
    ),
  );

  Widget _bottomBar(int cost, bool enough) {
    final comboOn = widget.combos && _comboGift != null;
    return Row(
      children: [
        Expanded(
          child: _QtyPicker(qty: _qty, onPick: (q) => setState(() => _qty = q)),
        ),
        const SizedBox(width: 10),
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 280),
          transitionBuilder: (c, a) => ScaleTransition(
            scale: a,
            child: FadeTransition(opacity: a, child: c),
          ),
          child: comboOn
              ? _ComboButton(key: const ValueKey('combo'), gift: _comboGift!, count: _combo, bump: _comboBump, clock: _comboClock, onTap: _comboTap)
              : _SendButton(key: const ValueKey('send'), busy: _busy, cost: cost, enough: enough, onTap: _busy ? null : _send),
        ),
      ],
    );
  }
}

class _BalancePill extends StatelessWidget {
  const _BalancePill({required this.balance, required this.onTopUp});
  final int balance;
  final VoidCallback onTopUp;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: () {
      HapticFeedback.lightImpact();
      onTopUp();
    },
    child: Container(
      padding: const EdgeInsets.fromLTRB(8, 5, 5, 5),
      decoration: BoxDecoration(
        color: AppColors.brandWhite.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: GiftTones.tileBorder),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const OneovaCoin(size: 17),
          const SizedBox(width: 6),
          TweenAnimationBuilder<double>(
            tween: Tween(end: balance.toDouble()),
            duration: const Duration(milliseconds: 600),
            curve: Curves.easeOutCubic,
            builder: (_, v, _) => Text(
              formatCoins(v.round()),
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w900, color: GiftTones.text, fontFeatures: [FontFeature.tabularFigures()]),
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              gradient: const LinearGradient(colors: [AppColors.brandPink, AppColors.brandBlue]),
              borderRadius: BorderRadius.circular(999),
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.add_rounded, size: 14, color: AppColors.brandWhite),
                SizedBox(width: 2),
                Text(
                  'Top up',
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w900, color: AppColors.brandWhite),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

/// The selected gift, alive: orb, its particles looping, name, price and
/// what the receiver will see.
class _Spotlight extends StatelessWidget {
  const _Spotlight({required this.gift, required this.ambient, required this.qty});
  final GiftType gift;
  final Animation<double> ambient;
  final int qty;

  @override
  Widget build(BuildContext context) {
    final look = giftLook(gift);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeOutCubic,
      height: 100,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [look.deep.withValues(alpha: 0.9), GiftTones.tile, look.mid.withValues(alpha: 0.25)],
        ),
        border: Border.all(color: look.light.withValues(alpha: 0.28)),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(22),
        child: Stack(
          children: [
            if (!giftCalm(context))
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: 118,
                child: GiftParticleField(
                key: ValueKey('amb_${gift.id}'),
                gift: gift,
                progress: ambient,
                loop: true,
                density: 0.4,
                scale: 0.55,
                origin: Alignment.center,
              ),
            ),
            Row(
              children: [
                SizedBox(
                  width: 118,
                  child: Center(
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 380),
                      transitionBuilder: (c, a) => ScaleTransition(
                        scale: CurvedAnimation(parent: a, curve: Curves.easeOutBack),
                        child: FadeTransition(opacity: a, child: c),
                      ),
                      child: GiftOrb(key: ValueKey(gift.id), gift: gift, size: 82, animate: true),
                    ),
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(0, 10, 12, 10),
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 260),
                      layoutBuilder: (c, prev) => Stack(alignment: Alignment.centerLeft, children: [...prev, ?c]),
                      child: Column(
                        key: ValueKey(gift.id),
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Row(
                            children: [
                              _ShelfChip(gift: gift, look: look),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  giftShowLabel(gift),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: look.light),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 3),
                          Text(
                            gift.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: GiftTones.text),
                          ),
                          Text(
                            look.tagline,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: GiftTones.textDim),
                          ),
                          const SizedBox(height: 3),
                          Row(
                            children: [
                              const OneovaCoin(size: 15),
                              const SizedBox(width: 5),
                              Text(
                                formatCoins(gift.coins),
                                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w900, color: GiftTones.text),
                              ),
                              if (qty > 1)
                                Text(
                                  '  ×$qty = ${formatCoins(gift.coins * qty)}',
                                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: GiftTones.textDim),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ShelfChip extends StatelessWidget {
  const _ShelfChip({required this.gift, required this.look});
  final GiftType gift;
  final GiftLook look;

  @override
  Widget build(BuildContext context) {
    final s = giftShelf(gift);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        gradient: s == GiftShelf.legend ? const LinearGradient(colors: [AppColors.brandPink, AppColors.brandBlue]) : null,
        color: s == GiftShelf.legend ? null : look.mid.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(s.icon, size: 11, color: AppColors.brandWhite),
          const SizedBox(width: 3),
          Text(
            s.label.toUpperCase(),
            style: const TextStyle(fontSize: 9.5, letterSpacing: 0.8, fontWeight: FontWeight.w900, color: AppColors.brandWhite),
          ),
        ],
      ),
    );
  }
}

class _ShelfTabs extends StatelessWidget {
  const _ShelfTabs({required this.shelf, required this.onPick});
  final GiftShelf? shelf;
  final ValueChanged<GiftShelf?> onPick;

  @override
  Widget build(BuildContext context) {
    final items = <(GiftShelf?, String)>[(null, 'All'), for (final s in GiftShelf.values) (s, s.label)];
    return SizedBox(
      height: 34,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          for (final (s, label) in items)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: GestureDetector(
                onTap: () {
                  HapticFeedback.selectionClick();
                  onPick(s);
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 240),
                  curve: Curves.easeOutCubic,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    gradient: shelf == s ? const LinearGradient(colors: [AppColors.brandBlue, AppColors.brandPink]) : null,
                    color: shelf == s ? null : AppColors.brandWhite.withValues(alpha: 0.05),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: shelf == s ? AppColors.brandWhite.withValues(alpha: 0.0) : GiftTones.tileBorder),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (s != null) ...[
                        Icon(s.icon, size: 13, color: shelf == s ? AppColors.brandWhite : GiftTones.textDim),
                        const SizedBox(width: 5),
                      ],
                      Text(
                        label,
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: shelf == s ? AppColors.brandWhite : GiftTones.textDim),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _GiftTile extends StatefulWidget {
  const _GiftTile({required this.gift, required this.selected, required this.affordable, required this.onTap, this.onHoldStart, this.onHoldEnd});

  final GiftType gift;
  final bool selected;
  final bool affordable;
  final VoidCallback onTap;
  final VoidCallback? onHoldStart;
  final VoidCallback? onHoldEnd;

  @override
  State<_GiftTile> createState() => _GiftTileState();
}

class _GiftTileState extends State<_GiftTile> {
  bool _down = false;

  void _press(bool v) {
    if (_down != v) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) {
    final gift = widget.gift;
    final selected = widget.selected;
    final affordable = widget.affordable;
    final look = giftLook(gift);
    final legend = gift.tier >= 3;
    return Listener(
      // Instant press feedback, before the tap is even recognised.
      onPointerDown: (_) => _press(true),
      onPointerUp: (_) => _press(false),
      onPointerCancel: (_) => _press(false),
      child: GestureDetector(
        onTap: widget.onTap,
        onLongPressStart: widget.onHoldStart == null ? null : (_) => widget.onHoldStart!(),
        onLongPressEnd: widget.onHoldEnd == null ? null : (_) => widget.onHoldEnd!(),
        child: AnimatedScale(
          scale: _down ? 0.9 : (selected ? 1.05 : 1),
          duration: Duration(milliseconds: _down ? 70 : 220),
          curve: _down ? Curves.easeOut : Curves.easeOutBack,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 260),
            padding: const EdgeInsets.all(1.6),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              gradient: selected
                  ? LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [look.light, AppColors.brandPink, AppColors.brandBlue],
                    )
                  : legend
                  ? LinearGradient(colors: [AppColors.brandPink.withValues(alpha: 0.45), AppColors.brandBlue.withValues(alpha: 0.45)])
                  : null,
              color: selected || legend ? null : GiftTones.tileBorder,
              boxShadow: selected ? [BoxShadow(color: look.mid.withValues(alpha: 0.4), blurRadius: 16)] : null,
            ),
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14.4),
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [selected ? Color.lerp(GiftTones.tile, look.deep, 0.5)! : GiftTones.tile, GiftTones.sheetBottom],
                ),
              ),
              child: Stack(
                children: [
                  Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Opacity(
                        opacity: affordable ? 1 : 0.55,
                        child: GiftOrb(gift: gift, size: 40, animate: selected, glow: selected ? 1 : 0.45),
                      ),
                      const SizedBox(height: 4),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            gift.label,
                            maxLines: 1,
                            style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: selected ? AppColors.brandWhite : GiftTones.text),
                          ),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const OneovaCoin(size: 10),
                          const SizedBox(width: 3),
                          Text(
                            formatCoins(gift.coins),
                            style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: GiftTones.textDim),
                          ),
                        ],
                      ),
                    ],
                  ),
                  if (legend) const Positioned(top: 4, right: 5, child: Icon(Icons.auto_awesome_rounded, size: 10, color: AppColors.brandPink)),
                  if (gift.heritage)
                    Positioned(
                      top: 5,
                      left: 5,
                      child: Container(
                        width: 6,
                        height: 6,
                        decoration: const BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: LinearGradient(colors: [AppColors.brandPink, AppColors.brandBlue]),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _QtyPicker extends StatelessWidget {
  const _QtyPicker({required this.qty, required this.onPick});
  final int qty;
  final ValueChanged<int> onPick;
  static const _options = [1, 5, 10, 25, 99];

  @override
  Widget build(BuildContext context) => Container(
    height: 46,
    padding: const EdgeInsets.all(4),
    decoration: BoxDecoration(
      color: AppColors.brandWhite.withValues(alpha: 0.05),
      borderRadius: BorderRadius.circular(999),
      border: Border.all(color: GiftTones.tileBorder),
    ),
    child: LayoutBuilder(
      builder: (_, box) {
        final w = box.maxWidth / _options.length;
        final i = _options.indexOf(qty).clamp(0, _options.length - 1);
        return Stack(
          children: [
            AnimatedPositioned(
              duration: const Duration(milliseconds: 260),
              curve: Curves.easeOutCubic,
              left: w * i,
              top: 0,
              bottom: 0,
              width: w,
              child: Container(
                decoration: BoxDecoration(
                  color: AppColors.brandBlue,
                  borderRadius: BorderRadius.circular(999),
                  boxShadow: [BoxShadow(color: AppColors.brandBlue.withValues(alpha: 0.45), blurRadius: 10)],
                ),
              ),
            ),
            Row(
              children: [
                for (final q in _options)
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        onPick(q);
                      },
                      child: Center(
                        child: Text(
                          '×$q',
                          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w900, color: q == qty ? AppColors.brandWhite : GiftTones.textDim),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        );
      },
    ),
  );
}

class _SendButton extends StatelessWidget {
  const _SendButton({super.key, required this.busy, required this.cost, required this.enough, required this.onTap});
  final bool busy;
  final int cost;
  final bool enough;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      height: 46,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      decoration: BoxDecoration(
        gradient: enough ? const LinearGradient(colors: [AppColors.brandBlue, AppColors.brandPink]) : null,
        color: enough ? null : AppColors.brandWhite.withValues(alpha: 0.06),
        border: enough ? null : Border.all(color: AppColors.brandPink),
        borderRadius: BorderRadius.circular(999),
        boxShadow: enough ? [BoxShadow(color: AppColors.brandPink.withValues(alpha: 0.35), blurRadius: 16, offset: const Offset(0, 4))] : null,
      ),
      alignment: Alignment.center,
      child: busy
          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2.2, color: AppColors.brandWhite))
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(enough ? Icons.send_rounded : Icons.add_circle_outline_rounded, size: 17, color: AppColors.brandWhite),
                const SizedBox(width: 7),
                Text(
                  enough ? 'Send' : 'Top up',
                  style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w900, color: AppColors.brandWhite),
                ),
                if (enough) ...[
                  const SizedBox(width: 8),
                  const OneovaCoin(size: 14),
                  const SizedBox(width: 4),
                  Text(
                    formatCoins(cost),
                    style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: AppColors.brandWhite),
                  ),
                ],
              ],
            ),
    ),
  );
}

/// After a send in a live: a round button with a 3-second ring. Each tap
/// adds to the streak and restarts the ring.
class _ComboButton extends StatelessWidget {
  const _ComboButton({super.key, required this.gift, required this.count, required this.bump, required this.clock, required this.onTap});
  final GiftType gift;
  final int count;
  final int bump;
  final Animation<double> clock;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final look = giftLook(gift);
    return GestureDetector(
      onTap: onTap,
      child: SizedBox(
        width: 132,
        height: 46,
        child: Stack(
          alignment: Alignment.center,
          children: [
            AnimatedBuilder(
              animation: clock,
              builder: (_, _) => CustomPaint(
                size: const Size(132, 46),
                painter: _RingPainter(left: 1 - clock.value, look: look),
              ),
            ),
            TweenAnimationBuilder<double>(
              key: ValueKey(bump),
              tween: Tween(begin: 0, end: 1),
              duration: const Duration(milliseconds: 360),
              builder: (_, t, child) => Transform.scale(scale: 1 + (1 - Curves.easeOutBack.transform(t)) * 0.25, child: child),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  GiftOrb(gift: gift, size: 30, glow: 0),
                  const SizedBox(width: 4),
                  Text(
                    '×$count',
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900, fontStyle: FontStyle.italic, color: AppColors.brandWhite),
                  ),
                  const SizedBox(width: 6),
                  const Text(
                    'TAP',
                    style: TextStyle(fontSize: 10, letterSpacing: 1.2, fontWeight: FontWeight.w900, color: AppColors.brandWhite),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter({required this.left, required this.look});
  final double left;
  final GiftLook look;

  @override
  void paint(Canvas canvas, Size size) {
    final r = RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(size.height / 2));
    canvas.drawRRect(r, Paint()..shader = LinearGradient(colors: [AppColors.brandPink, look.mid]).createShader(Offset.zero & size));
    // Remaining time as a bright track that shrinks.
    final path = Path()..addRRect(r.deflate(1.5));
    final metric = path.computeMetrics().first;
    final part = metric.extractPath(0, metric.length * left);
    canvas.drawPath(
      part,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round
        ..color = AppColors.brandWhite.withValues(alpha: 0.9),
    );
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.left != left || old.look != look;
}
