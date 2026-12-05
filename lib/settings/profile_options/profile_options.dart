import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Profile choice lists (categories, niches, pronouns) kept on the server in
/// `app_config/profile_options`, edited by admins on oneova.site/admin.
///
/// Doc shape:
/// ```
/// {
///   version: 3,
///   maxNiches: 3,
///   allowCustom: true,
///   pronouns: ['he/him', 'she/her', ...],
///   categories: [
///     { id: 'music', label: 'Music & Audio', icon: 'music', active: true, order: 1,
///       niches: ['Afrobeats', 'Amapiano', 'Gospel', ...] },
///   ],
/// }
/// ```
/// Until the doc exists (or if it can't be read) the app uses [ProfileOptions.builtIn],
/// so the editor always works.
class ProfileCategory {
  const ProfileCategory({required this.id, required this.label, required this.icon, this.niches = const [], this.order = 0});

  final String id;
  final String label;
  final String icon;
  final List<String> niches;
  final int order;

  IconData get iconData => profileOptionIcons[icon] ?? Icons.category_rounded;

  static ProfileCategory? fromMap(Object? raw) {
    if (raw is! Map) return null;
    if (raw['active'] == false) return null;
    final id = (raw['id'] ?? '').toString().trim();
    final label = (raw['label'] ?? '').toString().trim();
    if (id.isEmpty || label.isEmpty) return null;
    final niches = raw['niches'] is List
        ? [for (final n in raw['niches'] as List) if (n.toString().trim().isNotEmpty) n.toString().trim()]
        : <String>[];
    return ProfileCategory(
      id: id,
      label: label,
      icon: (raw['icon'] ?? '').toString(),
      niches: niches,
      order: (raw['order'] as num?)?.toInt() ?? 0,
    );
  }
}

class ProfileOptions {
  const ProfileOptions({
    required this.categories,
    required this.pronouns,
    this.maxNiches = 3,
    this.allowCustom = true,
    this.fromServer = false,
  });

  final List<ProfileCategory> categories;
  final List<String> pronouns;
  final int maxNiches;
  final bool allowCustom;
  final bool fromServer;

  /// Finds the category for a saved value (id or the label people picked before ids existed).
  ProfileCategory? categoryFor(String saved) {
    final s = saved.trim().toLowerCase();
    if (s.isEmpty) return null;
    for (final c in categories) {
      if (c.id.toLowerCase() == s || c.label.toLowerCase() == s) return c;
    }
    return null;
  }

  factory ProfileOptions.fromMap(Map<String, dynamic> m) {
    final cats = <ProfileCategory>[
      if (m['categories'] is List)
        for (final c in m['categories'] as List)
          if (ProfileCategory.fromMap(c) case final ProfileCategory pc) pc,
    ]..sort((a, b) => a.order.compareTo(b.order));
    final pronouns = m['pronouns'] is List
        ? [for (final p in m['pronouns'] as List) if (p.toString().trim().isNotEmpty) p.toString().trim()]
        : <String>[];
    if (cats.isEmpty) return ProfileOptions.builtIn;
    return ProfileOptions(
      categories: cats,
      pronouns: pronouns.isEmpty ? ProfileOptions.builtIn.pronouns : pronouns,
      maxNiches: ((m['maxNiches'] as num?)?.toInt() ?? 3).clamp(1, 10),
      allowCustom: m['allowCustom'] != false,
      fromServer: true,
    );
  }

  static const builtIn = ProfileOptions(
    pronouns: ['he/him', 'she/her', 'they/them', 'he/they', 'she/they'],
    categories: [
      ProfileCategory(id: 'music', label: 'Music & Audio', icon: 'music', order: 1, niches: [
        'Afrobeats', 'Amapiano', 'Bongo Flava', 'Gospel', 'Hip hop & Rap', 'R&B & Soul', 'DJ & Electronic', 'Producer & Beats', 'Covers & Singing', 'Instruments',
      ]),
      ProfileCategory(id: 'dance', label: 'Dance', icon: 'dance', order: 2, niches: [
        'Afro dance', 'Choreography', 'Dance challenges', 'Traditional dance', 'Dance tutorials',
      ]),
      ProfileCategory(id: 'comedy', label: 'Comedy & Skits', icon: 'comedy', order: 3, niches: [
        'Skits', 'Stand-up', 'Pranks', 'Parody', 'Memes & reactions',
      ]),
      ProfileCategory(id: 'film', label: 'Film & Video', icon: 'film', order: 4, niches: [
        'Short films', 'Series', 'Documentary', 'Behind the scenes', 'Film reviews', 'Video editing',
      ]),
      ProfileCategory(id: 'fashion', label: 'Fashion & Beauty', icon: 'fashion', order: 5, niches: [
        'Streetwear', 'African prints', 'Makeup', 'Hair & braids', 'Skincare', 'Modelling', 'Tailoring',
      ]),
      ProfileCategory(id: 'tech', label: 'Tech & Gaming', icon: 'tech', order: 6, niches: [
        'Phones & gadgets', 'AI', 'Coding', 'Gaming', 'Esports', 'Tech reviews',
      ]),
      ProfileCategory(id: 'business', label: 'Business & Money', icon: 'business', order: 7, niches: [
        'Small business', 'Startups', 'Personal finance', 'Marketing', 'Side hustles', 'Farming business',
      ]),
      ProfileCategory(id: 'shop', label: 'Shop & Products', icon: 'shop', order: 8, niches: [
        'Clothing store', 'Electronics', 'Handmade', 'Beauty products', 'Food products', 'Second-hand',
      ]),
      ProfileCategory(id: 'food', label: 'Food & Cooking', icon: 'food', order: 9, niches: [
        'Home cooking', 'Street food', 'Baking', 'Restaurant reviews', 'Healthy eating',
      ]),
      ProfileCategory(id: 'fitness', label: 'Fitness & Health', icon: 'fitness', order: 10, niches: [
        'Workouts', 'Running', 'Yoga', 'Nutrition', 'Mental health', 'Medicine',
      ]),
      ProfileCategory(id: 'sports', label: 'Sports', icon: 'sports', order: 11, niches: [
        'Football', 'Basketball', 'Athletics', 'Boxing', 'Motorsport', 'Sports news',
      ]),
      ProfileCategory(id: 'education', label: 'Education & Learning', icon: 'education', order: 12, niches: [
        'Languages', 'Science', 'Exam help', 'History', 'Skills & how-to',
      ]),
      ProfileCategory(id: 'art', label: 'Art & Design', icon: 'art', order: 13, niches: [
        'Painting', 'Illustration', 'Graphic design', 'UI/UX', '3D & animation', 'Crafts & DIY',
      ]),
      ProfileCategory(id: 'photo', label: 'Photography', icon: 'photo', order: 14, niches: [
        'Portraits', 'Weddings & events', 'Nature', 'Street', 'Phone photography',
      ]),
      ProfileCategory(id: 'travel', label: 'Travel & Places', icon: 'travel', order: 15, niches: [
        'Local travel', 'Safari & nature', 'City guides', 'Hotels & stays', 'Abroad life',
      ]),
      ProfileCategory(id: 'lifestyle', label: 'Lifestyle & Vlogs', icon: 'lifestyle', order: 16, niches: [
        'Daily vlogs', 'Family', 'Parenting', 'Home & decor', 'Relationships', 'Pets',
      ]),
      ProfileCategory(id: 'news', label: 'News & Culture', icon: 'news', order: 17, niches: [
        'Local news', 'Politics', 'Culture & heritage', 'Commentary', 'Podcasts',
      ]),
      ProfileCategory(id: 'faith', label: 'Faith & Inspiration', icon: 'faith', order: 18, niches: [
        'Sermons', 'Worship', 'Motivation', 'Poetry & spoken word',
      ]),
      ProfileCategory(id: 'cars', label: 'Cars & Motors', icon: 'cars', order: 19, niches: [
        'Car reviews', 'Motorbikes', 'Repairs', 'Car culture',
      ]),
      ProfileCategory(id: 'property', label: 'Property & Homes', icon: 'property', order: 20, niches: [
        'Real estate', 'Interior design', 'Building & construction', 'Rentals',
      ]),
    ],
  );
}

/// Icon keys the server may use. Unknown keys show a plain category icon.
const profileOptionIcons = <String, IconData>{
  'music': Icons.music_note_rounded,
  'dance': Icons.nightlife_rounded,
  'comedy': Icons.theater_comedy_rounded,
  'film': Icons.movie_creation_rounded,
  'fashion': Icons.checkroom_rounded,
  'beauty': Icons.face_retouching_natural_rounded,
  'tech': Icons.memory_rounded,
  'gaming': Icons.sports_esports_rounded,
  'business': Icons.business_center_rounded,
  'shop': Icons.storefront_rounded,
  'food': Icons.restaurant_rounded,
  'fitness': Icons.fitness_center_rounded,
  'health': Icons.health_and_safety_rounded,
  'sports': Icons.sports_soccer_rounded,
  'education': Icons.school_rounded,
  'art': Icons.palette_rounded,
  'photo': Icons.photo_camera_rounded,
  'travel': Icons.flight_takeoff_rounded,
  'lifestyle': Icons.local_florist_rounded,
  'family': Icons.family_restroom_rounded,
  'pets': Icons.pets_rounded,
  'news': Icons.newspaper_rounded,
  'podcast': Icons.mic_rounded,
  'faith': Icons.auto_awesome_rounded,
  'cars': Icons.directions_car_rounded,
  'property': Icons.home_work_rounded,
  'farming': Icons.agriculture_rounded,
  'books': Icons.menu_book_rounded,
  'science': Icons.science_rounded,
  'finance': Icons.savings_rounded,
};

/// Live options: updates in the app as soon as an admin saves them.
final profileOptionsProvider = StreamProvider<ProfileOptions>((ref) {
  return FirebaseFirestore.instance
      .collection('app_config')
      .doc('profile_options')
      .snapshots()
      .map((d) => d.exists && d.data() != null ? ProfileOptions.fromMap(d.data()!) : ProfileOptions.builtIn)
      .handleError((Object _) {}); // rules not deployed / offline: keep the built-in lists
});
