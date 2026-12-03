import 'package:flutter/material.dart';

import '../../shared/theme/app_theme.dart';

/// One gift. Prices are only shown here; the server (GIFT_CATALOG in
/// functions/src/liveStudio/gift_logic.ts) decides what is charged.
class GiftType {
  final String id;
  final String label;
  final IconData icon;
  final int coins;
  final List<Color> colors;

  /// Oneova's hand-drawn mark (lib/social_hub/gifts/gift_glyphs.dart) used
  /// instead of [icon] inside the gift art. [icon] stays as the plain fallback.
  final String? art;

  /// Heritage shelf: gifts drawn from African craft and landscape motifs.
  final bool heritage;

  const GiftType(this.id, this.label, this.icon, this.coins, this.colors, {this.art, this.heritage = false});

  /// 0 small · 1 medium · 2 big · 3 legendary: drives the animation size.
  int get tier => coins >= 1000 ? 3 : coins >= 100 ? 2 : coins >= 15 ? 1 : 0;
}

const _bp = [AppColors.brandBlue, AppColors.brandPink];
const _pink = [AppColors.brandPink, AppColors.brandPink];
const _blue = [AppColors.brandBlue, AppColors.brandBlue];

/// Ordered by price. Heritage gifts reuse existing price points.
const giftCatalog = <GiftType>[
  GiftType('rose', 'Rose', Icons.local_florist_rounded, 1, _pink),
  GiftType('thumbs', 'Thumbs up', Icons.thumb_up_alt_rounded, 1, _blue),
  GiftType('cowrie', 'Cowrie', Icons.spa_rounded, 1, _pink, art: 'cowrie', heritage: true),
  GiftType('spark', 'Spark', Icons.auto_awesome_rounded, 2, _bp),
  GiftType('coffee', 'Coffee', Icons.local_cafe_rounded, 3, _blue),
  GiftType('chai', 'Chai', Icons.emoji_food_beverage_rounded, 3, _pink, heritage: true),
  GiftType('heart', 'Heart', Icons.favorite_rounded, 5, _pink),
  GiftType('icecream', 'Ice cream', Icons.icecream_rounded, 7, _pink),
  GiftType('star', 'Star', Icons.star_rounded, 10, _bp),
  GiftType('sunrise', 'Savanna sun', Icons.wb_twilight_rounded, 10, _bp, heritage: true),
  GiftType('fire', 'Fire', Icons.local_fire_department_rounded, 15, _pink),
  GiftType('djembe', 'Djembe', Icons.music_note_rounded, 15, _blue, art: 'djembe', heritage: true),
  GiftType('balloon', 'Balloons', Icons.celebration_rounded, 20, _bp),
  GiftType('music', 'Mic drop', Icons.mic_external_on_rounded, 30, _blue),
  GiftType('kente', 'Kente weave', Icons.grid_view_rounded, 30, _bp, art: 'kente', heritage: true),
  GiftType('crown', 'Crown', Icons.workspace_premium_rounded, 50, _bp),
  GiftType('beads', 'Bead collar', Icons.radio_button_checked_rounded, 50, _pink, art: 'beads', heritage: true),
  GiftType('rocket', 'Rocket', Icons.rocket_launch_rounded, 100, _bp),
  GiftType('baobab', 'Baobab', Icons.park_rounded, 100, _blue, art: 'baobab', heritage: true),
  GiftType('trophy', 'Trophy', Icons.emoji_events_rounded, 199, _bp),
  GiftType('shield', 'Savanna shield', Icons.shield_rounded, 199, _pink, art: 'shield', heritage: true),
  GiftType('diamond', 'Diamond', Icons.diamond_rounded, 500, _bp),
  GiftType('car', 'Sports car', Icons.directions_car_filled_rounded, 1000, _bp),
  GiftType('castle', 'Castle', Icons.castle_rounded, 2500, _bp),
  GiftType('kilimanjaro', 'Kilimanjaro', Icons.landscape_rounded, 2500, _bp, art: 'kilimanjaro', heritage: true),
  GiftType('galaxy', 'Galaxy', Icons.blur_on_rounded, 5000, _bp),
];

GiftType giftById(String? id) => giftCatalog.firstWhere((g) => g.id == id, orElse: () => giftCatalog.first);
