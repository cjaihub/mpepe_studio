# Oneova build log

The running record of the current build. Rules: `.agents/rules/oneova_build_vision.md`.
Take the first step that isn't ✅, do it fully, then update this file in the same commit.

Status: ✅ done · 🔨 in progress · ⏳ next · ⛔ blocked (says why)

## ⚠️ Security first (do before new features)
- 🔨 S1. Gemini key leak: app side done. No direct Gemini calls are left in the app. Text, vision,
  dictation and self-repair go through OpenRouter (the user's own key, or the `aiProxy` server proxy).
  Live voice/video stays on Vertex (`FirebaseAI.agentPlatform` live models). The keys are removed from
  `.env`, a saved Gemini key is deleted on startup, and `release.sh` refuses `GEMINI_*`, `GOOGLE_AI_*`
  and `*SECRET*` values. Left: delete the old key in Google AI Studio (it is in builds 1–34).
- ✅ S2. Server text AI moved to OpenRouter (`google/gemini-2.5-flash` via `OPENROUTER_API_KEY` secret in `functions/src/vertexAi.ts` and `functions/src/globalOptions.ts`), keeping Vertex for live models and embeddings. Deployed all 13 AI Cloud Functions (`aiProxy`, `aiGateway`, `ovaAgentExecuteTurn`, `voiceTidy`, `chatAssist`, `suggestProfileDetails`, `studioCaptions`, `studioTranslate`, `reelTranslate`, `globalSemanticSearch`, `shopChatSend`, `processAiCommand`, `generateAbTests`) and verified live on both Mobile (`FirebaseAuth`) and macOS Agent Desk (`DesktopFirebaseRestClient`).

## Stage F: Language and location awareness
- ✅ F6. Automatic cache clean-up (`lib/shared/services/auto_cache_cleaner.dart`): leftovers older than a
  day, a 400 MB cache budget (Reels videos first, then thumbnails and images), runs after start and when
  the app is hidden, at most every 6 h; on/off and "Clean up now" in Settings → Storage. Self-repair now
  uses it instead of deleting the whole temp folder (which could break recordings and uploads).
- ⏳ F7. Interest profile for discovery: waiting for your decision (it changes the Ova vault privacy rule).
- ⏳ F1. First run and sign-in: phone language + detected country set the account's language, country,
  currency and time zone (one tap to confirm or change).
- 🔨 F2. Ova voice now gets the local time, day and phone language every turn and replies in the
  language spoken. City and country (coarse, with location on) still to add.
- ✅ F5. Ova Live has no time limit: it carries on in memory, or reloads the last voice conversation
  saved to the account after a restart. It knows the account (name, handle, verified, audience, account
  type, ID-check status; never balances or documents), recent activity and reminders, and location
  when allowed. When the user goes quiet it sleeps (mic off) after 90 s, or 45 s if it asked a question,
  and asks the question again when called back.
- ✅ F4. Ova Live carries on where it stopped (conversation kept 30 min after closing), answers "what's
  happening / progress / is it done" instantly from the task centre, knows all background work each
  turn, and says when background work finishes mid-session. Dictation: Vertex first (fastest, no key in
  the app), OpenRouter backup. Removed the dead calling overlay, its voice service and the old live
  overlay.
- ⏳ F3. App text in local languages (Swahili, French, Arabic, Hausa, Yoruba, Amharic, Portuguese…) with
  `flutter gen-l10n`; the language setting actually switches the app.

## Stage A: Focus the app (this version)
- ✅ A1. Vision and rules every agent follows (`.agents/rules/oneova_build_vision.md`, linked from `AGENTS.md`).
- ✅ A2. Removed studio management: YouTube manager screens, video and audio production, team tab, CRM,
  communication manager, and unused hub, drawer and studio hub screens. Fixed links to pages that never
  existed (`/creator_studio/*`, `/communication/*`) in the Reels author panel and deep links. Old routes redirect (`/yt/*` → `/social_hub`,
  `/video/*` and `/audio/*` → `/create/studio`, `/hub/team` → `/hub/home`).
- ✅ A3. Shared compact UI parts in `lib/shared/widgets/compact/`.
- ✅ A4. Settings and Me on compact rows. Settings: `CompactGroup`/`CompactRow` (50 px rows), quick
  controls as one wrap of chips, the health card only shows when something needs attention (summary
  first, issues and Fix on tap), slim profile row. Me sidebar: plain row icons, stats on one text line,
  borderless quick actions, unread as pink dots. All routes, health dots and live hints kept.

- 🔨 A5. Ova knows who built Oneova: one shared founder text (`functions/src/ovaIdentity.ts` and
  `lib/ova_assistant/ova_identity.dart`, kept identical by `test/ova/ova_identity_test.dart`) goes into
  every Ova conversation prompt: Ova Agent, Ova chat and voice, screen help, shop assistant, Oneova ID guide,
  map, media, support and the AI gateway. Ova says CJ Josh (Aboul Tuyizere) created Oneova and never
  credits features to other companies. Changes in the same step:
  - The "Ova Wispr Flow" dictation mode is now "Ova Flow".
  - Error messages no longer say "add your Gemini/OpenRouter key".
  - The "Open Gemini…" button is now "Start voice".
  - Old names (ONEROVA, ONEOVA, MPEPE Studio) in AI prompts are fixed.

  Deployed 2 Dec 2026, 05:31 EAT (with the user's OK): `ovaAgentExecuteTurn`, `chatAssist`, `shopChatSend`,
  `supportAgentTurn`, `aiGateway` and `processAiCommand` are all updated, with no new errors. The app-side
  prompts reach phones in the next build after 50.

  Left:
  - ✅ Server AI is back (fixed 3 Dec 2026). OpenRouter had stopped serving `google/gemini-2.5-flash`. The
    server now asks for `google/gemini-3.5-flash-lite` first, then `google/gemini-3.8-flash`, and moves on only
    when a model is gone. The list is in `functions/src/vertexAi.ts`, can be changed with the `OPENROUTER_MODELS`
    setting, and is checked by `functions/src/__tests__/ai_models.test.ts`. All 83 functions that use the AI
    helper were redeployed on 3 Dec 2026 with the user's OK. Live check: support Ova now answers "Who built
    Oneova?" with CJ Josh (Aboul Tuyizere).
    `lsComment` and `lsLivekitWebhook` were left out because another session deployed them later.
  - ⛔ The Vertex backup still fails: every model returns 404 for the project. Model access has to be turned
    on in Google Cloud; until then OpenRouter is the only working path.
  - The app still has old model names hard-coded in `lib/` (for example `ai_brain_service`). Fix in the next
    build.
  - The AI settings and voice-model screens still show provider and model names. They move to the web
    admin in the Step 1 clean-up.

## Stage B: Compact UI everywhere (one area per release, each checked in light and dark)
- 🔨 B1. Business portal and shop tools (next).
- ⏳ B2. Chats: bubble padding 10–12, inline small previews for links, payments, gifts and reels;
  AI suggestion chips as one thin row only when useful.
- ⏳ B3. Ova and AI Lab: replies without boxes, tool results as one-line summaries, small orb,
  agents in the same Ova screen (`lib/ova_assistant/main_interface/`).
- ⏳ B4. Live: narrow faded comments, small gift pill, compact deal bar, seller tools in a sheet.
- ⏳ B5. Reels (locked layout, see `.agents/rules/oneova_home_launch_screen.md`): only shrink controls and
  fade extras after inactivity.

## Stage C: My computer inside Ova (security first)
Existing code: `lib/hub/phone_controller/`, `lib/hub/live_control/`, `lib/desktop_agent/`,
`functions/src/ovaAgentBridge.ts`.
- ⏳ C1. Security review of the control path: pairing is account plus device bound, sessions expire,
  either side can stop at once, commands are checked on the desktop against an allow list, signalling
  rules are owner-only, and media is end-to-end encrypted. Write findings into this file before C2.
- ⏳ C2. Control icons in the Ova overlay: live screen, mouse pad, voice keyboard, shortcuts. One tap opens
  each; no separate screens needed.
- ⏳ C3. Works across networks: TURN relay fallback verified on mobile data (no same Wi-Fi needed).
- ⏳ C4. Natural-language computer commands: Ova plans in the background, shows one animated activity
  line, and asks before risky actions (delete, send, buy, install).
- ⏳ C5. Media back in chat: screenshots, recordings, files and audio from the computer shown inline and small.

## Stage D: Oneova Pay, Globe ID, Merchant Hub, Sentinel
Design: `docs/payments/platform/` (architecture, security model, schema and API, code and deployment).
- 🔨 D0. Test money kept apart from real money (`docs/payments/TEST_MONEY.md`). Built on branch
  `claude/pay-test-money-apart`, server tests pass, not deployed. Each country is on test money until
  it is listed in `PAY_LIVE_COUNTRIES`; test money has its own balances and never reaches a real
  partner or the Postgres ledger. Left: deploy (with approval), then run `payTestMoneyTool` move_old once.
- 🔨 D4a. One Oneova account for money (`docs/payments/SEND.md`), same branch: send and request by
  @name or a sealed Oneova code, every payment signed by the phone's key after face or fingerprint,
  daily limits by level, quiet risk checks. Server and app calls done with tests; screens next.
  Needs a Cloud KMS key for the code seal (with approval).
- 🔨 D6. Oneova cards (`docs/payments/CARDS.md`), same branch: make an Oneova Visa card in a few
  taps (18+, ID check, face or fingerprint), details for 30 s behind face or fingerprint with
  screenshots blocked, freeze, limits and switches, card pocket, purchase list. Every purchase
  is approved by our ledger, test cards spend test money only. One partner adapter; only the
  test partner exists (no real card numbers). Server, tests and screens done; not deployed.
  Next: a real card partner's sandbox once signed.
- 🔨 D1. Device binding: built and deployed to `mpepe-2b4bd`, ready to try on a phone.
  - Server `functions/src/pay/devices.ts` (+ pure checks and tests in `devicesLogic.ts`): challenge,
    register with Google key attestation (secure chip, our app, our challenge, needs a biometric,
    Google root, not revoked), trust after a fresh email code, 24 h cool-down for large payments on
    extra phones, verify, list, revoke. `verifyDeviceApproval()` is ready for D2.
  - Android `DeviceKeyChannel.kt`: P-256 key in StrongBox or TEE, every signature needs a strong
    biometric, new fingerprints invalidate the key. iOS not done yet (Secure Enclave + App Attest).
  - App `lib/pay/security/` (device key, service, live face card with mesh that follows the real
    checks) and `/id/devices` (Payment phones, linked from Oneova ID).
  - Left: try on a real phone, iOS.
- ⏳ D2. Payment requests with biometric approval and countdown, success screen (`003_pay_core.sql`).
  Approval uses the face card + `verifyDeviceApproval()`. After each payment, a payment report for
  both sides: written from the server's own records (ledger journal, approval, risk decision), with
  plain-language wording added by AI that can't change any fact. Every step is stored as a
  `payment_events` row and published on Pub/Sub so other systems (merchant webhooks, admin, analytics)
  can follow it.
- ⏳ D3. Signed receipts and verify.
- ⏳ D4. Send by Oneova ID, personal QR.
- ⏳ D5. Sentinel rules and admin review queue; App Check enforcement; KMS for funding methods.
- ⏳ D6. Merchant Hub: sales from the ledger, refunds, staff roles, statements.
- ⛔ Release to production waits for the Play organization account.

## Stage E: Location and discovery (design: `docs/architecture/location_discovery.md`)
- ✅ E0. KYC country auto-detect (on-device: GPS + geocoder, network, SIM, phone, region), modern KYC
  inputs, signals + mismatch flag stored for reviewers. Removed the unencrypted ip-api.com lookup.
- ✅ E1. Server door for Maps (`mapsGateway` in `functions/src/mapsGateway.ts`: `geoSearch`, `geoNearby`, `geoReverse`, `geoRoute`, `geoTimezone`), with Firestore caching and rate limits. Enabled Geocoding, Routes, Places and Time Zone APIs in Google Cloud Console (`mpepe-2b4bd`), stored `GOOGLE_MAPS_SERVER_KEY` in Secret Manager, deployed `mapsGateway(us-central1)`, and wired `geo_services.dart` to use `mapsGateway` first with OSM fallback.
- ⏳ E2. Location privacy settings and coarse geo cells on posts, lives and shops (set by Functions).
- ⏳ E3. Shops that deliver to you (delivery zones, Routes matrix ETA).
- ⏳ E4. Live near you row.
- ⏳ E5. Local slot in For You, Thompson-sampling exploration, travel mode.
- ⏳ E6. Restrict the Firebase Android API key to the app package and signing SHA-256 (console).

## Stage G: Multilingual chats and translated calls (design: `docs/architecture/translated_calls.md`)
- ✅ G1. Chats: on-device language detection (ML Kit Language ID, `lib/shared/language/language_detector.dart`).
  Messages in a language you don't read show "Translate from Swahili" (one tap). The per-chat
  auto-translate now sends only foreign-language messages to the AI. Left: "I read these" languages and
  an all-chats switch in Settings → Chat.
- ⏳ G2. Calls: live translated captions over the call's encrypted data channel (check mic sharing on
  real phones first).
- 🔨 G3. Live translated calls: built, not tried on phones yet.
  - Each call connection has a negotiated, encrypted data channel (`webrtc_connection_manager.dart`).
  - Phones swap their language (Settings → Language, else the phone's). When languages differ,
    translation starts by itself. The speaker's phone takes the mic from the call and streams it to
    Vertex Live (one session per listener language, at most two). The translated voice and captions go
    to each listener over the data channel. The listener mutes the original and plays the translation;
    same-language listeners get the original voice the same way.
  - Top-bar translate button: turn off for this call, pick the translated voice (4 preset voices).
    Two-line captions above the controls.
  - Code: `lib/backend/calling/interpreter/`, `lib/inbox/calling/widgets/call_interpreter_ui.dart`.
  - Left: test on two phones (echo, delay, group calls). Turn on App Check enforcement for Vertex.
- ⏳ G4. Speaker's own voice: closest preset voice now; exact voice cloning needs Google approval and
  each speaker's consent. 🤝

## Stage H: Reel translator
- ✅ H1. Server: `reelTranslate({postId, target})` (`functions/src/reelTranslate.ts`, pure parts in
  `reelTranslateLogic.ts` with node tests). Each reel is translated once per language and cached at
  `content|posts/{id}/translations/{lang}` (caption without hashtags, hashtags kept, plus the caption
  track from `transcripts/default` when there is one). Text goes through OpenRouter via the
  studioTranslate helper. Source language detected once and stored on the reel (`sourceLanguage`,
  re-detected if the caption changes). Limits: 300 calls / 10 min, 60 new translations / hour per user.
  Private reels: only the author. Rules: clients read translations, only Functions write. Deployed to `mpepe-2b4bd`.
- ✅ H2. App: the Reels caption shows in the viewer's language with "Translated from X · See original"
  (`lib/feed/widgets/reel_translated_caption.dart`); the CC overlay uses the translated track. Language
  is detected on the phone first, so reels you can read never call the server.
- ✅ H3. Settings → Language: "Translate reels automatically" and "Translate into" with a searchable
  list of world and local languages (`lib/shared/language/world_languages.dart`); default is the
  phone language.
- ✅ H4. Deployed `reelTranslate`, `studioTranslate` and `firestore.rules` to `mpepe-2b4bd`; ready to verify on a phone with a Swahili or Yoruba
  reel. Clients can't read `transcripts/default` yet, so the overlay's own fallback track is still built
  from the caption.

## Stage I: 3D and shops
Audit 2026-11-14 (photo → 3D, product background removal, AI 3D, live shop stage, `/shops` feed).

What was broken:
1. Photo → 3D called **Meshy** (third-party 3D SaaS, against the self-hosted rule), with the platform key
   `MESHY_API_KEY` or a seller's own linked Meshy key. The library screen asked sellers to paste a Meshy key.
2. The self-hosted 3D service (`packages/three_d_service`, GPU `packages/three_d_model_server` with TRELLIS /
   TripoSR, `infra/three_d.tf`) exists only on the unmerged `claude/oneova-3d-shops-ai` branch. That branch
   is based on the older marketplace branch: a straight merge would delete about 12k lines of shops work
   that is on this branch. Its model server has not run on a GPU yet.
3. Product background removal fell back to the **selfie (people) model** when the subject model wasn't
   ready. On a shoe or a bag that finds nothing, so the seller got an all-white photo marked "cleaned".
   No check that the cut-out kept anything. iOS has no cut-out at all (keeps the photo as taken).
4. Photo upload progress for 3D jumped once per photo; jobs whose worker died waited 40 min to fail.
5. `/shops` feed: live sellers first never worked once any live host had no open shop (one denied
   read failed the whole batch, silently). Paging could stall on a page with nothing new.
6. Live shop stage drew everything full-bleed over the video; the live title wasn't shown while watching.

Plan and status:
- ✅ I1. Photo → 3D runs only on Oneova's own GPU model server (`functions/src/models3d/providers.ts`,
  pure parts in `engineLogic.ts` with node tests). Same wire contract as `three_d_model_server`
  (`POST /v1/tasks`, `image_to_3d`, `gs://` inputs, GLB written into the model's own folder). Called
  with a Cloud Run ID token (only `.run.app` https URLs accepted). The worker waits for the GPU (8 min
  cap), shows a steady progress estimate, then optimizes as before. Off until `MODEL3D_SERVER_URL`
  (env or optional secret) is set: photos are kept, the library says "switching on", "Build now" later.
- ✅ I2. Seller key linking retired: `model3dLinkProvider` answers that nothing needs linking;
  `model3dUnlinkProvider` clears a key saved by an older version. App: Meshy sheet removed, one quiet
  status line instead (`model3dBuilderProvider`).
- ✅ I3. Background removal: products accept only the subject model, and only when 2–97% of the photo is
  kept (`isUsableCutout`, tests in `test/shops3d/product_photo_test.dart`). Otherwise the photo is kept as
  taken and the 3D photo sheet says which angle kept its background.
- ✅ I4. Byte-level upload progress for 3D photos; stuck jobs fail after 20 min (the worker keeps the job
  fresh while the GPU works); sweep every 5 min.
- ✅ I5. Live shop stage in the framed design (`shop_stage_view.dart`: `StageFrameBackdrop`, `StageFrame`):
  what's on above the frame (back, shop avatar with pink live ring, live title, shop + badge, LIVE,
  viewers, Follow), then the live video, 3D product, rail (love, gifts, save, share, cart), chat, deal,
  shelf and product card inside a 25 px frame. Widget tests in `test/shops3d/shop_stage_frame_test.dart`.
- ✅ I6. `/shops` feed uses the same frame and backdrop (empty and error states too); live-first fixed
  (each shop read fails on its own); short page ends paging; "Couldn't load more shops · Retry".
- ⛔ I7. Deploy the changed functions (`model3dGenerate`, `model3dResume`, `model3dWorker`, `model3dSweep`,
  `model3dEngineStatus`, `model3dLinkProvider`, `model3dUnlinkProvider`): waiting for the user's OK.
  Then remove the `MESHY_API_KEY` secret and decide whether to delete old `model3d_keys` docs (user data).
- ⛔ I8. Switch photo → 3D on: needs the user's go-ahead for GPU cost. Build and deploy
  `three_d_model_server` (TripoSR on Cloud Run GPU L4 first, scale to zero; TRELLIS later), IAM-only
  invoker = functions service account, `OVA3D_ALLOWED_BUCKET` = the app bucket, then set
  `MODEL3D_SERVER_URL`. Bring the full 3D Intelligence Service (editor, versions, product AI) over from
  `claude/oneova-3d-shops-ai` by porting, not merging.
- ⏳ I9. Check on a phone: product photos with a plain and a busy background, a live shop with deals,
  gifts and chat, light and dark mode. iOS cut-out (Vision `VNGenerateForegroundInstanceMaskRequest`).

## Session notes
- 2026-12-04 (build 53, branch `claude/release-53` = build 52 + `claude/me-profile-settings` +
  `claude/africa-films-plan` (Dashboard steps 1–3) + `claude/ova-founder-deploy` + plan docs). Me tab →
  Profile & Settings; Earnings stat → `/dashboard?tab=money`. Uploaded 1.0.0 (53) to Play internal.
  - **Admin website:** new "Dashboard & money" tab on oneova.site/admin
    (`documentation_web/src/admin/DashboardMoneyAdmin.jsx`), read-only: platform totals and per-day
    chart from `creator_daily`, new accounts/posts, money held in wallets, withdrawals by status and
    waiting, top creators by views and gifts, account lookup (reason required, logged in
    `admin_audit`). Server: `adminPlatformSummary`, `adminAccountLookup`
    (`functions/src/admin/dashboardAdmin.ts`), deployed. Hosting deployed from a full copy of the
    live site with the new build on top (no live file removed). Money control (hold/release,
    approvals), fake-activity checks and reports are still to build.
  - **Still not deployed:** Dashboard step 3 counters + read rules (blocked by the permission check;
    command in the step 3 note below). Live rules were checked: identical to release 52 apart from
    these new read rules.
  - Status plan drafted: `docs/plans/STATUS_PLAN.md` (waiting for decisions).
- 2026-12-04 (branch `claude/me-profile-settings`, not in a build yet): **Me tab is now Profile & Settings** (`/me`,
  `lib/social_hub/me/me_hub_screen.dart`) instead of the side drawer. Profile tab: hero card, tappable Followers ·
  Following (new `/me/follows` list) · Likes · Earnings (opens the Dashboard Money tab, `/dashboard?tab=money`; the one Dashboard), quick
  actions, Money / Social / Shop / Ova Connect groups. Settings tab: search, quick switches, 9 groups (Shop kept apart).
  Profile editor: username now checked + claimed via `OneovaUsernameService` (invalid/taken names are never saved);
  business fields moved out to Store settings → new "Business details" tab (`users/{uid}.businessDetails`), and
  Shipping & policies now autosaves (no Save button). Old drawer file still exists but is no longer opened.
- 2026-12-04 (build 52, branch `claude/release-52` = build 51 + `claude/live-studio-fixes`): uploaded 1.0.0 (52) to Play internal.
  - **Root cause of "Joining live…" forever + empty host camera:** the self-hosted LiveKit VM `oneova-livekit-1`
    (`africa-south1-a`, `wss://34-35-100-54.sslip.io`) had been stopped since 2026-11-29; `lsToken` kept succeeding
    every ~3 min while the room connect failed. Started again on 2026-12-02 (same IP). If lives hang again, check
    `gcloud compute instances list --project=mpepe-2b4bd` first.
  - **App fixes (`lib/social_hub/live/studio_v2/`):** join banner shows "Can't reach the live · Tap to retry" after a
    fatal join error or 25 s; empty goods table only in Sell Live (`liveKind: shop`); table tag no longer cut (Spacer
    removed); no duplicate "On the table" heading; phone comment bar drops sparkles/GIF when narrow so Send isn't covered.
  - Building in a worktree needs the untracked `.env`, `android/key.properties`, `android/app/upload-keystore.jks`
    and `android/play-service-account.json` from the main checkout (linked, not copied).
- 2026-12-04 (Dashboard step 1, branch `claude/africa-films-plan`, plan `docs/plans/DASHBOARD_PLAN.md`):
  new `/dashboard` (`lib/social_hub/dashboard/dashboard_screen.dart`) with Overview (the insights
  screen, embedded), Money (wallet holds, payouts, gifts) and Content (all clips, sortable). Own
  profile button "Earnings" → "Dashboard"; Monetize removed from the profile menu and feed side
  panel; Insights/Analytics menu items open the Dashboard. `/profile/earnings`, `/profile/monetization`
  → `/dashboard?tab=money`, `/creator/insights` → `/dashboard`. Deleted the unused
  `CreatorStudioService` (made-up numbers) and its model. Payment deep link went to a missing
  `/studio/monetization` route; now the Money tab. Not tried on a phone. Next: step 2 (Audience,
  Engagement from real data). Known: `deep_link_resolver_test` video case already failed before.
- 2026-12-04 (Dashboard step 2): Audience tab (followers, net change, follows per 1,000 views,
  gained/lost per day, best weekdays over 90 days, top supporters from gift ledger `fromUid`) and
  Engagement tab (reaction rate, watched to the end, average watch, likes/comments/shares split,
  reactions per view each day, best time to post, clips people react to most). Logic in
  `lib/backend/money/dashboard_logic.dart`, tests `test/money/dashboard_logic_test.dart` (7 pass).
  Countries/languages/age groups wait for server totals (step 3). Known: `wallet_and_insights_test`
  "earnings cheer" wording already failed before. Not tried on a phone.
- 2026-12-04 (Dashboard step 3, server counters, NOT deployed): `functions/src/creator/insights.ts` +
  `insightsLogic.ts` (tests `__tests__/insightsLogic.test.ts`, 6 pass; all server tests 195 pass).
  New: `content_daily/{postId}/days/{day}` (per-post daily views/plays/watch/likes/comments/shares,
  `src.*`), `content_stats/{postId}.stop.*` (where people stopped, 5% steps), `hours.hHH` and `src.*`
  on `creator_daily`, `creator_audience/{uid}` (followers by country, language, age group, kept on
  follow/unfollow; callable `insightsAudienceRefresh` recounts up to 5,000 followers once a day).
  Feed sends the play source (`forYou`/`following`). Rules: author/owner read, server write.
  App: Audience tab (sources, local viewing hours, countries/languages/ages once 100 followers are
  counted, groups under 10 → Other), clip page (where people stop, where viewers came from).
  To go live (needs OK): `firebase deploy --only firestore:rules,functions:insightsOnView,functions:insightsOnLike,functions:insightsOnUnlike,functions:insightsOnShare,functions:insightsOnComment,functions:insightsOnFollow,functions:recordWatchTime,functions:insightsAudienceRefresh`.
- 2026-11-29 (Play org account readiness + smart permissions, branch `claude/play-org-compliance`):
  - **Play readiness:** real account deletion (`deleteMyAccount` in `functions/src/accountDeletion.ts`; refuses while wallet money, earnings or a payout is pending; keeps legally required payment records), notices before notification access and screen control, advertising ID removed from the manifest (no ads), storage permission capped at Android 12, partial photo access on Android 14+. Play Console steps in `docs/play/ORG_ACCOUNT_PLAY_CHECKLIST.md` (links use `oneova.site`). **Not deployed yet:** `firebase deploy` failed because billing is off on `mpepe-2b4bd`, and live functions were returning 500/503 on 2026-11-29.
  - **Smart permissions (`lib/shared/permissions/oneova_permissions.dart`):** one helper remembers per signed-in person on this phone what was asked and the answer. Startup asks (notifications via FCM, full-screen call alerts, Bluetooth on calls) happen once; the full-screen call page no longer opens on every launch. Tapped features explain once, then ask Android, then offer Settings when blocked. `OvaPermissions.ensure`, the mic requests (Ova sheet, voice session, voice typing, reel comments, analytics search, AI voice manager, Wispr flow) and the Live device check go through it. New **Settings → App permissions** (`/settings/permissions`, `AppPermissionsScreen`) shows Allowed / Not asked yet / Not allowed / Turned off for each one, refreshes when you come back from Android Settings, and links to Ova abilities.
- 2026-11-17 (Africa Creator Economy reposition, Live Home Demo w/ reference PNGs & Live AI → `/admin` Human Handoff):
  - **Messaging & Real-Feature Alignment:** Repositioned `https://oneova.web.app` around Oneova's mission — building Africa's creator monetization economy (`Oneova 3D Shops`, `Oneova Wallet & Mobile Money`, `Oneova Global ID`, `Live Stage & Gifts`, `Feed & Remix`, `Encrypted Chat`, and `Ova Live AI`), removing unaligned generic hype ("4K video editor", "Creator Rooms", retired payment rails) and stripping unnecessary third-party company names across `Hero.jsx`, `Navbar.jsx`, `FeaturesGrid.jsx`, `AboutUs.jsx`, `Footer.jsx`, `HelpCenterHub.jsx`, `DesktopDownloads.jsx`, `DocsPortal.jsx`, `platformCatalog.js`, `documentation_web/index.html`, and `public/legal.html`.
  - **Enhanced Interactive Home Demo (`PhoneMockup.jsx` + Live Firestore):** Replaced old mockup chrome with the locked `OneovaBottomNav` (`Reels | Chat | STUDIO(+) | Wallet | Me`), integrated Light/Dark official high-res `Live Studio` + `Presenter's Goods` reference PNGs (`live-stage-dark.png`, `live-stage-light.png`, `live-studio-wide-dark.png`, `live-studio-wide-light.png` copied from `docs/live-studio/reference exaclt/`), and wired `useLiveShowcaseData` (`publicDocsClient.js`) to stream real live open `biz_shops` & `products` & public `content` safely into the interactive demo alongside `Oneova Wallet & Pay` (`KES`/`NGN`/`GHS`/`UGX`/`USD`) and `Oneova Global ID` screens.
  - **Live AI Support Agent + Real-Time `/admin` Human Takeover:** Upgraded `functions/src/supportTickets.ts` with `supportAgentTurn` (`generateVertexContent` tool-calling agent checking live signed-in user Account/KYC, Wallet/Payouts, 3D Shop setup & featured-item auto-repair, live `platform_cms_docs`, and seamless `escalate_to_human_admin`), `supportSessionSendMessage`, and `pollSupportSession`; extended `firestore.rules` (via `firestore-rules-author`) with immutable `/support_tickets/{ticketId}/messages/{messageId}` live chat rules and `escalated_human` status; updated `OvaAssistantWidget.jsx` with lazy Google Sign-In for live diagnostics + real-time escalated human chat sync; and upgraded `/admin` `SupportTicketsAdmin.jsx` with prioritized `LIVE HUMAN` escalations, AI diagnostic briefs, and real-time human takeover chat.
- 2026-11-17 (Help Center portal overhaul, `/admin` isolation & security hardening):
  - **Oneova Help Center & Guided Portal (`documentation_web/` -> `public/` -> `https://oneova.web.app`):** Cleaned and tightened the responsive header (`Navbar.jsx`, `<=1140px` mobile drawer), upgraded the pitch and user flow (`Hero.jsx` -> `#help` `HelpCenterHub.jsx` -> `#docs` `DocsPortal.jsx` -> `#features` -> `#desktop` -> `#about`), built a TikTok-inspired Oneova-branded Help Center (`HelpCenterHub.jsx`: live dropdown search across FAQs & guides, collapsible 2-column FAQs, 6 category cards + "See other topics", Support Tickets modal), redesigned `OvaAssistantWidget.jsx` into a modern Light/Dark floating Support Drawer with a 2×4 quick issue triage grid, and enhanced `DocsPortal.jsx` with a Guided Onboarding Journey strip, numbered Table of Contents with live vertical scroll-progress indicator, collapsible mobile/tablet "On This Page" bar, and Helpful/Ticket actions.
  - **Admin Isolation (`/admin` only) & Security Hardening:** Stripped all `/?admin=1`, `Cmd+Shift+E`, `useCmsAdminAuth`, `AdminCmsModal`, and `"Admin Live CMS"` links/code from public React bundles (`App.jsx`, `Navbar.jsx`, `Footer.jsx`, `DocsPortal.jsx`, `PolicyModal.jsx`, `documentation_web/index.html`) and static pages (`public/legal.html`, `public/js/live-legal-sync.js`); removed dead unreferenced legacy scripts (`public/js/app.js`, `public/css/style.css`); consolidated `User feedback`, `Support tickets` (`SupportTicketsAdmin.jsx`), and `Docs & rules CMS` exclusively inside lazy-loaded `/admin` (`AdminDashboard.jsx`); added DOMParser HTML XSS sanitization (`sanitizeHtmlFragment`) for `htmlOverride` rendering; added HTTP security headers (`X-Content-Type-Options`, `X-Frame-Options`, `Referrer-Policy`, `Permissions-Policy`, `/admin{,/**}` `X-Robots-Tag: noindex, nofollow, noarchive` + `Cache-Control: no-store`) in `firebase.json`; added rate-limited Cloud Functions `submitSupportTicket` and `lookupSupportTicket` (`functions/src/supportTickets.ts` with SHA-256 `pinHash` + `crypto.timingSafeEqual`); and delegated `firestore.rules` hardening to `firestore-rules-author` (adding strict `/support_tickets` rules, closing the `isAdmin` privilege-escalation gap in `/users/{uid}` & `isWishAdmin()`, and tightening `moderation_tickets` & `moderation_cases` validation + non-anonymous checks). Verified `NativePluginServer` binds strictly to `127.0.0.1:8080` (`lsof` loopback check).
- 2026-11-17 (desktop permissions & multi-screen): Fixed OS permissions and multi-monitor/storage control across macOS and Windows Desktop Agent:
  - Added full macOS privacy usage descriptions (`NSDesktopFolderUsageDescription`, `NSDocumentsFolderUsageDescription`, `NSDownloadsFolderUsageDescription`, `NSRemovableVolumesUsageDescription`, `NSNetworkVolumesUsageDescription`, `NSPhotoLibraryUsageDescription`, `NSCameraUsageDescription`, `NSLocalNetworkUsageDescription`, `NSScreenCaptureUsageDescription`) in `macos/Runner/Info.plist` and matching entitlements (`disable-library-validation`, `allow-jit`, `network.server`, `device.camera`, `files.user-selected.read-write`, `files.downloads.read-write`, `photos-library`) in `Release.entitlements` and `DebugProfile.entitlements`.
  - Implemented native permission status, sequential OS prompts, System Settings deep-links, persistent folder/drive authorization (`NSOpenPanel` + security-scoped bookmarks / Windows `IFileOpenDialog` + HKCU persistence), and UAC elevation (`runas` mutex handoff) in `macos/Runner/MainFlutterWindow.swift`, `windows/runner/flutter_window.cpp`, `windows/runner/main.cpp`, and `DesktopWindowBridge`.
  - Fixed multi-monitor cursor/capture clamping across secondary displays (`CGGetActiveDisplayList` + `CGDisplayBounds` in `macos_mouse_ffi.dart`; `SM_X/Y/CX/CYVIRTUALSCREEN` + `AllScreens` in `windows_automation_ffi.dart`; `getActiveDisplayRect` + `select_display` across `DesktopInputRouter`, `DesktopWebRTCResponder`, `DesktopAgentScreen`, `OvaAgentMacExecutor`, and `expandHomePath` `USERPROFILE` support), and added [desktop_permissions_sheet.dart](file:///Users/imac/Music/MPEPE%20STUDIO/lib/desktop_agent/widgets/desktop_permissions_sheet.dart) + Shield status badge/banner in [desktop_agent_screen.dart](file:///Users/imac/Music/MPEPE%20STUDIO/lib/desktop_agent/desktop_agent_screen.dart).
  - Rebuilt `/Applications/Oneova.app` (`1.0.0`, `CFBundleVersion 48`) and `public/downloads/Oneova-Desktop-macOS.dmg` (`87 MB`, SHA256 `8ae4034f57ace2d9c9677a4aef177b6b1ab188336f1c73fd4bab6a8929459295`).
- 2026-11-17 (build 48 — Ova Assistant, Vertex Native Audio, Desktop Autonomy & `oneova.web.app`):
  - **100% Vertex Native Audio (Zero `FlutterTts`):** Removed `flutter_tts` from `pubspec.yaml` and routed all voice/TTS callers across the app (`OvaVertexAudioEngine`, `GeminiLiveService`, `OneovaLanguageService`, `AdvancedVoiceInterface`, `AiVoiceService`, `ChatAgentService`, `VoiceAssistantService`, `StageLive`, `OvaLiveCopilot`, `OvaVoiceSessionBaseNotifier`) onto `gemini-live-2.5-flash-preview-native-audio-09-2025` / Vertex `gemini-2.5-flash-preview-tts` (`chatAssist` `speakText`) with warm human natural language defaults and personalized `ConversationStyleProfile` sync (`OmniAssistantService`).
  - **Android Power-Button `VoiceInteractionService`, Holla Edge Aura & In-Place Screen Vision:** Added `OvaVoiceInteractionService`, `OvaVoiceInteractionSessionService`, `OvaRecognitionService`, `OvaAssistSnapshotStore`, and ML Kit text recognition + `AssistStructure` / Accessibility / `takeScreenshot` capture (`OvaAssistActivity`, `OvaAccessibilityService`, `OvaOverlayService`, `OvaAssistantMethodHandler`, `MainActivity`). Added `RoleManager.ROLE_ASSISTANT` toggle (`OvaTriggerSettingsScreen`), fluid screen-edge glow animation (`OvaEdgeAuraOverlay`), live **Highlight / Circle-to-Analyze** (`highlightAnalyze`), and **Zero-Switch In-Place Screen Translation** (`translateScreenBlocks`, `OvaScreenTranslateHighlightLayer`).
  - **Desktop Assistant (macOS + Windows 1:1 Parity, Startup Auto-Launch, Anywhere Hotkey, Floating HUD & Creative App Skills):** Added macOS Menu Bar + Carbon global hotkeys (`⌥Space`, `⌘⇧O`) + LaunchAgent startup + floating HUD window (`MainFlutterWindow.swift`, `AppDelegate.swift`), full Windows native parity (`windows/runner/*`, `windows_automation_ffi.dart`, `desktop_input_router.dart`, `desktop_webrtc_responder.dart`, `desktop_window_bridge.dart`, `OvaDesktopHud`), and `creative_suite_skill` / `desktop_startup_settings` (`ova_desktop_creative_skills.dart`, `ova_agent_mac_executor.dart`, `functions/src/ovaAgentBridge.ts`) covering DaVinci Resolve Python API, Logic Pro AppleScript/DAW transport, Adobe Premiere/After Effects/Photoshop/Illustrator ExtendScript JSX, and Final Cut Pro.
  - **Built, Deployed & Released:** Rebuilt and replaced `/Applications/Oneova.app`, packaged `public/downloads/Oneova-Desktop-macOS.dmg` (87 MB) via `tools/desktop/build_macos.sh`, added Windows packaging/CI (`tools/desktop/build_windows.ps1`, `windows_installer.iss`, `.github/workflows/desktop-release.yml`), built and deployed `documentation_web` (`DesktopDownloads` at `https://oneova.web.app` `#desktop` / `/desktop`) + `chatAssist` & `ovaAgentExecuteTurn`, and released Android `versionCode 48` to Google Play `internal` track via `tools/play/release.sh`.
- 2026-11-17 (chat overhaul): Fixed critical chat bugs, security, scalability, and missing UX features across Oneova messaging:
  - Fixed false pink "Read" double-ticks on newly sent messages (`readBy: const []` in `MessagingRepository.sendMessage`, plus `deliveredWatermarks`/`readWatermarks` and privacy `readReceipts` enforcement in `markMessagesAsRead` / `markChatsDelivered`).
  - Added Cloud Function `onChatMessagePush` (rich & APNs/FCM push notifications honoring blocked pairs, `mutedUsers`, quiet hours, `previewMessageContent`, and E2EE ciphertext privacy) and `sweepExpiredChatMessages` + Firestore `messages.expiresAt` TTL index to enforce disappearing messages (`functions/src/chatMessaging.ts`, `firestore.indexes.json`).
  - Delegated `firestore.rules` hardening to `firestore-rules-author`: blocked 1:1 messaging for blocked pairs, enforced sender ownership on create/edit/delete, restricted `readBy`/`deliveredTo`/`reactions` to self-only updates across all chat types, and prevented non-owner tampering on pins/rooms/channels.
  - Replaced hardcoded demo items in Inbox Starred Messages (`in_app_messaging_screen.dart`) with real Firestore highlights (`showGlobalStarredMessagesSheet`, `allChatHighlightsProvider`) and wired real shared Media/Files/Links gallery (`showChatSharedMediaSheet`) and per-user Clear Chat History (`clearChatForMe` / `clearedBefore`).
  - Fixed `CreateGroupScreen` (title, group avatar upload, `category: 'group'`, `ownerId`, real search, Light/Dark compliance), `UserSearchScreen` (`ChatUserDirectory` prefix search, removed email exposure, Light/Dark compliance), and `getOrCreateDirectChat` DM matching bug.
  - Added paginated chat streams (`chatMessagesPaginatedProvider` limit 60 + scroll-up load), batched/cached `MessagingRepository` inbox resolution (`Future.wait` + 45s cache), device-local E2EE preview caching (`ChatLocalPreviewStore`), `PresenceService` `showActivityStatus` toggle compliance, `NotificationOverlayManager` & `unreadChatCountProvider` `mutedUsers`/`archivedUsers` sync, blocked-chat composer lock, pinned message banner, message editing, multi-select actions, grouped toggleable `ChatReactionStrip`, group sender avatars/names, `ChatGroupManagementSection`, photo/video caption sheet, retryable failed local messages, inbox thread swipe-to-archive & long-press actions, and Request Accept/Delete/Block controls.
- 2026-11-16 (build 47): Resolved the Android 16 native `SIGSEGV` crash (`Java_org_webrtc_FrameCryptorFactory_nativeCreateFrameCryptorForRtpSender` null `track()` dereference) in `WebRTCConnectionManager` (`webrtc_connection_manager.dart`) via `planTransceiverCryptor` and idempotent `_syncFrameCryptors` across initial negotiation and mid-call track upgrades/restores. Wired live Cloudflare TURN relay credentials (`CallIceConfig.warmUp` / `configurationAsync` via `getIceServers`), Wi-Fi↔cellular ICE handover restarts (`shouldRestartOnConnectivityChange`), Android `AudioDeviceKind` Bluetooth/wired routing (`CallMediaService.androidAudioDeviceTypeName`), `Settings → Calls` (`allowMic`, `noiseCancellation`), blocked-user call prevention on both app (`CallSignalingService`, `ActiveCallController`) and server (`functions/src/calls.ts`), Android Telecom `setConnected` + lock-screen wake coordination (`CallPipService.setWakeScreen`, `MainActivity.kt`), cold-start splash vs CallKit navigation (`AnimatedSplashScreen`, `CallOverlayManager`), screen sharing when camera is off (`ActiveCallScreen`), interactive Oneova Shield safety numbers & peer RTT/relay diagnostics (`CallEncryptedChip`, `_showShieldSheet`), active speaker visual rings, and conflict-free Ova access during calls (`call_interpreter_ui.dart`).
- 2026-11-16 (build 46): Made payouts completely optional when opening a shop (`ShopSetupWizardScreen` in `lib/shops3d/screens/shop_setup_wizard_screen.dart`, `BusinessPortalScreen` in `lib/shops3d/business/business_portal_screen.dart`, `PayoutsScreen` in `lib/social_hub/biz_commerce/order_screens.dart`, and `createOrderCheckout` in `functions/src/commerce/orderEscrow.ts`). Sellers can now open their shop and start receiving orders immediately once they have a shop name, pickup location, and at least one product; sales stay safe in their Oneova Business Balance (`biz:{sellerId}`) and payouts can be configured anytime later when they want to withdraw.
- 2026-11-16 (build 45): Re-engineered `OvaVoiceSessionBaseNotifier` (`ova_voice_session_controller.dart`, `ova_live_voice_view.dart`, `ova_chat_controller.dart`, `ova_tool_registry.dart`) onto live **Vertex AI Live (`FirebaseAI.agentPlatform(location: 'us-central1').liveGenerativeModel`)** (`gemini-live-2.5-flash-preview-native-audio-09-2025`, `gemini-2.0-flash-exp`, `gemini-2.0-flash`) with 16kHz PCM hardware mic streaming, 24kHz PCM native audio output, real-time `LiveServerToolCall` execution, 6 Vertex Live voices (`Aoede`, `Puck`, `Kore`, `Charon`, `Fenrir`, `Zephyr`), **Background Wake Call ("Hey Ova")** standby, and a **Unified Shared Chat & Voice Database/Thread** (`recordVoiceTurn`, `loadSharedThread`). Expanded `CallInterpreter` (`call_interpreter.dart`, `call_interpreter_ui.dart`) with all 6 Vertex Live voices + **"Ask Ova Live in this call"**, and added 1-tap **"AI Voice"** live translation on active voice-note recordings in `chat_detail_screen.dart`. Redesigned `_buildSidebar` in `ova_assistant_sheet.dart` into a compact, sleek small left sidebar menu (`width: 232`) with natural, kind human language statuses (`friendlyOvaStepLabel`) and zero technical jargon. Upgraded `OvaGeoTools.nearby` and `OvaLiveMapCard` so **"What's Near Me"** automatically locks GPS, pre-computes routes & ETAs in the background, self-navigates the camera, and renders an inline **Category Radar Bar**, **Horizontal Places Carousel**, and **5-Action Dock**. Upgraded `VideoPlaybackManager` and `ShortVideoFeedScreen` (`main_feed_screen.dart`) for ultra-fast "TikTok Lite"-smooth playback: eliminated black flashes on reused player slots (`frameReady` `ValueNotifier`), enforced strict single-audio ownership (`_enforceSingleAudioOwner`), locked the active reel across feed <-> full-screen transitions (`_lockedPageDuringModeSwitch` + synchronous `Padding`), and added **Hold Right Edge for Speed (`1.5x` / `2.0x` / `3.0x`)** and **Hold Left Edge for Live Rewind / Backwards (`-1.5x` / `-2.0x` / `-3.0x`)**.
- 2026-11-16 (build 44): Enabled Google Maps APIs in GCP (`mpepe-2b4bd`) and deployed `mapsGateway` Cloud Function (`geoSearch`, `geoNearby`, `geoReverse`, `geoRoute`, `geoTimezone`) backed by `GOOGLE_MAPS_SERVER_KEY`. Added real-time 3-phase **"Fly Me There"** camera flight animation, automatic GPS location lock, **Aerial/Satellite** view, **"What's Near Me"** category radar, **Map History** (`users/{uid}/ova_context/map_history`), and **AI Area Concierge** to `OneovaMapView`, `OvaLiveMapCard`, `OvaGeoTools`, and `OvaLocalIntents`. Redesigned `OvaAssistantPanel` (`ova_assistant_sheet.dart`) and `OvaClaudeAgentWorkspace` so the overlay always opens in the clean Quick Assistant view with a slide-over **Sidebar** for secondary actions, specialist personas, and history, plus a single glowing background activity pill (`"Thinking…"`, `"Working on it…"`). Upgraded `OpenRouterPostOptimizer`, `UploadService`, `PendingPostQueue`, `AISuggestionCard`, and `MediaPreviewScreen` so AI extracts a real visual frame from the video clip, automatically learns the creator's **Channel & Niche** from Firestore + linked channels, optimizes titles/descriptions/hashtags in the background, provides **4 High-Quality Upload Tiers** (`1080p HD`, `2K 60fps`, `4K Master`, `Original Raw`), and lets the creator **Select One Connected Channel** (YouTube channel, TikTok, Instagram, Facebook) for automatic background cross-publishing.
- 2026-11-16 (build 43): Replaced annoying on-screen notification pop-ups with default **Ring-Only / Silent Screen** mode (`showScreenPopups: false` in `NotificationPreferences`, `NotificationOverlayManager`), added granular **Muted Sources, Apps & Keywords** controls (`_MutedSourcesRow`, `_MutedKeywordsRow`, `shouldIgnoreNotification`) so users choose where they never want information from, and built `OvaNotificationMemoryService` (`users/{uid}/ova_context/notification_digest`) so Ova/Gemini learns notifications silently in the background and surfaces them **only** when the user asks about previous notifications (`recall_previous_notifications`, `mute_notification_source`). Upgraded Map & Gemini Geo features (`OneovaMapView`, `OvaLiveMapCard`, `OvaGeoTools`, `GeoServices`, `ChatLocationBubble`, `_ShareLocationSheet`) with **Rotoscope Contour Highlighter** (`_RotoscopeTargetPainter` + cyber-contour shader), **Live Animated Route Polyline** with travelling beacon, turn-by-turn street maneuver steps (`GeoRouteStep`), in-app **Start Live Directions** HUD, and WhatsApp-style **Live Location Sharing** + nearby places picker.
- 2026-11-16 (build 42): Released build 1.0.0 (42) to Play Store internal testing. Added direct deep linking to specific reel comments with animated highlight border and auto-scrolled thread (`CommentBottomSheet`, `ShortVideoFeedScreen`); made the status/stories row persistent across reel scrolls hiding strictly in immersive full-screen; kept comment input accessible in full-screen mode; added magnetic snap & stretch on the studio timeline with interactive snap guide line; expanded color grading controls with 3-way color wheels, curves, and 1-tap AI color balance; enhanced photo studio with interactive crop ratios, perspective controls, and local file comparison; added external app notification shield.
- 2026-11-14 (build 41): Released build 1.0.0 (41) carrying My voice wizard, own-voice voice notes and calls, and 3D shops improvements.
- 2026-11-14 (build 39): Fixed Live `deadline-exceeded` and OOM errors end-to-end: started self-hosted LiveKit SFU VM `oneova-livekit-1` (`africa-south1-a`), made `lsStart` room creation non-blocking (`3.5s` bound + `roomCreate: true` in host JWT grant + parallel Firestore batch/token/mediaKey), redeployed all 38 `ls*` Live Studio Cloud Functions with `512MiB` memory and `60s` timeout (`tools/livekit/deploy_functions.sh`), and upgraded `FirebaseStudioCallPort` to a `40s` timeout with automatic retry on transient errors. Overhauled `LiveSetupWizardScreen`, `LiveSetupPreviews`, and `LiveBeautyPanel` into compact, high-density multi-column grids, thin toggle tiles, and a compact phone stage preview. Unified Solo Studio and Multi-Guest Studio onto the single 3D Broadcast Studio Stage (`LiveStudioV2Screen` / `StudioStage` / `LiveRoomGate`) with full stage customization and join requests. Built real-time GPU `LiveVideoEffectLayer` (`live_look_presets.dart`, `live_looks_controller.dart`, `studio_video_view.dart`, `device_preview.dart`, `live_control_hub.dart`) with 8 Cinema Looks, 6 Studio Key Lighting presets, and real-time Beauty Retouch that visibly transform both the wizard preview and the live broadcast for the host and all viewers.
- 2026-11-14 (build 38): Deployed all 13 Cloud AI functions with `OPENROUTER_API_KEY` + 512MiB memory (`aiProxy`, `aiGateway`, `ovaAgentExecuteTurn`, `voiceTidy`, etc.); unified AI auth across Mobile and macOS Agent Desk (`OneovaAiGateway`, `AIBrainService`, `OvaAgentSyncController`); upgraded AI Agent input composers (`OvaAssistantPanel` & `OvaClaudeAgentWorkspace`) with animated AI Persona/Specialist avatars, live status rings, user avatar badges, and expandable `+ Attach` tool trays; fixed Reels one-tap full-screen frame toggle (`_framedCard` preserved at constant widget tree depth, zero horizontal side margin with 25px top/bottom corners, extended reel height, zero black flash via decoded `width > 0` gate, lower-half action rail, unhidden title/owner with bottom scrim, and spinning disc-only audio); added multi-photo + attached music support to both Reels and Status/Stories; generated new multi-note harmonic chime (`oneova_notification.wav`) and wired live AI startup suggestions + cross-app notification popups with 1-second AI quick reply pills (`NotificationOverlayManager`, `MainActivity.kt`).
- 2026-11-14: Deployed `firestore.rules`, `reelTranslate`, `studioTranslate`, `kycSubmit`, and the six `payDevice*` functions (`payDeviceChallenge`, `payDeviceRegister`, `payDeviceTrust`, `payDeviceVerify`, `payDeviceList`, `payDeviceRevoke`) to `mpepe-2b4bd`. Released build 1.0.0 (37) to Play internal testing with Framed Reels + one-tap full-screen mode, Wallet tab on the bottom bar (`OneovaPayHomeScreen`), AI Lab entry in Chats + My Wallet chip in Ova Assistant, and sensitive-topic personalisation controls.
- 2026-12-05 (build 54, branch `claude/me-links-check` = build 53 + fixes): uploaded 1.0.0 (54) to Play internal.
  - Me tab checked on the TECNO: every Profile and Settings link opens a working screen. Fixed: Upload opened a
    blank page (pushing the STUDIO tab route from outside the tabs); now `/post` everywhere. Google-only profile
    photos copied onto the profile once so every screen shows the same photo. Shop insights and other apps'
    numbers are now tabs of the one Dashboard (`/business/insights`, `/social_hub/analytics` redirect).
  - Oneova Pay screens: Send, Request, money requests, My code (`lib/pay/send/send_money_screens.dart`);
    `/pay/request/<id>` and `oneova.site/pay/<code>` open them. Sending between currencies deployed
    (`paySendPrepare`, `paySendConfirm`), test money only, no fee.
  - Gift fixes from `claude/release-51` (18ab05b2) included.
- 2026-12-06 (build 55 = build 54 + one Ova screen, branch `claude/ova-one-screen`, PR #9): uploaded 1.0.0 (55) to Play
  internal. First try failed on a network drop (Crashlytics mapping upload) and an upload timeout; third try went through.
- 2026-12-05 (one Ova screen, branch `claude/ova-one-screen` from `claude/me-links-check`):
  - **One Ova interface:** `/ova` (`OvaScreen` / `OvaView` in `lib/ova_assistant/one/`) is the only Ova UI. Every
    entry point opens it: Me tab, Chats Ova button, chat composer, calls, "draw O" gesture, Hey Ova, notifications,
    the profile drawer. `/hub/ai`, `/hub/ova_assistant`, `/ai_studio` → `/ova`; `/ova/live` → `/ova?mode=voice`;
    `/remote_chat` → `/ova?mode=agent` (keeps `?thread=`). `OvaAssistantSheet.show` now pushes `/ova`.
    The system overlay (Ova over other apps) hosts the same `OvaView` full screen; Translate screen and Circle to
    ask moved into its tools menu.
  - **Removed duplicates:** the floating sparkle dock (`ova_floating_dock.dart`), the old sheet panel, `HubAiScreen`,
    its drawer/sections/voice views, `RemoteChatScreen` and the phone launcher screen. `OvaPopupObserver` moved to
    `lib/ova_assistant/one/ova_popup_observer.dart`.
  - **Screen:** back · menu · Chat | Agent · new chat. Compact input bar: + (camera, photos, video, file), tools and
    modes, voice typing, send / voice mode. Slide-in sidebar: new chat, modes, searchable recent chats (long-press
    to delete), Ova settings. Labels are the person's first name and "Ova".
  - **While Ova works:** one plain line ("Searching Oneova for cats", "Opening Chrome on Studio Mac") with Stop; the
    steps and any raw output stay behind "Show steps". `friendlyOvaStepLabel` covers every chat tool;
    `ovaAgentStepLabel` covers agent tools. AI-key settings links are hidden; failures offer "Try again".
  - **Voice:** full-screen voice mode (listening / thinking / speaking, mic, pause, end, voice picker, words on/off)
    on the shared voice session, so voice turns join the chat.
  - **Agent:** devices row (PC online → see screen, offline → connect; this phone → what Ova can use), plan card with
    progress, per-step progress, Allow / Not now approvals, artifacts open in a sheet, follow-up pills, web search and
    think-longer switches.
  - Tests: `test/ova_assistant/ova_screen_render_test.dart` (renders light and dark), `ova_friendly_labels_test.dart`.
  - **Not done / next:** not tested on the TECNO yet: the phone runs the Play-signed build, so it needs a Play internal
    build (ask first). PC screenshots in Agent chat need the desktop agent to upload them (today it only saves locally).
    Photos and video go to Chat; Agent reads text files only. A confirmation asked while Ova is closed now waits on the
    Ova screen (no floating dock).
