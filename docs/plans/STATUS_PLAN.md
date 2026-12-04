# Status: a better way to share the moment

Written 2026-12-04 at CJ Josh's request ("enhance status features"). **Draft, waiting for decisions.**
Nothing built yet. Oneova's own design: blue first, pink for "new", "live" and money.

## What Status has today

- `stories` docs (`lib/backend/social/models/story.dart`, `story_service.dart`): photo/video, caption,
  music fields, privacy (public / followers / custom), sticker/poll/question/mention/link elements,
  likes, emoji reactions, replies, highlights.
- Two viewers that overlap: `lib/feed/widgets/story_viewer_screen.dart` (763 lines) and
  `lib/social_hub/feed/story_view_screen.dart` (278 lines). Stories row on Home.
- **Problems:** `viewers` and `likes` are lists inside the story doc (one doc grows with every viewer, and
  every viewer can read who else viewed); two viewers to keep in step; many model fields (polls,
  questions, music) are not shown or not editable in the composer.

## What to add (suggested)

### 1. Owner view of your own status
- Bottom bar: **views** (tap → who viewed, newest first, with their reaction), **Boost**, **Share**,
  **More** (save, delete, add to highlight, who can see).
- **Boost** uses the same ad system as reel Boost (`FILMS_PLAN.md`): pick reach, days and budget from the
  Oneova Wallet. A short tip appears only when a status is doing better than your usual ones
  ("More people than usual are watching this. Boost it?"), never on every status.
- Small **numbers line**: views, replies, reactions, link taps, new followers from it.

### 2. Making a status
- One composer for camera, gallery and text-only status (coloured background, Oneova fonts).
- **Music**: pick a sound from Oneova's sound library; the name shows at the top
  ("♪ song · artist", tap → use this sound).
- Stickers that work: poll, question box, quiz, countdown, mention, location, link, **product** (from
  your shop, opens it in 3D), **Go Live reminder**.
- Cut a long video into 60-second parts automatically. Draft saved as you go.
- Who can see: Everyone, Followers, Close friends (new list), or Hide from chosen people.

### 3. Watching
- One viewer (the two merge). Hold to pause, tap sides to move, swipe up to reply privately in chat,
  quick emoji row. Mute remembered. Auto-play next person's status.
- Replies go to Chat as a reply card with the status picture.
- Text and captions translated to the viewer's language (same translator as reels).

### 4. Keeping them
- **Highlights** on the profile (named circles with a cover), and a private **archive** of every past
  status (only you see it), so you can re-share a memory.

### 5. Shops and creators
- Shops can post a status with product stickers; buyers tap → product in 3D → buy.
- Status numbers appear in the Dashboard (Content tab) and count toward the weekly **Stories** goal.

## Data changes (security first)
- Views move to `stories/{id}/views/{viewerId}` (one doc per person, so each person counts once);
  only the owner reads the list. Counters (`viewCount`, `replyCount`, `reactionCount`) are kept by the
  server. Likes/reactions the same way.
- Expiry after 24 h kept by a scheduled clean-up; highlights and the archive keep a copy for the owner.
- Teens: status visible to followers only, no Boost, no product stickers.

## Questions for CJ Josh
1. Name it **Status** everywhere (today the code says "stories"; the app shows both)?
2. Boost on status in this version, or later with reel Boost?
3. Close friends list: yes or no?
4. Keep 24 hours, or let people pick 6 / 12 / 24 / 48 hours?

## Build order (after the decisions)
1. Merge the two viewers into one, with the owner bar (views, Boost placeholder hidden until Boost ships, Share, More).
2. Views/likes into subcollections + server counters + rules (migrate old docs).
3. Composer: text status, music, working stickers, drafts.
4. Highlights + archive on the profile.
5. Product stickers and Dashboard numbers; Boost when the ad system is live.
