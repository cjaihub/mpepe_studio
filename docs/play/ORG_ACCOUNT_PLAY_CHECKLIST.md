# Oneova on the new Play organization account: what's ready, what I fixed, what you do

Checked 2026-11-28 against the app on `feat/settings-autosave-reels-theme-nav-icons`. The fixes are on branch `claude/play-org-compliance`. Nothing has been pushed, released or deployed yet.

## 1. Already fine (no action)

- **App ID** is `com.oneova.app`. There's one app and no test copies.
- **Target Android version** is 36. That meets Play's 2026 rule.
- **Coins, gifts and plans** are sold only through Google Play billing (`coin_shop_screen.dart`, `verifyCoinPurchase`). Wallet cash is used only for physical shop orders, shop QR payments and transfers, which Play allows.
- **No ads, no ad networks** in the app.
- **Sign-in codes** use Google's "allow this one message" prompt. The app never asks for SMS permission.
- **No background location.** Live location in chat runs only while the person has it on, and shows a notification.
- **Public pages are live**: https://oneova.web.app/privacy, /terms, /deletion, /child-safety. The deletion page also explains how to delete without the app (web or email).
- **Notice screens** (what Ova will see, and why) appear before contacts, notification reading and screen control in the Ova abilities and setup screens.

## 2. Fixed in code (branch `claude/play-org-compliance`)

| What was wrong | Fix | Files |
|---|---|---|
| "Delete account" only flagged the profile and removed the login. Posts, media and settings stayed, but the deletion page says they are erased. Play rejects apps for this. | New server function `deleteMyAccount`. It erases the profile, posts, stories, Studio projects, follows, settings and uploaded files, and removes the login. It keeps only the payment records the law requires (same list as the deletion page). It refuses while wallet money, earnings or a payout is still pending, so nobody loses money. The app now asks for a fingerprint or phone PIN first, then calls it. | `functions/src/accountDeletion.ts`, `functions/src/index.ts`, `lib/settings/screens/privacy_security_screen.dart` |
| Two shortcuts opened Android's "Notification access" page directly, with no notice first. | They now open the Ova abilities screen, which explains what is read before Android's page. | `lib/ova_assistant/widgets/ova_assistant_sheet.dart`, `lib/shared/notifications/notification_overlay_manager.dart` |
| One screen-control (accessibility) notice didn't say what data is read or where it goes. | Rewrote it: reads screen text and taps or types only when asked, never reads passwords, sends the text to the AI only to answer, never uses it for ads, can be turned off. The same line was added to the setup notice. | `lib/ova_assistant/screens/ova_trigger_settings_screen.dart`, `lib/ova_assistant/screens/ova_setup_screen.dart` |
| The contacts notice said "Nothing is uploaded", but the contact you ask about can go to the AI. | Now says only that contact is sent to the AI and the list is never uploaded. | `lib/ova_assistant/services/ova_device_abilities.dart` |
| Firebase added the advertising ID permission, even though the app shows no ads. | Removed it, plus the two Ad Services permissions. You can now answer "No" to the advertising ID question. | `android/app/src/main/AndroidManifest.xml` |
| Old storage permission applied to every Android version. On Android 14 people couldn't share only some photos. | Old storage permission now limited to Android 12 and older. Added "selected photos only" access for Android 14+. | `android/app/src/main/AndroidManifest.xml` |

**Before testers get it:** the new server function has to be deployed (`firebase deploy --only functions:deleteMyAccount`), and the app build has to go to Play internal. I didn't do either. Both need your OK.

## 3. What you do by hand in Play Console (CJ Josh org account)

### Linking after the transfer
1. **Users and permissions**: invite the Play release service account (the one in `android/play-service-account.json`) with release rights.
2. **Play Integrity**: link Cloud project `90836164478` again (App integrity → Play Integrity API).
3. **Firebase**: Project settings → Integrations → Google Play: link it again to the new account.
4. **App signing**: open App integrity and check that the app signing key moved with the app. It should have.

### Policy → App content (fill in each item)
| Item | What to answer |
|---|---|
| Privacy policy | `https://oneova.web.app/privacy` |
| App access | Give the reviewer a test login (email + password, and the PIN if one is asked). Say where the wallet and Ova are. |
| Ads | **No, my app does not contain ads** |
| Advertising ID | **No** (removed in this build. Upload the new build first, or Play will still see the permission in the old one) |
| Content rating | Fill in the questionnaire honestly: people can chat and share with each other, share their location, buy digital items, and use live video. |
| Target audience | **18 and over** is the simplest and matches the money features and ID checks. Your Terms say 13+, so choosing 13–17 means extra teen-safety reviews and an age check in sign-up. Decide which you want. |
| Financial features | Choose **Mobile payments and digital wallets** (top-ups by M-Pesa, MTN, Airtel or card through Flutterwave/Paystack, transfers, withdrawals to mobile money or bank). Add **identity check (KYC)**. Don't choose "none". Have the business licence or payment-partner documents ready if Play asks. |
| Government apps / News / Health / COVID | No |
| Account deletion | In-app: Settings → Privacy & Security → Delete Account. Web link: `https://oneova.web.app/deletion` |
| Data safety | See the table below |

### Sensitive permission forms (Play asks for each one, usually with a short screen video)
| Permission | Why Oneova needs it (for the form) |
|---|---|
| **Accessibility service** (Ova screen control) | Ova reads the screen and taps, types or scrolls only when the person asks it to, after a notice screen. Not an accessibility tool, so fill in the Accessibility API form and record the notice → Settings → Ova doing one task. This is the form Play is strictest about. |
| **Full-screen notifications** | Incoming voice and video calls ring full-screen, like a phone call. |
| **Foreground service: phone call, microphone, camera** | Keeps a voice or video call going when the screen is off or another app is open. |
| **Foreground service: media projection** | The person chooses "Share my screen" in a Live or call. |
| **Foreground service: location** | Live location in chat, which the person turns on for a set time, with a notification showing. |
| **Foreground service: special use** (floating Ova bubble over other apps) | The floating assistant button the person turns on. Play often questions this one. If it's refused, the bubble can stay inside Oneova only. |
| **Photos and videos** (full gallery) | Studio and Reels editing is a core feature: you pick many clips and photos from the gallery and edit them in the timeline. |
| **Notification access** (not a Play form, but show the notice in the video) | Ova reads and replies to notifications only after the person turns it on. |

### Data safety form (what the app collects)
Shared = sent to another company for its own use. Processing partners (Firebase/Google Cloud, Flutterwave, Paystack, Vertex AI, OpenRouter) count as **service providers**, which is not "sharing".

| Data | Collected | Why | Optional? |
|---|---|---|---|
| Name, email, phone number, user ID | Yes | Account, security | Required |
| Government ID photos + selfie (Personal info → other) | Yes | Identity check before withdrawals | Optional (only for withdrawals) |
| Payment info, purchase history (Financial info) | Yes | Wallet, top-ups, withdrawals, coin purchases | Optional |
| Precise and approximate location | Yes | Live location in chat, maps, payout country, sign-in security | Optional |
| Photos, videos, voice/sound recordings, files | Yes | Posts, Studio, calls, voice messages | Optional |
| Messages (in-app chat) | Yes | Chat | Optional |
| Contacts | Yes, **processed only for the moment** | Ova finds a number when asked (the name/number may go to the AI to answer) | Optional |
| App activity (what you watch, like, search) | Yes | Feed recommendations, analytics | Required |
| Crash logs, diagnostics | Yes | Crashlytics, Performance | Required |
| Device or other IDs | Yes (Firebase app ID, push token, payment device key) | Notifications, security, fraud prevention | Required |
| Screen text and notification text (Ova) | Yes, **processed only for the moment** | Only when the person asks Ova | Optional |

Also answer: data is **encrypted in transit** = Yes. People **can ask for deletion** = Yes.

### Then
1. Merge `claude/play-org-compliance` into the shipping branch and deploy `deleteMyAccount`.
2. Upload the new build to internal testing (it must include these fixes, so Play sees the advertising ID is gone).
3. Send closed testing (Alpha) for review with the Financial features declaration filled in.

## 4. Smaller things I left alone (worth doing later)
- `flutter_background_service` is in `pubspec.yaml` but nothing uses it. It still adds two start-on-boot receivers. Removing it would make the permission list cleaner.
- Account deletion doesn't make people sign in again first. It relies on typing DELETE plus fingerprint or PIN when the phone has one.
