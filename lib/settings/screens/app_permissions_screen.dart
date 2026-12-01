import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../shared/permissions/oneova_permissions.dart';
import '../../shared/theme/app_theme.dart';
import '../widgets/settings_kit.dart';

/// Settings → App permissions: what Oneova may use on this phone, in plain words.
/// Each row says Allowed / Not asked yet / Not allowed / Turned off, and a tap
/// asks once more or opens Android Settings when only Settings can change it.
class AppPermissionsScreen extends StatefulWidget {
  const AppPermissionsScreen({super.key});

  @override
  State<AppPermissionsScreen> createState() => _AppPermissionsScreenState();
}

class _AppPermissionsScreenState extends State<AppPermissionsScreen> with WidgetsBindingObserver {
  Map<AppPermission, PermissionStanding> _state = const {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Coming back from Android Settings: show the new answers.
  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final all = await OneovaPermissions.instance.all();
    if (mounted) setState(() => _state = all);
  }

  Future<void> _tap(AppPermission p) async {
    await OneovaPermissions.instance.change(context, p);
    await _refresh();
  }

  Widget _row(AppPermission p) {
    final s = _state[p];
    return SettingsNavTile(
      icon: p.icon,
      title: p.title,
      subtitle: p.why,
      value: s?.label ?? '…',
      accent: s == null || s == PermissionStanding.allowed || s == PermissionStanding.notNeeded
          ? AppColors.brandBlue
          : AppColors.brandPink,
      onTap: () => _tap(p),
    );
  }

  @override
  Widget build(BuildContext context) {
    final shown = AppPermission.values.where((p) => _state[p] != PermissionStanding.notNeeded).toList();
    return CompactSettingsScaffold(
      title: 'App permissions',
      children: [
        SettingsSection(
          label: 'On this phone',
          footer: 'Oneova asks for each one the first time a feature needs it, and remembers your answer while '
              'you are signed in. Tap a row to allow it or to change it in Android Settings.',
          children: [for (final p in shown) _row(p)],
        ),
        SettingsSection(
          label: 'Ova special access',
          children: [
            SettingsNavTile(
              icon: Icons.auto_awesome_rounded,
              title: 'Ova abilities',
              subtitle: 'Screen control, reading notifications, Do Not Disturb',
              onTap: () => context.push('/ova/abilities'),
            ),
          ],
        ),
      ],
    );
  }
}
