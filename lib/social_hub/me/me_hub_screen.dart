import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../auth/services/app_lifecycle_observer.dart';
import '../../auth/services/secure_logout_service.dart';
import '../../auth/widgets/profile_completion_reminder_card.dart';
import '../../backend/money/money_models.dart';
import '../../backend/money/money_service.dart';
import '../../backend/notification_service.dart';
import '../../backend/remote_connect_service.dart';
import '../../backend/social/profile_stats_provider.dart';
import '../../providers/settings_provider.dart';
import '../../settings/widgets/settings_kit.dart';
import '../../shared/theme/app_theme.dart';
import '../../shared/theme/theme_provider.dart';
import '../../shared/widgets/compact/compact.dart';
import '../../shared/widgets/oneova_profile_sidebar_drawer.dart' show currentUserSidebarProfileProvider;
import '../../shops3d/data/shop3d_repository.dart';

/// `/me` — the Me tab. Two tabs:
/// - **Profile**: who you are, live numbers (all tappable), quick actions and
///   everything you own, with the shop kept in its own section.
/// - **Settings**: every setting in organised groups. Every change saves itself.
class MeHubScreen extends ConsumerStatefulWidget {
  const MeHubScreen({super.key, this.initialTab = 0});
  final int initialTab;

  @override
  ConsumerState<MeHubScreen> createState() => _MeHubScreenState();
}

class _MeHubScreenState extends ConsumerState<MeHubScreen> {
  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      initialIndex: widget.initialTab,
      child: Scaffold(
        backgroundColor: context.bg,
        appBar: AppBar(
          backgroundColor: context.bg,
          elevation: 0,
          scrolledUnderElevation: 0,
          titleSpacing: 0,
          title: Text('Me', style: AppTypography.pageTitle(context.textPrimary)),
          actions: [
            IconButton(
              tooltip: 'Notifications',
              icon: Icon(Icons.notifications_none_rounded, color: context.textPrimary),
              onPressed: () => context.push('/notifications'),
            ),
            IconButton(
              tooltip: 'Scan QR',
              icon: Icon(Icons.qr_code_scanner_rounded, color: context.textPrimary),
              onPressed: () => context.push('/qr_scanner'),
            ),
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(52),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Container(
                height: 40,
                decoration: BoxDecoration(
                  color: context.surface,
                  borderRadius: BorderRadius.circular(AppRadius.full),
                  border: Border.all(color: context.border),
                ),
                child: TabBar(
                  dividerColor: Colors.transparent,
                  indicatorSize: TabBarIndicatorSize.tab,
                  indicator: BoxDecoration(color: AppColors.brandBlue, borderRadius: BorderRadius.circular(AppRadius.full)),
                  labelColor: Colors.white,
                  unselectedLabelColor: context.textSecondary,
                  labelStyle: AppTypography.callout(Colors.white).copyWith(fontWeight: FontWeight.w700),
                  splashBorderRadius: BorderRadius.circular(AppRadius.full),
                  tabs: const [
                    Tab(icon: null, child: Row(mainAxisSize: MainAxisSize.min, children: [Icon(Icons.person_rounded, size: 16), SizedBox(width: 6), Text('Profile')])),
                    Tab(child: Row(mainAxisSize: MainAxisSize.min, children: [Icon(Icons.tune_rounded, size: 16), SizedBox(width: 6), Text('Settings')])),
                  ],
                ),
              ),
            ),
          ),
        ),
        body: const TabBarView(children: [_ProfileTab(), _SettingsTab()]),
      ),
    );
  }
}

// ─────────────────────────────── Profile tab ───────────────────────────────

class _ProfileTab extends ConsumerWidget {
  const _ProfileTab();

  static String _money(double usd) => usd >= 1000 ? '\$${(usd / 1000).toStringAsFixed(1)}K' : '\$${usd.toStringAsFixed(2)}';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final authUser = FirebaseAuth.instance.currentUser;
    final uid = authUser?.uid ?? '';
    final user = ref.watch(currentUserSidebarProfileProvider).value;
    final stats = ref.watch(profileStatsProvider(uid)).value ?? const ProfileStats();
    final wallet = ref.watch(creatorWalletProvider).value ?? const CreatorWallet();
    final shopAsync = ref.watch(myShopProvider);
    final hasShop = shopAsync.value != null;
    final unread = (ref.watch(notificationProvider).value ?? const <AppNotification>[]).where((n) => !n.isRead).length;
    final pcOnline = ref.watch(remoteConnectProvider).activeComputerId != null;

    final name = (user?['displayName'] ?? user?['fullName'] ?? user?['name'] ?? authUser?.displayName ?? 'Oneova member').toString();
    final rawHandle = (user?['username'] ?? '').toString();
    final avatarUrl = (user?['profilePhotoUrl'] ?? user?['photoUrl'] ?? user?['avatarUrl'] ?? authUser?.photoURL)?.toString();
    final verified = user?['isVerified'] == true || user?['verified'] == true;
    final bio = (user?['bio'] ?? '').toString();

    void push(String route) {
      HapticFeedback.selectionClick();
      context.push(route);
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        _HeroCard(
          name: name,
          handle: rawHandle.isEmpty ? 'Pick a username' : '@$rawHandle',
          avatarUrl: avatarUrl,
          verified: verified,
          bio: bio,
          onEdit: () => push('/settings/profile'),
          onView: () => push('/profile/me'),
        ),
        const SizedBox(height: 12),
        Row(children: [
          _Stat(value: formatProfileCount(stats.followers), label: 'Followers', onTap: () => push('/me/follows?tab=followers')),
          _Stat(value: formatProfileCount(stats.following), label: 'Following', onTap: () => push('/me/follows?tab=following')),
          _Stat(value: formatProfileCount(stats.likes), label: 'Likes', onTap: () => push('/profile/me')),
          _Stat(value: _money(wallet.lifetimeUsd), label: 'Earnings', accent: true, onTap: () => push('/creator/insights')),
        ]),
        const SizedBox(height: 12),
        Row(children: [
          _Action(icon: Icons.sensors_rounded, label: 'Go Live', primary: true, onTap: () => push('/live/setup')),
          _Action(icon: Icons.photo_camera_rounded, label: 'Camera', onTap: () => push('/create/camera')),
          _Action(icon: Icons.upload_rounded, label: 'Upload', onTap: () => push('/upload/global')),
          _Action(icon: Icons.auto_awesome_rounded, label: 'Ova', onTap: () => push('/hub/ova_assistant')),
        ]),
        const SizedBox(height: 12),
        const ProfileCompletionReminderCard(),
        const SizedBox(height: 4),
        CompactGroup(title: 'Money', children: [
          CompactRow(
            icon: Icons.account_balance_wallet_rounded,
            title: 'Wallet',
            subtitle: 'Coins, Diamonds and Oneova Pay',
            value: '${wallet.coins} coins',
            onTap: () {
              HapticFeedback.selectionClick();
              context.go('/hub/wallet');
            },
          ),
          CompactRow(
            icon: Icons.insights_rounded,
            title: 'Dashboard',
            subtitle: 'Earnings, views and how your posts do',
            value: _money(wallet.availableUsd),
            onTap: () => push('/creator/insights'),
          ),
        ]),
        CompactGroup(title: 'Social', children: [
          CompactRow(icon: Icons.chat_bubble_outline_rounded, title: 'Inbox', onTap: () => context.go('/hub/messages')),
          CompactRow(icon: Icons.notifications_none_rounded, title: 'Notifications', dot: unread > 0, value: unread > 0 ? '$unread new' : null, onTap: () => push('/notifications')),
          CompactRow(icon: Icons.explore_outlined, title: 'Discover', onTap: () => push('/hub/discover')),
          CompactRow(icon: Icons.person_add_alt_rounded, title: 'Follow requests', onTap: () => push('/settings/follow-requests')),
          CompactRow(icon: Icons.hub_outlined, title: 'Connected accounts', subtitle: 'Post to your other social pages', onTap: () => push('/social_hub')),
        ]),
        CompactGroup(
          title: 'Shop',
          children: hasShop
              ? [
                  CompactRow(icon: Icons.storefront_rounded, title: 'My shop', subtitle: shopAsync.value!.name, onTap: () => push('/business')),
                  CompactRow(icon: Icons.receipt_long_rounded, title: 'Orders', onTap: () => push('/business/orders')),
                  CompactRow(icon: Icons.inventory_2_outlined, title: 'Products & stock', onTap: () => push('/business/inventory')),
                  CompactRow(icon: Icons.settings_outlined, title: 'Store settings', subtitle: 'Business details, shipping, policies, codes', onTap: () => push('/business/settings')),
                  CompactRow(icon: Icons.local_mall_outlined, title: 'Browse shops', onTap: () => push('/shops')),
                ]
              : [
                  CompactRow(icon: Icons.add_business_rounded, title: 'Open your shop', subtitle: 'Sell in 3D, reels and live', onTap: () => push('/shops/setup')),
                  CompactRow(icon: Icons.local_mall_outlined, title: 'Browse shops', onTap: () => push('/shops')),
                ],
        ),
        CompactGroup(title: 'Ova Connect', children: [
          CompactRow(
            icon: Icons.computer_rounded,
            title: 'My PC',
            subtitle: pcOnline ? 'Online · control it from here' : 'Link a computer to control it',
            trailing: pcOnline ? const _Pill('ONLINE') : null,
            onTap: () => push('/connect'),
          ),
          CompactRow(icon: Icons.devices_other_rounded, title: 'Linked devices', onTap: () => push('/auth/linked_devices')),
        ]),
        const SizedBox(height: 8),
        const _Footer(),
      ],
    );
  }
}

class _HeroCard extends StatelessWidget {
  const _HeroCard({
    required this.name,
    required this.handle,
    required this.avatarUrl,
    required this.verified,
    required this.bio,
    required this.onEdit,
    required this.onView,
  });
  final String name;
  final String handle;
  final String? avatarUrl;
  final bool verified;
  final String bio;
  final VoidCallback onEdit;
  final VoidCallback onView;

  @override
  Widget build(BuildContext context) {
    final hasAvatar = avatarUrl != null && avatarUrl!.isNotEmpty;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppRadius.xl),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AppColors.brandBlue, Color.lerp(AppColors.brandBlue, Colors.black, 0.45)!],
        ),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            padding: const EdgeInsets.all(2.5),
            decoration: const BoxDecoration(shape: BoxShape.circle, color: AppColors.brandPink),
            child: CircleAvatar(
              radius: 30,
              backgroundColor: Colors.white24,
              backgroundImage: hasAvatar ? NetworkImage(avatarUrl!) : null,
              child: hasAvatar ? null : Text(name.isEmpty ? 'O' : name[0].toUpperCase(), style: AppTypography.title2(Colors.white)),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Flexible(child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppTypography.title2(Colors.white))),
                if (verified) ...[const SizedBox(width: 4), const Icon(Icons.verified_rounded, size: 18, color: Colors.white)],
              ]),
              const SizedBox(height: 2),
              Text(handle, style: AppTypography.callout(Colors.white70)),
            ]),
          ),
        ]),
        if (bio.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(bio, maxLines: 2, overflow: TextOverflow.ellipsis, style: AppTypography.caption(Colors.white70)),
        ],
        const SizedBox(height: 14),
        Row(children: [
          Expanded(
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: AppColors.brandBlue,
                minimumSize: const Size.fromHeight(40),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.md)),
              ),
              onPressed: onEdit,
              icon: const Icon(Icons.edit_rounded, size: 16),
              label: const Text('Edit profile'),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.white,
                side: const BorderSide(color: Colors.white54),
                minimumSize: const Size.fromHeight(40),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.md)),
              ),
              onPressed: onView,
              icon: const Icon(Icons.visibility_outlined, size: 16),
              label: const Text('View profile'),
            ),
          ),
        ]),
      ]),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.value, required this.label, required this.onTap, this.accent = false});
  final String value;
  final String label;
  final VoidCallback onTap;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3),
        child: Material(
          color: context.surface,
          borderRadius: BorderRadius.circular(AppRadius.md),
          child: InkWell(
            borderRadius: BorderRadius.circular(AppRadius.md),
            onTap: onTap,
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppRadius.md),
                border: Border.all(color: accent ? AppColors.brandPink.withValues(alpha: 0.5) : context.border),
              ),
              child: Column(children: [
                FittedBox(
                  child: Text(value, style: AppTypography.sectionTitle(accent ? AppColors.brandPink : context.textPrimary).copyWith(fontWeight: FontWeight.w800)),
                ),
                const SizedBox(height: 2),
                Text(label, style: AppTypography.caption(context.textSecondary)),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

class _Action extends StatelessWidget {
  const _Action({required this.icon, required this.label, required this.onTap, this.primary = false});
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final fg = primary ? Colors.white : AppColors.brandBlue;
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3),
        child: Material(
          color: primary ? AppColors.brandPink : AppColors.brandBlue.withValues(alpha: context.isDark ? 0.18 : 0.08),
          borderRadius: BorderRadius.circular(AppRadius.md),
          child: InkWell(
            borderRadius: BorderRadius.circular(AppRadius.md),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Column(children: [
                Icon(icon, size: 20, color: fg),
                const SizedBox(height: 4),
                Text(label, style: AppTypography.caption(fg).copyWith(fontWeight: FontWeight.w700)),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(color: AppColors.brandBlue, borderRadius: BorderRadius.circular(AppRadius.full)),
      child: Text(label, style: AppTypography.caption(Colors.white).copyWith(fontSize: 10, fontWeight: FontWeight.w800)),
    );
  }
}

class _Footer extends ConsumerWidget {
  const _Footer();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return CompactGroup(children: [
      CompactRow(
        icon: context.isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
        title: context.isDark ? 'Light mode' : 'Dark mode',
        showChevron: false,
        onTap: () {
          HapticFeedback.lightImpact();
          ref.read(themeProvider.notifier).toggleTheme();
        },
      ),
      CompactRow(
        icon: Icons.logout_rounded,
        title: 'Log out',
        destructive: true,
        showChevron: false,
        onTap: () => _confirmLogout(context, ref),
      ),
    ]);
  }

  void _confirmLogout(BuildContext context, WidgetRef ref) {
    HapticFeedback.mediumImpact();
    showDialog<void>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: dialogCtx.surface,
        title: const Text('Log out of Oneova?'),
        content: const Text('Your session will end on this device.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogCtx).pop(), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.brandPink, foregroundColor: Colors.white),
            onPressed: () async {
              Navigator.of(dialogCtx).pop();
              await ref.read(secureLogoutServiceProvider).logout();
              final rootCtx = rootNavigatorKey.currentContext;
              if (rootCtx != null && rootCtx.mounted) rootCtx.go('/auth/main_login');
            },
            child: const Text('Log out'),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────── Settings tab ──────────────────────────────

class _Item {
  const _Item(this.icon, this.title, this.subtitle, this.route);
  final IconData icon;
  final String title;
  final String subtitle;
  final String route;
}

/// Groups never mix: shop settings live only under "Shop".
const _groups = <(String, List<_Item>)>[
  ('Account', [
    _Item(Icons.badge_outlined, 'Profile', 'Name, username, photo, bio, links', '/settings/profile'),
    _Item(Icons.key_rounded, 'Sign-in methods', 'Phone, email, Google and passkeys', '/settings/sign-in-methods'),
    _Item(Icons.devices_other_rounded, 'Linked devices', 'Phones and computers signed in', '/auth/linked_devices'),
  ]),
  ('Privacy & safety', [
    _Item(Icons.shield_outlined, 'Privacy & security', 'App PIN, fingerprint, 2-step and your data', '/settings/privacy'),
    _Item(Icons.person_add_alt_rounded, 'Follow requests', 'Approve who follows you', '/settings/follow-requests'),
    _Item(Icons.family_restroom_rounded, 'Family & teen safety', 'Teen protections and parent linking', '/settings/family'),
    _Item(Icons.app_settings_alt_outlined, 'App permissions', 'Camera, mic, location and more', '/settings/permissions'),
  ]),
  ('Notifications & chat', [
    _Item(Icons.notifications_none_rounded, 'Notifications', 'Banners, badges and sounds', '/settings/notifications'),
    _Item(Icons.chat_bubble_outline_rounded, 'Chat', 'Bubbles, swipe to reply, tone', '/settings/chat'),
    _Item(Icons.call_outlined, 'Calls', 'Camera, mic and noise cleanup', '/settings/calls'),
    _Item(Icons.tune_rounded, 'App settings', 'Messaging and chat history', '/settings/app'),
  ]),
  ('Reels, camera & live', [
    _Item(Icons.slow_motion_video_rounded, 'Reels & playback', 'Auto-scroll, loop and haptics', '/settings/reels'),
    _Item(Icons.videocam_outlined, 'Camera & live', 'Quality limits for your phone', '/settings/camera_and_live'),
    _Item(Icons.record_voice_over_outlined, 'My voice', 'Others hear you in their language', '/settings/my-voice'),
  ]),
  ('Ova & AI', [
    _Item(Icons.auto_awesome_rounded, 'Ova assistant', 'Voice, tone and smart features', '/settings/ai'),
  ]),
  ('Ova Connect', [
    _Item(Icons.computer_rounded, 'My PC', 'Control your computer from your phone', '/connect'),
    _Item(Icons.hub_outlined, 'Connected accounts', 'Your other social pages', '/social_hub'),
  ]),
  ('Shop', [
    _Item(Icons.business_center_outlined, 'Business details', 'Business email, phone, hours, currency', '/business/settings?tab=business'),
    _Item(Icons.local_shipping_outlined, 'Shipping & policies', 'Pickup, delivery, returns, low stock', '/business/settings'),
    _Item(Icons.sell_outlined, 'Discount codes', 'Codes buyers can use', '/business/settings?tab=codes'),
  ]),
  ('Display & storage', [
    _Item(Icons.palette_outlined, 'Appearance', 'Light or dark, text size, motion', '/settings/appearance'),
    _Item(Icons.accessibility_new_rounded, 'Accessibility', 'Contrast, large text, focus', '/settings/accessibility'),
    _Item(Icons.sd_storage_outlined, 'Storage & data', 'Auto-download and gallery saving', '/settings/storage'),
  ]),
  ('Help, rules & about', [
    _Item(Icons.gavel_rounded, 'Rules & legal', 'Community rules, terms and privacy', '/legal'),
    _Item(Icons.feedback_outlined, 'Feedback', 'Tell us what you wish Oneova had', '/feedback'),
    _Item(Icons.info_outline_rounded, 'About Oneova', 'Version and policies', '/settings/about'),
  ]),
];

class _SettingsTab extends ConsumerStatefulWidget {
  const _SettingsTab();

  @override
  ConsumerState<_SettingsTab> createState() => _SettingsTabState();
}

class _SettingsTabState extends ConsumerState<_SettingsTab> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider).value ?? const <String, dynamic>{};
    final q = _query.trim().toLowerCase();
    bool match(_Item i, String group) =>
        q.isEmpty || i.title.toLowerCase().contains(q) || i.subtitle.toLowerCase().contains(q) || group.toLowerCase().contains(q);

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        Row(children: [
          Icon(Icons.cloud_done_rounded, size: 16, color: context.textSecondary),
          const SizedBox(width: 6),
          Expanded(child: Text('Every change saves by itself', style: AppTypography.caption(context.textSecondary))),
          const SettingsSaveIndicator(onBrand: false),
        ]),
        const SizedBox(height: 10),
        TextField(
          onChanged: (v) => setState(() => _query = v),
          decoration: InputDecoration(
            hintText: 'Search settings',
            prefixIcon: const Icon(Icons.search_rounded),
            isDense: true,
            filled: true,
            fillColor: context.surface,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.full), borderSide: BorderSide(color: context.border)),
            enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.full), borderSide: BorderSide(color: context.border)),
          ),
        ),
        if (q.isEmpty) ...[
          const SizedBox(height: 12),
          _quickToggles(context, settings),
        ],
        for (final g in _groups)
          if (g.$2.any((i) => match(i, g.$1)))
            CompactGroup(title: g.$1, children: [
              for (final i in g.$2)
                if (match(i, g.$1))
                  CompactRow(
                    icon: i.icon,
                    title: i.title,
                    subtitle: i.subtitle,
                    onTap: () {
                      HapticFeedback.selectionClick();
                      context.push(i.route);
                    },
                  ),
            ]),
        if (q.isNotEmpty && !_groups.any((g) => g.$2.any((i) => match(i, g.$1))))
          Padding(
            padding: const EdgeInsets.only(top: 32),
            child: Center(child: Text('No setting matches "$_query"', style: AppTypography.callout(context.textSecondary))),
          ),
      ],
    );
  }

  /// One-tap switches. Each tap saves straight away (theme on this device,
  /// the rest to your account).
  Widget _quickToggles(BuildContext context, Map<String, dynamic> settings) {
    Widget toggle(IconData icon, String label, String category, String key, bool fallback) {
      final data = settingsCategory(settings, category);
      final value = data[key] as bool? ?? fallback;
      return CompactChip(
        icon: icon,
        label: label,
        selected: value,
        onTap: () {
          HapticFeedback.selectionClick();
          settingsWrite(ref, category: category, current: data, key: key, value: !value, label: label);
        },
      );
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const CompactSectionHeader('Quick switches'),
      Wrap(spacing: 6, runSpacing: 6, children: [
        CompactChip(
          icon: context.isDark ? Icons.dark_mode_rounded : Icons.light_mode_rounded,
          label: context.isDark ? 'Dark' : 'Light',
          selected: context.isDark,
          onTap: () {
            HapticFeedback.selectionClick();
            ref.read(themeProvider.notifier).toggleTheme();
          },
        ),
        toggle(Icons.public_rounded, 'Public profile', 'privacy', 'publicProfile', true),
        toggle(Icons.notifications_active_rounded, 'Banners', 'notifications', 'inAppEnabled', true),
        toggle(Icons.volume_up_rounded, 'Sounds', 'chat', 'chatSoundEffects', true),
        toggle(Icons.keyboard_double_arrow_down_rounded, 'Auto-scroll', 'playback', 'autoScroll', false),
        toggle(Icons.repeat_rounded, 'Loop', 'playback', 'loopVideos', true),
        toggle(Icons.animation_rounded, 'Less motion', 'accessibility', 'reduceMotion', false),
        toggle(Icons.wifi_rounded, 'Wi-Fi media', 'storage', 'autoDownloadWifi', true),
      ]),
    ]);
  }
}
