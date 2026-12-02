import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../auth/age/age_gate.dart';
import '../../shared/theme/app_theme.dart';

HttpsCallable _fn(String name) => FirebaseFunctions.instanceFor(region: 'us-central1').httpsCallable(name);

/// Settings → Family & teen safety.
///
/// Teens (13–17) see their protections and get a code to give a parent.
/// Adults enter a teen's code to link, then manage that teen's protections.
/// All changes go through functions/src/teen/teenAccounts.ts.
class FamilySafetyScreen extends StatefulWidget {
  const FamilySafetyScreen({super.key});

  static const route = '/settings/family';

  @override
  State<FamilySafetyScreen> createState() => _FamilySafetyScreenState();
}

class _FamilySafetyScreenState extends State<FamilySafetyScreen> {
  Map<String, dynamic>? _status;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await _fn('getAgeStatus').call();
      _status = Map<String, dynamic>.from(r.data as Map);
    } catch (e) {
      _error = 'Couldn’t load your family settings. Check your connection and try again.';
    }
    if (mounted) setState(() => _loading = false);
  }

  void _toast(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  @override
  Widget build(BuildContext context) {
    final band = ageBandFrom(_status?['band']);
    return Scaffold(
      backgroundColor: context.bg,
      appBar: AppBar(
        backgroundColor: context.bg,
        elevation: 0,
        title: Text('Family & teen safety', style: AppTheme.h2Style.copyWith(color: context.textPrimary)),
        leading: IconButton(
          icon: Icon(Icons.arrow_back_rounded, color: context.textPrimary),
          onPressed: () => context.canPop() ? context.pop() : context.go('/hub/home'),
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? _Message(text: _error!, action: 'Try again', onTap: _load)
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    padding: const EdgeInsets.all(20),
                    children: band == AgeBand.teen13 || band == AgeBand.teen16
                        ? _teenView(band!)
                        : band == AgeBand.adult
                            ? _parentView()
                            : [
                                _Message(
                                  text: 'Add your birthday first to use family settings.',
                                  action: 'Add birthday',
                                  onTap: () => context.go('/auth/birthday'),
                                ),
                              ],
                  ),
                ),
    );
  }

  // ───────────────────────── Teen ─────────────────────────

  List<Widget> _teenView(AgeBand band) {
    final settings = Map<String, dynamic>.from((_status?['teenSettings'] as Map?) ?? const {});
    final hasParent = _status?['parentUid'] != null;
    final young = band == AgeBand.teen13;
    return [
      _Intro(
        icon: Icons.verified_user_outlined,
        title: 'Your teen account',
        text: young
            ? 'Your account has extra protections. To loosen them, ask a parent to link with you.'
            : 'Your account starts with extra protections. You can link a parent if you’d like.',
      ),
      const SizedBox(height: 16),
      _SettingsCard(
        teenUid: FirebaseAuth.instance.currentUser!.uid,
        settings: settings,
        lockedLoosen: young,
        onSaved: _load,
      ),
      const SizedBox(height: 16),
      _Card(children: [
        ListTile(
          leading: const Icon(Icons.family_restroom_outlined),
          title: Text(hasParent ? 'A parent is linked' : 'Link a parent'),
          subtitle: Text(hasParent
              ? 'Your parent can see and change your protections.'
              : 'Get a code and type it on your parent’s phone in Oneova.'),
        ),
        if (!hasParent)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: FilledButton.icon(
              onPressed: _makeCode,
              icon: const Icon(Icons.key_outlined),
              label: const Text('Get a parent code'),
            ),
          ),
        if (hasParent && !young)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: TextButton(
              onPressed: () => _unlink(FirebaseAuth.instance.currentUser!.uid),
              child: const Text('Remove parent link'),
            ),
          ),
      ]),
      const SizedBox(height: 16),
      const _Card(children: [
        ListTile(
          leading: Icon(Icons.info_outline),
          title: Text('What stays off until 18'),
          subtitle: Text('Wallet, coins, gifts, payments and 18+ content. '
              'Going live opens at 16.'),
        ),
      ]),
    ];
  }

  Future<void> _makeCode() async {
    try {
      final r = await _fn('createParentCode').call();
      final code = (r.data as Map)['code'] as String;
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Your parent code'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            SelectableText(code,
                style: const TextStyle(fontSize: 34, fontWeight: FontWeight.w800, letterSpacing: 6)),
            const SizedBox(height: 10),
            const Text('Your parent opens Oneova → Settings → Family & teen safety and types this code. '
                'It works for 24 hours.'),
          ]),
          actions: [
            TextButton(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: code));
                Navigator.pop(ctx);
              },
              child: const Text('Copy'),
            ),
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done')),
          ],
        ),
      );
    } on FirebaseFunctionsException catch (e) {
      _toast(e.message ?? 'Couldn’t make a code. Try again.');
    }
  }

  Future<void> _unlink(String teenUid) async {
    try {
      await _fn('updateTeenSettings').call({'teenUid': teenUid, 'unlinkParent': true});
      _toast('Parent link removed.');
      await _load();
    } on FirebaseFunctionsException catch (e) {
      _toast(e.message ?? 'Couldn’t remove the link.');
    }
  }

  // ───────────────────────── Parent ─────────────────────────

  List<Widget> _parentView() {
    final teens = ((_status?['teens'] as List?) ?? const []).cast<Map>();
    return [
      const _Intro(
        icon: Icons.family_restroom_outlined,
        title: 'Supervise a teen',
        text: 'Link your teen’s account to see and change their protections: private account, '
            'who can message them, 18+ content, daily time limit and quiet hours.',
      ),
      const SizedBox(height: 16),
      _Card(children: [
        const ListTile(
          leading: Icon(Icons.key_outlined),
          title: Text('Link with a code'),
          subtitle: Text('On your teen’s phone: Settings → Family & teen safety → Get a parent code.'),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: FilledButton(onPressed: _enterCode, child: const Text('Enter code')),
        ),
      ]),
      for (final t in teens) ...[
        const SizedBox(height: 16),
        _LinkedTeen(teenUid: t['uid'] as String, onChanged: _load, onUnlink: () => _unlink(t['uid'] as String)),
      ],
    ];
  }

  Future<void> _enterCode() async {
    final ctrl = TextEditingController();
    final code = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Enter your teen’s code'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textCapitalization: TextCapitalization.characters,
          maxLength: 6,
          decoration: const InputDecoration(hintText: 'ABC234'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Link')),
        ],
      ),
    );
    if (code == null || code.isEmpty) return;
    try {
      await _fn('acceptParentCode').call({'code': code});
      _toast('Linked. You can now manage your teen’s protections.');
      await _load();
    } on FirebaseFunctionsException catch (e) {
      _toast(e.message ?? 'That code didn’t work.');
    }
  }
}

/// A linked teen, read live from teen_settings/{teenUid} (rules allow the parent).
class _LinkedTeen extends StatelessWidget {
  const _LinkedTeen({required this.teenUid, required this.onChanged, required this.onUnlink});
  final String teenUid;
  final VoidCallback onChanged;
  final VoidCallback onUnlink;

  @override
  Widget build(BuildContext context) {
    final db = FirebaseFirestore.instance;
    return FutureBuilder<List<DocumentSnapshot<Map<String, dynamic>>>>(
      future: Future.wait([
        db.collection('users').doc(teenUid).get(),
        db.collection('teen_settings').doc(teenUid).get(),
      ]),
      builder: (context, snap) {
        if (!snap.hasData) return const Center(child: Padding(padding: EdgeInsets.all(16), child: CircularProgressIndicator()));
        final user = snap.data![0].data() ?? const {};
        final settings = snap.data![1].data() ?? const {};
        final name = (user['displayName'] ?? user['username'] ?? 'Your teen').toString();
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 8),
            child: Text(name, style: AppTheme.h2Style.copyWith(color: context.textPrimary)),
          ),
          _SettingsCard(teenUid: teenUid, settings: settings, lockedLoosen: false, onSaved: onChanged),
          TextButton(onPressed: onUnlink, child: const Text('Remove link')),
        ]);
      },
    );
  }
}

/// The five protections. `lockedLoosen` = a 13–15 teen editing their own
/// (they can make things stricter, not looser; the server checks too).
class _SettingsCard extends StatefulWidget {
  const _SettingsCard({required this.teenUid, required this.settings, required this.lockedLoosen, required this.onSaved});
  final String teenUid;
  final Map<String, dynamic> settings;
  final bool lockedLoosen;
  final VoidCallback onSaved;

  @override
  State<_SettingsCard> createState() => _SettingsCardState();
}

class _SettingsCardState extends State<_SettingsCard> {
  late Map<String, dynamic> s = Map.of(widget.settings);
  bool _busy = false;

  Future<void> _save(Map<String, dynamic> patch) async {
    setState(() => _busy = true);
    try {
      await _fn('updateTeenSettings').call({'teenUid': widget.teenUid, ...patch});
      setState(() => s.addAll(patch));
      widget.onSaved();
    } on FirebaseFunctionsException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message ?? 'Couldn’t save.')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final limit = s['dailyLimitMinutes'] as int?;
    final quiet = s['quietHours'] as Map?;
    final lock = widget.lockedLoosen;
    return _Card(children: [
      SwitchListTile(
        secondary: const Icon(Icons.lock_outline),
        title: const Text('Private account'),
        subtitle: const Text('Only approved followers see posts'),
        value: s['privateAccount'] != false,
        onChanged: _busy || (lock && s['privateAccount'] != false) ? null : (v) => _save({'privateAccount': v}),
      ),
      ListTile(
        leading: const Icon(Icons.chat_bubble_outline),
        title: const Text('Who can message'),
        subtitle: Text(s['dmFrom'] == 'nobody' ? 'No one' : 'Only people they follow'),
        trailing: DropdownButton<String>(
          value: s['dmFrom'] == 'nobody' ? 'nobody' : 'following',
          underline: const SizedBox.shrink(),
          items: const [
            DropdownMenuItem(value: 'following', child: Text('People they follow')),
            DropdownMenuItem(value: 'nobody', child: Text('No one')),
          ],
          onChanged: _busy ? null : (v) => v == null ? null : _save({'dmFrom': v}),
        ),
      ),
      SwitchListTile(
        secondary: const Icon(Icons.visibility_off_outlined),
        title: const Text('Hide sensitive content'),
        subtitle: const Text('18+ content is always hidden for teens'),
        value: s['hideMatureContent'] != false,
        onChanged: _busy || (lock && s['hideMatureContent'] != false) ? null : (v) => _save({'hideMatureContent': v}),
      ),
      ListTile(
        leading: const Icon(Icons.timer_outlined),
        title: const Text('Daily time limit'),
        subtitle: Text(limit == null ? 'No limit' : '$limit minutes a day'),
        trailing: DropdownButton<int?>(
          value: limit,
          underline: const SizedBox.shrink(),
          items: [
            if (!lock || limit == null) const DropdownMenuItem<int?>(value: null, child: Text('None')),
            for (final m in const [30, 60, 90, 120, 180])
              if (!lock || limit == null || m <= limit) DropdownMenuItem<int?>(value: m, child: Text('$m min')),
          ],
          onChanged: _busy ? null : (v) => _save({'dailyLimitMinutes': v}),
        ),
      ),
      ListTile(
        leading: const Icon(Icons.bedtime_outlined),
        title: const Text('Quiet hours'),
        subtitle: Text(quiet == null ? 'Off' : '${quiet['start']} – ${quiet['end']}'),
      ),
    ]);
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Container(
        decoration: BoxDecoration(
          color: context.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: context.border),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
      );
}

class _Intro extends StatelessWidget {
  const _Intro({required this.icon, required this.title, required this.text});
  final IconData icon;
  final String title;
  final String text;
  @override
  Widget build(BuildContext context) => Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, size: 32, color: context.brandBlue),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: AppTheme.h2Style.copyWith(color: context.textPrimary)),
            const SizedBox(height: 6),
            Text(text, style: TextStyle(color: context.textSecondary, fontSize: 14.5, height: 1.4)),
          ]),
        ),
      ]);
}

class _Message extends StatelessWidget {
  const _Message({required this.text, required this.action, required this.onTap});
  final String text;
  final String action;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.all(28),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(text, textAlign: TextAlign.center, style: TextStyle(color: context.textSecondary, fontSize: 15)),
          const SizedBox(height: 14),
          OutlinedButton(onPressed: onTap, child: Text(action)),
        ]),
      );
}
