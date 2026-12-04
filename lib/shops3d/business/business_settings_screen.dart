import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../shared/theme/app_theme.dart';
import '../data/currencies.dart' show deviceCurrency;
import '../data/shop3d_repository.dart';
import '../models/shop_models.dart';
import 'business_data.dart';

/// `/business/settings` — business details, shipping, policies, low-stock line
/// and discount codes. Everything except codes saves itself as you type.
class BusinessSettingsScreen extends ConsumerStatefulWidget {
  const BusinessSettingsScreen({super.key, this.initialTab = 1});
  final int initialTab;

  @override
  ConsumerState<BusinessSettingsScreen> createState() => _BusinessSettingsScreenState();
}

class _BusinessSettingsScreenState extends ConsumerState<BusinessSettingsScreen> {
  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 3,
      initialIndex: widget.initialTab,
      child: Scaffold(
        backgroundColor: context.bg,
        appBar: AppBar(
          backgroundColor: context.bg,
          elevation: 0,
          title: Text('Store settings', style: AppTypography.pageTitle(context.textPrimary)),
          bottom: TabBar(
            indicatorColor: AppColors.brandBlue,
            labelColor: AppColors.brandBlue,
            unselectedLabelColor: context.textSecondary,
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: const [Tab(text: 'Business details'), Tab(text: 'Shipping & policies'), Tab(text: 'Discount codes')],
          ),
        ),
        body: const TabBarView(children: [_BusinessDetailsTab(), _PoliciesTab(), _CodesTab()]),
      ),
    );
  }
}

class _PoliciesTab extends ConsumerStatefulWidget {
  const _PoliciesTab();

  @override
  ConsumerState<_PoliciesTab> createState() => _PoliciesTabState();
}

class _PoliciesTabState extends ConsumerState<_PoliciesTab> {
  final _returns = TextEditingController();
  final _shipping = TextEditingController();
  final _contact = TextEditingController();
  final _country = TextEditingController();
  bool _pickup = true;
  bool _delivery = true;
  int _low = 5;
  List<String> _countries = [];
  bool _loaded = false;
  bool _saving = false;
  String _status = '';
  Timer? _debounce;

  /// Called after every change: waits for typing to pause, then saves.
  void _changed() {
    _debounce?.cancel();
    setState(() => _status = 'Saving…');
    _debounce = Timer(const Duration(milliseconds: 800), _save);
  }

  @override
  void dispose() {
    if (_debounce?.isActive ?? false) {
      _debounce!.cancel();
      _save();
    }
    for (final c in [_returns, _shipping, _contact, _country]) {
      c.dispose();
    }
    super.dispose();
  }

  void _load(StoreSettings s) {
    if (_loaded) return;
    _loaded = true;
    _returns.text = s.returnsPolicy;
    _shipping.text = s.shippingNote;
    _contact.text = s.contact;
    _pickup = s.pickup;
    _delivery = s.delivery;
    _low = s.lowStockAt;
    _countries = [...s.countries];
  }

  Future<void> _save() async {
    if (_saving) {
      _debounce = Timer(const Duration(milliseconds: 400), _save);
      return;
    }
    _saving = true;
    try {
      await ref.read(shop3dRepositoryProvider).saveStoreSettings(StoreSettings(
            returnsPolicy: _returns.text,
            shippingNote: _shipping.text,
            contact: _contact.text,
            pickup: _pickup,
            delivery: _delivery,
            countries: _countries,
            lowStockAt: _low,
          ));
      if (mounted) setState(() => _status = 'All changes saved');
    } catch (e) {
      if (mounted) setState(() => _status = 'Couldn’t save. Check your connection.');
    } finally {
      _saving = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final shop = ref.watch(myShopProvider).value;
    if (shop == null) return const Center(child: CircularProgressIndicator(color: AppColors.brandBlue));
    _load(shop.settings);
    InputDecoration deco(String hint) => InputDecoration(
          hintText: hint,
          filled: true,
          fillColor: context.surface,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.md), borderSide: BorderSide(color: context.border)),
        );
    return ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 32), children: [
      _SaveStatus(_status),
      Text('How buyers get their order', style: AppTypography.sectionTitle(context.textPrimary)),
      SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        title: const Text('Pickup from my shop'),
        value: _pickup,
        activeTrackColor: AppColors.brandBlue,
        onChanged: (v) {
          setState(() => _pickup = v);
          _changed();
        },
      ),
      SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        title: const Text('Delivery by Oneova riders'),
        subtitle: const Text('Priced live from your pickup spot to the buyer'),
        value: _delivery,
        activeTrackColor: AppColors.brandBlue,
        onChanged: (v) {
          setState(() => _delivery = v);
          _changed();
        },
      ),
      const SizedBox(height: 8),
      Text('Countries you sell to', style: AppTypography.callout(context.textPrimary)),
      const SizedBox(height: 6),
      Wrap(spacing: 6, runSpacing: 6, children: [
        for (final c in _countries) InputChip(label: Text(c), onDeleted: () {
          setState(() => _countries.remove(c));
          _changed();
        }),
        SizedBox(
          width: 120,
          child: TextField(
            controller: _country,
            textCapitalization: TextCapitalization.characters,
            maxLength: 2,
            decoration: const InputDecoration(isDense: true, counterText: '', hintText: 'Add code, e.g. KE'),
            onSubmitted: (v) {
              final c = v.trim().toUpperCase();
              if (RegExp(r'^[A-Z]{2}$').hasMatch(c) && !_countries.contains(c)) {
                setState(() => _countries.add(c));
                _changed();
              }
              _country.clear();
            },
          ),
        ),
      ]),
      Text(_countries.isEmpty ? 'Empty means your own country only.' : '', style: AppTypography.caption(context.textMuted)),
      const SizedBox(height: 16),
      Text('Policies buyers see', style: AppTypography.sectionTitle(context.textPrimary)),
      const SizedBox(height: 8),
      TextField(controller: _returns, maxLines: 3, maxLength: 600, decoration: deco('Returns and exchanges'), onChanged: (_) => _changed()),
      TextField(controller: _shipping, maxLines: 2, maxLength: 300, decoration: deco('Shipping times and notes'), onChanged: (_) => _changed()),
      TextField(controller: _contact, maxLength: 120, decoration: deco('Contact (phone, email or hours)'), onChanged: (_) => _changed()),
      const SizedBox(height: 8),
      Text('Low-stock alert at $_low', style: AppTypography.callout(context.textPrimary)),
      Slider(value: _low.toDouble(), min: 0, max: 50, divisions: 50, activeColor: AppColors.brandPink, onChanged: (v) => setState(() => _low = v.round()), onChangeEnd: (_) => _changed()),
    ]);
  }
}

class _CodesTab extends ConsumerWidget {
  const _CodesTab();

  Future<void> _edit(BuildContext context, WidgetRef ref, String currency, [DiscountCode? c]) async {
    final code = TextEditingController(text: c?.code ?? '');
    final pct = TextEditingController(text: c?.percentOff?.toString() ?? '');
    final amount = TextEditingController(text: c?.amountOff?.toString() ?? '');
    final min = TextEditingController(text: c?.minSpend?.toString() ?? '');
    final uses = TextEditingController(text: c?.maxUses?.toString() ?? '');
    var days = 7;
    var active = c?.active ?? true;
    final messenger = ScaffoldMessenger.of(context);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xl))),
      builder: (sheet) => StatefulBuilder(
        builder: (sheet, set) => Padding(
          padding: EdgeInsets.fromLTRB(20, 16, 20, 16 + MediaQuery.viewInsetsOf(sheet).bottom),
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(c == null ? 'New discount code' : 'Edit ${c.code}', style: AppTypography.title2(sheet.textPrimary)),
              const SizedBox(height: 12),
              TextField(
                controller: code,
                enabled: c == null,
                textCapitalization: TextCapitalization.characters,
                decoration: const InputDecoration(labelText: 'Code', hintText: 'e.g. LIVE20'),
              ),
              Row(children: [
                Expanded(child: TextField(controller: pct, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: '% off'))),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: amount,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(labelText: 'or ${currency.toUpperCase()} off'),
                  ),
                ),
              ]),
              Row(children: [
                Expanded(
                  child: TextField(
                    controller: min,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Minimum spend'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(child: TextField(controller: uses, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Max uses'))),
              ]),
              const SizedBox(height: 10),
              Wrap(spacing: 8, children: [
                for (final d in const [1, 7, 30, 0])
                  ChoiceChip(label: Text(d == 0 ? 'No end' : '$d day${d == 1 ? '' : 's'}'), selected: days == d, onSelected: (_) => set(() => days = d)),
              ]),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('Active'),
                value: active,
                activeTrackColor: AppColors.brandBlue,
                onChanged: (v) => set(() => active = v),
              ),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: AppColors.brandBlue, foregroundColor: Colors.white, minimumSize: const Size.fromHeight(46)),
                onPressed: () async {
                  final p = int.tryParse(pct.text.trim());
                  final a = num.tryParse(amount.text.trim());
                  if ((p == null || p <= 0 || p > 90) && (a == null || a <= 0)) {
                    messenger.showSnackBar(const SnackBar(content: Text('Set a % off (1–90) or an amount off.')));
                    return;
                  }
                  Navigator.pop(sheet);
                  try {
                    await ref.read(shop3dRepositoryProvider).saveCode(
                          code: code.text,
                          percentOff: p != null && p > 0 ? p : null,
                          amountOff: p != null && p > 0 ? null : a,
                          currency: currency,
                          minSpend: num.tryParse(min.text.trim()),
                          maxUses: int.tryParse(uses.text.trim()),
                          endsAt: days == 0 ? null : DateTime.now().add(Duration(days: days)),
                          active: active,
                        );
                    messenger.showSnackBar(const SnackBar(content: Text('Code saved.')));
                  } catch (e) {
                    messenger.showSnackBar(SnackBar(content: Text('Couldn’t save the code: $e')));
                  }
                },
                child: const Text('Save code'),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final codes = ref.watch(myCodesProvider).value ?? const <DiscountCode>[];
    final products = ref.watch(myCatalogProvider).value ?? const <ShopProduct>[];
    final currency = products.isNotEmpty ? products.first.currency : deviceCurrency();
    return Scaffold(
      backgroundColor: context.bg,
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppColors.brandBlue,
        foregroundColor: Colors.white,
        onPressed: () => _edit(context, ref, currency),
        icon: const Icon(Icons.add_rounded),
        label: const Text('New code'),
      ),
      body: codes.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Text('Create codes to share in your lives, posts and chats. Checkout checks and applies them.',
                    textAlign: TextAlign.center, style: AppTypography.body(context.textSecondary)),
              ),
            )
          : ListView.separated(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
              itemCount: codes.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (context, i) {
                final c = codes[i];
                final ended = c.endsAt != null && c.endsAt!.isBefore(DateTime.now());
                final usedUp = c.maxUses != null && c.uses >= c.maxUses!;
                return Material(
                  color: context.surface,
                  borderRadius: BorderRadius.circular(AppRadius.lg),
                  child: ListTile(
                    leading: Icon(Icons.confirmation_number_outlined, color: c.active && !ended && !usedUp ? AppColors.brandBlue : context.textMuted),
                    title: Text(c.code, style: AppTypography.callout(context.textPrimary).copyWith(letterSpacing: 1.2)),
                    subtitle: Text(
                      '${c.summary} · used ${c.uses}${c.maxUses != null ? '/${c.maxUses}' : ''}'
                      '${!c.active ? ' · paused' : ended ? ' · ended' : c.endsAt != null ? ' · ends ${c.endsAt!.day}/${c.endsAt!.month}' : ''}',
                      style: AppTypography.caption(context.textSecondary),
                    ),
                    trailing: IconButton(
                      tooltip: 'Delete',
                      icon: Icon(Icons.delete_outline_rounded, color: context.textMuted),
                      onPressed: () => ref.read(shop3dRepositoryProvider).deleteCode(c.code),
                    ),
                    onTap: () => _edit(context, ref, currency, c),
                  ),
                );
              },
            ),
    );
  }
}

/// Small line at the top of an autosaving tab: "Saving…" / "All changes saved".
class _SaveStatus extends StatelessWidget {
  const _SaveStatus(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final failed = text.startsWith('Couldn');
    final saved = text == 'All changes saved';
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(children: [
        Icon(
          failed ? Icons.cloud_off_rounded : (saved ? Icons.cloud_done_rounded : Icons.cloud_sync_rounded),
          size: 16,
          color: failed ? AppColors.brandPink : AppColors.brandBlue,
        ),
        const SizedBox(width: 6),
        Text(text.isEmpty ? 'Changes save automatically' : text, style: AppTypography.caption(context.textSecondary)),
      ]),
    );
  }
}

/// Business details buyers and Oneova see: kept on users/{uid}.businessDetails
/// (moved here from the personal profile editor so shop and profile don't mix).
class _BusinessDetailsTab extends StatefulWidget {
  const _BusinessDetailsTab();

  @override
  State<_BusinessDetailsTab> createState() => _BusinessDetailsTabState();
}

class _BusinessDetailsTabState extends State<_BusinessDetailsTab> {
  static const _fields = <(String, String, String, TextInputType)>[
    ('legalName', 'Registered business name', 'As written on your papers', TextInputType.name),
    ('regNumber', 'Registration number', 'Optional', TextInputType.text),
    ('email', 'Business email', 'orders@yourshop.com', TextInputType.emailAddress),
    ('phone', 'Business phone', '+254 7…', TextInputType.phone),
    ('hours', 'Opening hours', 'Mon – Fri: 9:00 AM – 6:00 PM', TextInputType.text),
    ('shopUrl', 'Website', 'Optional', TextInputType.url),
    ('currency', 'Currency', 'e.g. KES', TextInputType.text),
  ];

  final _controllers = {for (final f in _fields) f.$1: TextEditingController()};
  bool _loaded = false;
  String _status = '';
  Timer? _debounce;

  String? get _uid => FirebaseAuth.instance.currentUser?.uid;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final uid = _uid;
    if (uid == null) return;
    try {
      final doc = await FirebaseFirestore.instance.collection('users').doc(uid).get();
      final biz = doc.data()?['businessDetails'];
      if (biz is Map) {
        for (final f in _fields) {
          _controllers[f.$1]!.text = (biz[f.$1] ?? '').toString();
        }
      }
      if (_controllers['currency']!.text.isEmpty) _controllers['currency']!.text = deviceCurrency().toUpperCase();
    } catch (_) {
      _status = 'Couldn’t load. Check your connection.';
    }
    if (mounted) setState(() => _loaded = true);
  }

  void _changed() {
    _debounce?.cancel();
    setState(() => _status = 'Saving…');
    _debounce = Timer(const Duration(milliseconds: 800), _save);
  }

  Future<void> _save() async {
    final uid = _uid;
    if (uid == null) return;
    try {
      await FirebaseFirestore.instance.collection('users').doc(uid).set({
        'businessDetails': {for (final f in _fields) f.$1: _controllers[f.$1]!.text.trim()},
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      if (mounted) setState(() => _status = 'All changes saved');
    } catch (_) {
      if (mounted) setState(() => _status = 'Couldn’t save. Check your connection.');
    }
  }

  @override
  void dispose() {
    if (_debounce?.isActive ?? false) {
      _debounce!.cancel();
      _save();
    }
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) return const Center(child: CircularProgressIndicator(color: AppColors.brandBlue));
    return ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 32), children: [
      _SaveStatus(_status),
      Text('About your business', style: AppTypography.sectionTitle(context.textPrimary)),
      const SizedBox(height: 4),
      Text('Shown to buyers on your shop and used for orders and payouts.', style: AppTypography.caption(context.textSecondary)),
      const SizedBox(height: 12),
      for (final f in _fields) ...[
        TextField(
          controller: _controllers[f.$1],
          keyboardType: f.$4,
          textCapitalization: f.$1 == 'currency' ? TextCapitalization.characters : TextCapitalization.none,
          maxLength: f.$1 == 'currency' ? 3 : null,
          onChanged: (_) => _changed(),
          decoration: InputDecoration(
            labelText: f.$2,
            hintText: f.$3,
            counterText: '',
            filled: true,
            fillColor: context.surface,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.md), borderSide: BorderSide(color: context.border)),
          ),
        ),
        const SizedBox(height: 12),
      ],
    ]);
  }
}
