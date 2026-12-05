import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:file_picker/file_picker.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:path_provider/path_provider.dart';
import 'package:qr/qr.dart';
import 'package:share_plus/share_plus.dart';

import '../../backend/pay/oneova_pay_service.dart';
import '../../shared/theme/app_theme.dart';
import '../cards/oneova_cards_screen.dart' show showPhoneSetup;
import '../security/payment_device_service.dart';

/// One Oneova account for money: send to an @name or an Oneova code, ask
/// someone for money, answer requests, and share your own code. The server
/// (functions/src/pay/send.ts) fixes every payment; the phone only approves it
/// with face or fingerprint. Plan: docs/payments/SEND.md.

String _err(Object e) {
  final m = (e as dynamic).message;
  return m is String && m.isNotEmpty ? m : 'Something went wrong. Try again.';
}

void _toast(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text), behavior: SnackBarBehavior.floating));

/// Reads an Oneova pay file (a small text file holding a code).
Future<String?> pickPayFile() async {
  final f = await FilePicker.pickFile(type: FileType.any);
  if (f == null) return null;
  final bytes = await f.readAsBytes();
  if (bytes.length > 4096) return null;
  final text = utf8.decode(bytes, allowMalformed: true);
  final m = RegExp(r'OV1\.[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+').firstMatch(text);
  return m?.group(0);
}

PreferredSizeWidget _bar(BuildContext context, String title, {List<Widget>? actions}) => AppBar(
      backgroundColor: context.bg,
      elevation: 0,
      surfaceTintColor: Colors.transparent,
      leading: IconButton(
        tooltip: 'Back',
        icon: Icon(Icons.arrow_back_rounded, color: context.textPrimary),
        onPressed: () => context.canPop() ? context.pop() : context.go('/hub/wallet'),
      ),
      title: Text(title, style: GoogleFonts.inter(color: context.textPrimary, fontWeight: FontWeight.w800)),
      actions: actions,
    );

InputDecoration _field(BuildContext context, String hint, {Widget? prefix, Widget? suffix, String? prefixText}) => InputDecoration(
      hintText: hint,
      prefixIcon: prefix,
      prefixText: prefixText,
      suffixIcon: suffix,
      filled: true,
      fillColor: context.surface,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: context.border)),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: context.border)),
      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: const BorderSide(color: AppColors.brandBlue, width: 1.6)),
    );

ButtonStyle _primary({Color color = AppColors.brandBlue}) => FilledButton.styleFrom(
      backgroundColor: color,
      padding: const EdgeInsets.symmetric(vertical: 16),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      textStyle: GoogleFonts.inter(fontWeight: FontWeight.w800, fontSize: 16),
    );

class _PersonCard extends StatelessWidget {
  const _PersonCard({required this.person, this.trailing});
  final PayPerson person;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final photo = person.photo ?? '';
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: context.surface, borderRadius: BorderRadius.circular(18), border: Border.all(color: context.border)),
      child: Row(children: [
        CircleAvatar(
          radius: 24,
          backgroundColor: AppColors.brandBlue.withValues(alpha: 0.15),
          backgroundImage: photo.startsWith('http') ? NetworkImage(photo) : null,
          child: photo.startsWith('http')
              ? null
              : Text(person.name.isEmpty ? '?' : person.name.characters.first.toUpperCase(),
                  style: GoogleFonts.inter(color: AppColors.brandBlue, fontWeight: FontWeight.w900, fontSize: 18)),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Flexible(
                child: Text(person.name.isEmpty ? 'Oneova member' : person.name,
                    maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.inter(color: context.textPrimary, fontWeight: FontWeight.w800, fontSize: 16)),
              ),
              if (person.verified) ...[
                const SizedBox(width: 4),
                const Icon(Icons.verified_rounded, size: 17, color: AppColors.brandBlue),
              ],
            ]),
            if ((person.handle ?? '').isNotEmpty)
              Text('@${person.handle}', style: GoogleFonts.inter(color: context.textMuted, fontSize: 13)),
          ]),
        ),
        ?trailing,
      ]),
    );
  }
}

// ───────────────────────────── Send ─────────────────────────────

class SendMoneyScreen extends ConsumerStatefulWidget {
  const SendMoneyScreen({super.key, this.to, this.requestId});

  /// @name, Oneova code or link, when opened from a scan or a link.
  final String? to;

  /// Paying a money request: who and how much come from the request.
  final String? requestId;

  @override
  ConsumerState<SendMoneyScreen> createState() => _SendMoneyScreenState();
}

class _SendMoneyScreenState extends ConsumerState<SendMoneyScreen> {
  late final _to = TextEditingController(text: widget.to ?? '');
  final _amount = TextEditingController();
  final _note = TextEditingController();
  PayPerson? _person;
  String? _lookupError;
  bool _looking = false;
  bool _busy = false;
  bool _done = false;
  SendDraft? _sent;

  OneovaPayService get _svc => ref.read(oneovaPayServiceProvider);

  @override
  void initState() {
    super.initState();
    if (widget.requestId != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _send());
    } else if ((widget.to ?? '').isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _lookup());
    }
  }

  @override
  void dispose() {
    _to.dispose();
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _lookup() async {
    final to = _to.text.trim();
    if (to.isEmpty) return;
    setState(() {
      _looking = true;
      _lookupError = null;
      _person = null;
    });
    try {
      final p = await _svc.resolve(to);
      if (mounted) setState(() => _person = p);
    } catch (e) {
      if (mounted) setState(() => _lookupError = _err(e));
    } finally {
      if (mounted) setState(() => _looking = false);
    }
  }

  Future<void> _openFile() async {
    final code = await pickPayFile();
    if (!mounted) return;
    if (code == null) {
      _toast(context, 'That file has no Oneova code.');
      return;
    }
    _to.text = code;
    await _lookup();
  }

  Future<void> _send() async {
    setState(() => _busy = true);
    try {
      final draft = widget.requestId != null
          ? await _svc.prepareSend(requestId: widget.requestId)
          : await _svc.prepareSend(
              to: _to.text.trim(),
              amount: num.tryParse(_amount.text.replaceAll(',', '').trim()),
              note: _note.text.trim().isEmpty ? null : _note.text.trim(),
            );
      if (!mounted) return;
      final go = await showModalBottomSheet<bool>(
        context: context,
        backgroundColor: Colors.transparent,
        isScrollControlled: true,
        builder: (_) => _ConfirmSendSheet(draft: draft),
      );
      if (go != true || !mounted) return;
      final ({String deviceId, String signature}) ok;
      try {
        ok = await PaymentDeviceService.instance.approve(
          draft.payload,
          title: 'Send ${formatMinor(draft.amountMinor, draft.currency)}',
          subtitle: 'to ${draft.to.name}',
        );
      } on StateError {
        if (mounted) await showPhoneSetup(context);
        return;
      }
      await _svc.confirmSend(sendId: draft.sendId, deviceId: ok.deviceId, signature: ok.signature);
      HapticFeedback.heavyImpact();
      if (mounted) {
        setState(() {
          _sent = draft;
          _done = true;
        });
      }
    } catch (e) {
      if (mounted) _toast(context, _err(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_done && _sent != null) return _SentScreen(draft: _sent!);
    final paying = widget.requestId != null;
    return Scaffold(
      backgroundColor: context.bg,
      appBar: _bar(context, paying ? 'Pay a request' : 'Send money', actions: [
        IconButton(
          tooltip: 'Scan a code',
          icon: Icon(Icons.qr_code_scanner_rounded, color: context.textPrimary),
          onPressed: () => context.push('/wallet/scan'),
        ),
      ]),
      body: paying
          ? Center(
              child: _busy
                  ? const CircularProgressIndicator(color: AppColors.brandBlue)
                  : FilledButton(onPressed: _send, style: _primary(), child: const Text('Review the payment')),
            )
          : ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 32), children: [
              Text('To', style: GoogleFonts.inter(color: context.textPrimary, fontWeight: FontWeight.w800, fontSize: 15)),
              const SizedBox(height: 8),
              TextField(
                controller: _to,
                autocorrect: false,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _lookup(),
                onChanged: (_) {
                  if (_person != null || _lookupError != null) {
                    setState(() {
                      _person = null;
                      _lookupError = null;
                    });
                  }
                },
                decoration: _field(
                  context,
                  '@name or Oneova code',
                  prefix: const Icon(Icons.alternate_email_rounded, color: AppColors.brandBlue),
                  suffix: _looking
                      ? const Padding(padding: EdgeInsets.all(14), child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)))
                      : IconButton(tooltip: 'Find', icon: const Icon(Icons.arrow_forward_rounded), onPressed: _lookup),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(spacing: 8, children: [
                ActionChip(
                  avatar: const Icon(Icons.qr_code_scanner_rounded, size: 18, color: AppColors.brandBlue),
                  label: const Text('Scan a code'),
                  onPressed: () => context.push('/wallet/scan'),
                ),
                ActionChip(
                  avatar: const Icon(Icons.file_open_rounded, size: 18, color: AppColors.brandBlue),
                  label: const Text('Open a pay file'),
                  onPressed: _openFile,
                ),
              ]),
              if (_lookupError != null) ...[
                const SizedBox(height: 10),
                Text(_lookupError!, style: GoogleFonts.inter(color: AppColors.brandPink, fontWeight: FontWeight.w600)),
              ],
              if (_person != null) ...[
                const SizedBox(height: 14),
                _PersonCard(person: _person!, trailing: const Icon(Icons.check_circle_rounded, color: AppColors.brandBlue)),
                const SizedBox(height: 20),
                Text('Amount', style: GoogleFonts.inter(color: context.textPrimary, fontWeight: FontWeight.w800, fontSize: 15)),
                const SizedBox(height: 8),
                TextField(
                  controller: _amount,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  style: GoogleFonts.inter(fontSize: 22, fontWeight: FontWeight.w800, color: context.textPrimary),
                  onChanged: (_) => setState(() {}),
                  decoration: _field(context, '0'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _note,
                  maxLength: 120,
                  decoration: _field(context, 'What it’s for (optional)', prefix: const Icon(Icons.edit_note_rounded)),
                ),
                const SizedBox(height: 8),
                FilledButton.icon(
                  onPressed: _busy || (num.tryParse(_amount.text.replaceAll(',', '').trim()) ?? 0) <= 0 ? null : _send,
                  icon: _busy
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.send_rounded),
                  label: const Text('Continue'),
                  style: _primary(),
                ),
                const SizedBox(height: 10),
                Text('You’ll see the exact amount, then approve with your face or fingerprint.',
                    textAlign: TextAlign.center, style: GoogleFonts.inter(color: context.textMuted, fontSize: 12.5)),
              ],
            ]),
    );
  }
}

class _ConfirmSendSheet extends StatelessWidget {
  const _ConfirmSendSheet({required this.draft});
  final SendDraft draft;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.fromLTRB(20, 12, 20, 20 + MediaQuery.of(context).viewPadding.bottom),
      decoration: BoxDecoration(color: context.bg, borderRadius: const BorderRadius.vertical(top: Radius.circular(26))),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: context.border, borderRadius: BorderRadius.circular(4)))),
        const SizedBox(height: 18),
        Text('You send', textAlign: TextAlign.center, style: GoogleFonts.inter(color: context.textMuted, fontWeight: FontWeight.w600)),
        Text(formatMinor(draft.amountMinor, draft.currency),
            textAlign: TextAlign.center, style: GoogleFonts.inter(color: context.textPrimary, fontWeight: FontWeight.w900, fontSize: 34)),
        if (draft.otherCurrency && draft.receiveMinor != null) ...[
          const SizedBox(height: 4),
          Text('They get ${formatMinor(draft.receiveMinor!, draft.receiveCurrency!)}',
              textAlign: TextAlign.center, style: GoogleFonts.inter(color: AppColors.brandBlue, fontWeight: FontWeight.w800, fontSize: 16)),
          if (draft.rate != null)
            Text('1 ${draft.currency} = ${draft.rate} ${draft.receiveCurrency}',
                textAlign: TextAlign.center, style: GoogleFonts.inter(color: context.textMuted, fontSize: 12.5)),
        ],
        const SizedBox(height: 16),
        _PersonCard(person: draft.to),
        if ((draft.note ?? '').isNotEmpty) ...[
          const SizedBox(height: 10),
          Text('“${draft.note}”', textAlign: TextAlign.center, style: GoogleFonts.inter(color: context.textSecondary, fontStyle: FontStyle.italic)),
        ],
        if (draft.testMoney) ...[
          const SizedBox(height: 12),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            const Icon(Icons.science_rounded, size: 16, color: AppColors.brandPink),
            const SizedBox(width: 6),
            Text('Test money: no real money moves', style: GoogleFonts.inter(color: AppColors.brandPink, fontWeight: FontWeight.w700, fontSize: 12.5)),
          ]),
        ],
        const SizedBox(height: 18),
        FilledButton.icon(
          onPressed: () => Navigator.pop(context, true),
          icon: const Icon(Icons.fingerprint_rounded),
          label: const Text('Approve and send'),
          style: _primary(),
        ),
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
      ]),
    );
  }
}

class _SentScreen extends StatelessWidget {
  const _SentScreen({required this.draft});
  final SendDraft draft;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.bg,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(children: [
            const Spacer(),
            TweenAnimationBuilder<double>(
              tween: Tween(begin: 0.6, end: 1),
              duration: const Duration(milliseconds: 450),
              curve: Curves.easeOutBack,
              builder: (_, v, child) => Transform.scale(scale: v, child: child),
              child: Container(
                width: 96,
                height: 96,
                decoration: const BoxDecoration(shape: BoxShape.circle, color: AppColors.brandBlue),
                child: const Icon(Icons.check_rounded, color: Colors.white, size: 56),
              ),
            ),
            const SizedBox(height: 22),
            Text('Sent', style: GoogleFonts.inter(color: context.textPrimary, fontWeight: FontWeight.w900, fontSize: 26)),
            const SizedBox(height: 6),
            Text('${formatMinor(draft.amountMinor, draft.currency)} to ${draft.to.name}',
                textAlign: TextAlign.center, style: GoogleFonts.inter(color: context.textSecondary, fontSize: 16)),
            const Spacer(),
            FilledButton(
              onPressed: () => context.canPop() ? context.pop() : context.go('/hub/wallet'),
              style: _primary(),
              child: const SizedBox(width: double.infinity, child: Center(child: Text('Done'))),
            ),
          ]),
        ),
      ),
    );
  }
}

// ───────────────────────────── Request ─────────────────────────────

class RequestMoneyScreen extends ConsumerStatefulWidget {
  const RequestMoneyScreen({super.key});

  @override
  ConsumerState<RequestMoneyScreen> createState() => _RequestMoneyScreenState();
}

class _RequestMoneyScreenState extends ConsumerState<RequestMoneyScreen> {
  final _from = TextEditingController();
  final _amount = TextEditingController();
  final _note = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _from.dispose();
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _ask() async {
    final amount = num.tryParse(_amount.text.replaceAll(',', '').trim());
    if (_from.text.trim().isEmpty || amount == null || amount <= 0) {
      _toast(context, 'Enter who to ask and an amount.');
      return;
    }
    setState(() => _busy = true);
    try {
      await ref.read(oneovaPayServiceProvider).requestMoney(
            from: _from.text.trim(),
            amount: amount,
            note: _note.text.trim().isEmpty ? null : _note.text.trim(),
          );
      HapticFeedback.mediumImpact();
      if (!mounted) return;
      _toast(context, 'Request sent. They’ll get a notification.');
      context.pushReplacement('/wallet/requests');
    } catch (e) {
      if (mounted) _toast(context, _err(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.bg,
      appBar: _bar(context, 'Request money', actions: [
        TextButton(onPressed: () => context.push('/wallet/requests'), child: const Text('My requests')),
      ]),
      body: ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 32), children: [
        TextField(controller: _from, autocorrect: false, decoration: _field(context, 'Ask @name', prefix: const Icon(Icons.alternate_email_rounded, color: AppColors.brandBlue))),
        const SizedBox(height: 12),
        TextField(
          controller: _amount,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          style: GoogleFonts.inter(fontSize: 22, fontWeight: FontWeight.w800, color: context.textPrimary),
          decoration: _field(context, 'Amount'),
        ),
        const SizedBox(height: 12),
        TextField(controller: _note, maxLength: 120, decoration: _field(context, 'What it’s for (optional)', prefix: const Icon(Icons.edit_note_rounded))),
        const SizedBox(height: 8),
        FilledButton.icon(
          onPressed: _busy ? null : _ask,
          icon: const Icon(Icons.download_rounded),
          label: const Text('Send request'),
          style: _primary(),
        ),
        const SizedBox(height: 18),
        OutlinedButton.icon(
          onPressed: () => context.push('/wallet/code'),
          icon: const Icon(Icons.qr_code_2_rounded),
          label: const Text('Or show your Oneova code'),
          style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18))),
        ),
      ]),
    );
  }
}

// ───────────────────────────── Requests list ─────────────────────────────

class MoneyRequestsScreen extends ConsumerWidget {
  const MoneyRequestsScreen({super.key});

  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>> _watch(String field, String uid) => FirebaseFirestore.instance
      .collection('pay_requests')
      .where(field, isEqualTo: uid)
      .limit(60)
      .snapshots()
      .map((s) {
        final docs = s.docs.toList();
        int t(QueryDocumentSnapshot<Map<String, dynamic>> d) => (d.data()['createdAt'] as Timestamp?)?.millisecondsSinceEpoch ?? 0;
        docs.sort((a, b) => t(b).compareTo(t(a)));
        return docs;
      });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        backgroundColor: context.bg,
        appBar: AppBar(
          backgroundColor: context.bg,
          elevation: 0,
          leading: IconButton(icon: Icon(Icons.arrow_back_rounded, color: context.textPrimary), onPressed: () => context.canPop() ? context.pop() : context.go('/hub/wallet')),
          title: Text('Money requests', style: GoogleFonts.inter(color: context.textPrimary, fontWeight: FontWeight.w800)),
          actions: [IconButton(tooltip: 'New request', icon: const Icon(Icons.add_rounded), onPressed: () => context.push('/wallet/request'))],
          bottom: TabBar(
            labelColor: context.textPrimary,
            unselectedLabelColor: context.textMuted,
            indicatorColor: AppColors.brandBlue,
            tabs: const [Tab(text: 'To pay'), Tab(text: 'I asked')],
          ),
        ),
        body: TabBarView(children: [
          _RequestList(stream: _watch('payerUid', uid), incoming: true),
          _RequestList(stream: _watch('requesterUid', uid), incoming: false),
        ]),
      ),
    );
  }
}

class _RequestList extends ConsumerWidget {
  const _RequestList({required this.stream, required this.incoming});
  final Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>> stream;
  final bool incoming;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return StreamBuilder<List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
      stream: stream,
      builder: (context, snap) {
        if (snap.hasError) return Center(child: Text('Couldn’t load requests.', style: GoogleFonts.inter(color: context.textMuted)));
        if (!snap.hasData) return const Center(child: CircularProgressIndicator(color: AppColors.brandBlue));
        final docs = snap.data!;
        if (docs.isEmpty) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Text(incoming ? 'No one has asked you for money.' : 'You haven’t asked anyone yet.',
                  textAlign: TextAlign.center, style: GoogleFonts.inter(color: context.textMuted, fontSize: 15)),
            ),
          );
        }
        return ListView.separated(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
          itemCount: docs.length,
          separatorBuilder: (_, _) => const SizedBox(height: 10),
          itemBuilder: (context, i) => _RequestTile(doc: docs[i], incoming: incoming),
        );
      },
    );
  }
}

class _RequestTile extends ConsumerStatefulWidget {
  const _RequestTile({required this.doc, required this.incoming});
  final QueryDocumentSnapshot<Map<String, dynamic>> doc;
  final bool incoming;

  @override
  ConsumerState<_RequestTile> createState() => _RequestTileState();
}

class _RequestTileState extends ConsumerState<_RequestTile> {
  bool _busy = false;

  Future<void> _decline() async {
    setState(() => _busy = true);
    try {
      await ref.read(oneovaPayServiceProvider).declineRequest(widget.doc.id);
    } catch (e) {
      if (mounted) _toast(context, _err(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.doc.data();
    final other = '${widget.incoming ? d['requesterUid'] : d['payerUid']}';
    final status = '${d['status'] ?? 'open'}';
    final open = status == 'open';
    final amount = formatMinor((d['amountMinor'] as num?)?.toInt() ?? 0, '${d['currency'] ?? ''}');
    final note = '${d['note'] ?? ''}';
    final label = switch (status) { 'paid' => 'Paid', 'declined' => 'Declined', 'cancelled' => 'Cancelled', _ => 'Waiting' };
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: context.surface, borderRadius: BorderRadius.circular(18), border: Border.all(color: context.border)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
              stream: FirebaseFirestore.instance.doc('users/$other').snapshots(),
              builder: (context, s) {
                final u = s.data?.data();
                final name = '${u?['displayName'] ?? u?['fullName'] ?? ''}';
                final handle = '${u?['username'] ?? u?['handle'] ?? ''}';
                return Text(
                  widget.incoming ? '${name.isEmpty ? '@$handle' : name} asks you' : 'You asked ${name.isEmpty ? '@$handle' : name}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.inter(color: context.textPrimary, fontWeight: FontWeight.w700),
                );
              },
            ),
          ),
          Text(amount, style: GoogleFonts.inter(color: context.textPrimary, fontWeight: FontWeight.w900, fontSize: 16)),
        ]),
        if (note.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text('“$note”', style: GoogleFonts.inter(color: context.textSecondary, fontSize: 13)),
        ],
        const SizedBox(height: 8),
        Row(children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: (open ? AppColors.brandPink : AppColors.brandBlue).withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(label, style: GoogleFonts.inter(color: open ? AppColors.brandPink : AppColors.brandBlue, fontWeight: FontWeight.w700, fontSize: 12)),
          ),
          const Spacer(),
          if (open && !_busy) ...[
            TextButton(onPressed: _decline, child: Text(widget.incoming ? 'Decline' : 'Cancel')),
            if (widget.incoming)
              FilledButton(
                onPressed: () => context.push('/wallet/send?request=${widget.doc.id}'),
                style: FilledButton.styleFrom(backgroundColor: AppColors.brandBlue),
                child: const Text('Pay'),
              ),
          ],
          if (_busy) const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
        ]),
      ]),
    );
  }
}

// ───────────────────────────── My code ─────────────────────────────

class MyPayCodeScreen extends ConsumerStatefulWidget {
  const MyPayCodeScreen({super.key});

  @override
  ConsumerState<MyPayCodeScreen> createState() => _MyPayCodeScreenState();
}

class _MyPayCodeScreenState extends ConsumerState<MyPayCodeScreen> {
  late Future<({String code, String link})> _code = ref.read(oneovaPayServiceProvider).myCode();

  Future<void> _renew() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Make a new code?'),
        content: const Text('Your old code, link and pay file stop working everywhere at once. Use this if someone you don’t trust has your code.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep it')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('New code')),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    setState(() => _code = ref.read(oneovaPayServiceProvider).myCode(renew: true));
  }

  Future<void> _shareFile(String code, String link) async {
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}/my-oneova-pay.oneova');
    await f.writeAsString('Oneova Pay\n$code\n$link\n');
    await SharePlus.instance.share(ShareParams(files: [XFile(f.path, mimeType: 'text/plain')], text: 'Pay me with Oneova: $link'));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.bg,
      appBar: _bar(context, 'My Oneova code', actions: [
        IconButton(tooltip: 'Make a new code', icon: Icon(Icons.autorenew_rounded, color: context.textPrimary), onPressed: _renew),
      ]),
      body: FutureBuilder<({String code, String link})>(
        future: _code,
        builder: (context, snap) {
          if (snap.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Text(_err(snap.error!), textAlign: TextAlign.center, style: GoogleFonts.inter(color: context.textSecondary, fontSize: 15)),
              ),
            );
          }
          if (!snap.hasData) return const Center(child: CircularProgressIndicator(color: AppColors.brandBlue));
          final c = snap.data!;
          return ListView(padding: const EdgeInsets.fromLTRB(24, 12, 24, 32), children: [
            Center(
              child: Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(28),
                  boxShadow: [BoxShadow(color: AppColors.brandBlue.withValues(alpha: 0.25), blurRadius: 30, offset: const Offset(0, 12))],
                ),
                child: SizedBox(width: 230, height: 230, child: CustomPaint(painter: _QrPainter(c.link))),
              ),
            ),
            const SizedBox(height: 18),
            Text('Anyone with Oneova can scan this to pay you.',
                textAlign: TextAlign.center, style: GoogleFonts.inter(color: context.textPrimary, fontWeight: FontWeight.w700, fontSize: 15)),
            const SizedBox(height: 4),
            Text('It holds no money, password or personal details, and it can’t be faked.',
                textAlign: TextAlign.center, style: GoogleFonts.inter(color: context.textMuted, fontSize: 12.5)),
            const SizedBox(height: 22),
            Row(children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: c.link));
                    _toast(context, 'Link copied');
                  },
                  icon: const Icon(Icons.link_rounded),
                  label: const Text('Copy link'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.icon(
                  onPressed: () => SharePlus.instance.share(ShareParams(text: 'Pay me with Oneova: ${c.link}')),
                  icon: const Icon(Icons.ios_share_rounded),
                  label: const Text('Share'),
                  style: FilledButton.styleFrom(backgroundColor: AppColors.brandBlue),
                ),
              ),
            ]),
            const SizedBox(height: 10),
            TextButton.icon(
              onPressed: () => _shareFile(c.code, c.link),
              icon: const Icon(Icons.insert_drive_file_rounded),
              label: const Text('Send as a pay file'),
            ),
          ]);
        },
      ),
    );
  }
}

class _QrPainter extends CustomPainter {
  _QrPainter(this.data);
  final String data;

  @override
  void paint(Canvas canvas, Size size) {
    final qr = QrImage(QrCode.fromData(data: data, errorCorrectLevel: QrErrorCorrectLevel.M));
    final cell = size.width / qr.moduleCount;
    final p = Paint()..color = const Color(0xFF0B1220);
    for (var x = 0; x < qr.moduleCount; x++) {
      for (var y = 0; y < qr.moduleCount; y++) {
        if (qr.isDark(y, x)) {
          canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x * cell, y * cell, cell, cell), Radius.circular(cell * 0.3)), p);
        }
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter old) => old.data != data;
}
