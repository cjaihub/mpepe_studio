import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../shared/theme/app_theme.dart';

/// Accepted relationships for [uid]: who follows them, or who they follow.
final _followIdsProvider = StreamProvider.autoDispose.family<List<String>, (String, bool)>((ref, args) {
  final (uid, followers) = args;
  if (uid.isEmpty) return Stream.value(const []);
  return FirebaseFirestore.instance
      .collection('relationships')
      .where(followers ? 'followingId' : 'followerId', isEqualTo: uid)
      .where('status', isEqualTo: 'accepted')
      .limit(300)
      .snapshots()
      .map((s) => [
            for (final d in s.docs)
              if ((d.data()[followers ? 'followerId' : 'followingId'] ?? '').toString().isNotEmpty)
                d.data()[followers ? 'followerId' : 'followingId'].toString(),
          ]);
});

final _userCardProvider = FutureProvider.autoDispose.family<Map<String, dynamic>?, String>((ref, uid) async {
  final doc = await FirebaseFirestore.instance.collection('users').doc(uid).get();
  return doc.data();
});

/// `/me/follows?tab=followers|following` — your followers and who you follow.
class FollowListScreen extends StatelessWidget {
  const FollowListScreen({super.key, this.showFollowing = false});
  final bool showFollowing;

  @override
  Widget build(BuildContext context) {
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    return DefaultTabController(
      length: 2,
      initialIndex: showFollowing ? 1 : 0,
      child: Scaffold(
        backgroundColor: context.bg,
        appBar: AppBar(
          backgroundColor: context.bg,
          elevation: 0,
          title: Text('Connections', style: AppTypography.pageTitle(context.textPrimary)),
          bottom: TabBar(
            indicatorColor: AppColors.brandBlue,
            labelColor: AppColors.brandBlue,
            unselectedLabelColor: context.textSecondary,
            tabs: const [Tab(text: 'Followers'), Tab(text: 'Following')],
          ),
        ),
        body: TabBarView(children: [_FollowList(uid: uid, followers: true), _FollowList(uid: uid, followers: false)]),
      ),
    );
  }
}

class _FollowList extends ConsumerWidget {
  const _FollowList({required this.uid, required this.followers});
  final String uid;
  final bool followers;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ids = ref.watch(_followIdsProvider((uid, followers)));
    return ids.when(
      loading: () => const Center(child: CircularProgressIndicator(color: AppColors.brandBlue)),
      error: (e, _) => Center(child: Text('Couldn’t load. Pull to try again.', style: AppTypography.callout(context.textSecondary))),
      data: (list) => list.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Text(
                  followers ? 'No followers yet. Post a reel or go live to be found.' : 'You don’t follow anyone yet. Find people in Discover.',
                  textAlign: TextAlign.center,
                  style: AppTypography.callout(context.textSecondary),
                ),
              ),
            )
          : ListView.separated(
              padding: const EdgeInsets.symmetric(vertical: 8),
              itemCount: list.length,
              separatorBuilder: (_, _) => Divider(height: 1, indent: 72, color: context.border),
              itemBuilder: (context, i) => _UserRow(uid: list[i]),
            ),
    );
  }
}

class _UserRow extends ConsumerWidget {
  const _UserRow({required this.uid});
  final String uid;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final u = ref.watch(_userCardProvider(uid)).value;
    final name = (u?['displayName'] ?? u?['fullName'] ?? 'Oneova member').toString();
    final handle = (u?['username'] ?? '').toString();
    final photo = (u?['profilePhotoUrl'] ?? u?['photoUrl'] ?? '').toString();
    return ListTile(
      leading: CircleAvatar(
        radius: 22,
        backgroundColor: AppColors.brandBlue,
        backgroundImage: photo.isNotEmpty ? NetworkImage(photo) : null,
        child: photo.isEmpty ? Text(name[0].toUpperCase(), style: AppTypography.callout(Colors.white)) : null,
      ),
      title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppTypography.callout(context.textPrimary)),
      subtitle: handle.isEmpty ? null : Text('@$handle', style: AppTypography.caption(context.textSecondary)),
      trailing: Icon(Icons.chevron_right_rounded, color: context.textMuted),
      onTap: () => context.push('/profile/$uid'),
    );
  }
}
