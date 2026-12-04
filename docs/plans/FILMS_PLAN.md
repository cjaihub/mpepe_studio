# Oneova Films: African films and series inside Oneova

Written 2026-12-04. Plan only, nothing built or deployed yet. Waiting for CJ Josh's OK before any app code.
Branch: `claude/africa-films-plan` (from `claude/pay-test-money-apart`).

**In one line:** African films and series live **inside Reels**, not in a new tab. Trailers, clips and
first episodes stream in the feed like any reel, with a "Watch full film" button that opens a
comfortable full player. Search gets advanced film options. Viewers either **watch free with ads**
or **subscribe**: to one partner's channel (that partner's own monthly plan) or to the **Oneova Films
pass** (one monthly plan for films from all partners). Ad and subscription money is shared between the
film owners and Oneova. Film owners and companies sign up, prove they own the rights, upload, and get
paid through the payouts Oneova already has. Admin work happens on oneova.site/admin.

Working name in this doc: **Oneova Films** (the pass: **Oneova Films pass**). You can pick other names.

---

## Decided (CJ Josh, 2026-12-04)
- **No new tab or top-row chip.** Films stream in Reels like other reels, with "Watch full film /
  series" and the other film features; advanced film search lives in Search.
- **Two ways to watch:** free with ads (owners earn from ads), or subscriptions: a partner's channel
  plan, or the Oneova Films pass covering all partners. Subscription money is shared with the partners.
- Renting or buying single films is **not in this version** (can come later).

## Decisions still open

0. **Creator share of ads in Reels**: suggested **55% creator / 45% Oneova** for ads between reels,
   60/40 for ads inside a creator's long video. Boosts: paid with Oneova Pay, or coins in the app if
   Play's rules need it.

My suggestion is in **bold**.

1. *(decided, see above)*
2. **How people pay for subscriptions.** Google Play requires its own subscription billing for
   subscriptions sold in the app (Play keeps 15% of subscriptions).
   - **Use Play subscriptions with a few fixed price levels** (for example Level 1 / 2 / 3 per country).
     A partner picks a level for their channel plan instead of every channel needing its own Play
     product. The Oneova Films pass is one more Play subscription.
   - On the website (oneova.site/films) people can also subscribe with their Oneova Pay balance or card,
     where Play's fee doesn't apply.
3. **How the money is shared.** Suggested, all worked out on what Oneova actually receives after
   Google Play's cut and tax:
   - **Channel plan: the partner keeps 80%**, Oneova keeps 20%. Same 80% creators already get from gifts.
   - **Oneova Films pass: 70% goes to partners, 30% to Oneova** (Oneova pays for streaming the video).
     The partners' 70% is shared **by what each subscriber actually watched**: if you watched only
     two partners' films this month, your money goes only to those two, in proportion to minutes
     watched. Fairer to small makers than one big pot shared by total views.
   - **Free with ads: the partner gets 60% of the ad money earned while their film plays**, Oneova keeps
     40% (Oneova finds the advertisers, runs the ad system and serves the video).
   - Owners who bring their own advertiser (sponsor) keep 80% of that sponsor money.
4. **Ads in the app.** Right now Oneova tells Google Play it has **no ads** and the advertising ID was removed. Ads in films means updating the Play listing (ads declaration and data safety form). Suggested: **our own ad system on our own Google Cloud, no outside ad networks, no advertising ID, no tracking across apps.** Ads are chosen by the film, the country and the time, not by following a person around.
5. **Copy protection.** Studios selling films will ask how we stop copying.
   - **Start: locked video chunks** (each chunk locked with a key that only our server hands out to a signed-in person who has the right to watch), screen recording blocked on the player, short-lived links.
   - Later, if big studios require it: Google's Widevine protection (Google gives the licence; no outside streaming company involved).
6. **Downloads to watch offline.** Suggested **yes for subscribers, when the film owner allows it**: kept locked on the phone, play only inside Oneova, removed when the subscription ends.

---

## 1. What viewers see and do

### In Reels (where people find films)
- Partners post **film reels**: trailers, best scenes, first minutes, "previously on" for series. They
  sit in For You and Following like any reel, inside the same framed stage, swipe up for the next.
- A film reel looks like a reel with one extra line at the bottom: a small poster, the title, length
  or "Series · 2 seasons", age rating, and a blue **Watch full film** (or **Watch series**) button.
  A small pink tag says **Free** or **Pass** (in the Oneova Films pass) or **Channel** (partner's plan).
- Tapping the button opens the full player straight away (no extra page) at the start, or where you
  stopped. Long-press or the "i" opens the details sheet.
- The feed keeps a balance: film reels are mixed in, never more than about 1 in 6, and fewer if a
  person keeps skipping them. Teens only ever see film reels rated for their age.
- Same reel actions as today: like, comment, share, save, remix of trailers when the partner allows it.
  Saving a film reel adds the film to **My films**.
- Comments and likes on a film reel carry over to the film's details sheet.

### Search (advanced film options)
- Search gets a **Films & series** filter. When it's on, small chips show: Country, Language,
  Genre, Year, Length (short / up to 1 h / over 1 h), Free / Pass / Channel, Series or Films,
  Age rating, Subtitles in my language.
- Results are compact rows (poster, title, year, length, partner, tag), not a poster wall.
- Search also finds actors, directors and partner channels.
- With an empty search box and the Films filter on, a short list shows: **Continue watching**,
  **My films**, top in your country this week, new this week.

### Details sheet (slides up from a film reel or a search result)
- Trailer plays in the sheet's frame, then title, year, length, age rating, languages, subtitles, country.
- One clear main action: **Watch free** / **Watch with your pass** / **Subscribe to [channel] ·
  KES 300 a month** / **Join Oneova Films pass** / **Continue (S1 E3)**.
- Under it: short story, cast (cast with Oneova accounts link to their profiles), the partner's
  channel, episodes list for series (season picker), "More like this".
- Small actions: Save to My films, Share (to chat or as a reel), Download (subscribers, when allowed),
  Report.
- The partner's verified badge so viewers know it's the real owner.

### Partner channels
- A partner's channel is their Oneova profile with a **Films** shelf: all their films and series,
  their film reels, and their channel plan ("Subscribe · KES 300 a month · no ads, all [name] films,
  new episodes first").
- Subscribers get a small pink ring badge on that partner's reels so they know it's included.

### My films (in Me, no new tab)
- A small "My films" row in the Me tab: Continue watching, Saved, Downloads, My subscriptions
  (channel plans and the pass, with renewal dates and a one-tap cancel).

### Player
- Full screen, landscape by default for films; series can also play upright.
- Tap shows: back, title, play/pause, 10 s back / forward, timeline with chapter dots and ad dots,
  quality, audio language, subtitles, speed, picture-in-picture, cast to TV.
- Auto "Skip intro" and "Next episode" button near the end of an episode.
- Remembers where you stopped on every device (signed-in account).
- Quality fits the connection (same idea as Reels: start low on mobile data, go up when it's smooth).
  Data saver switch shared with Reels: lowest quality, warns before starting on mobile data.
- Watch together: optional later piece, reusing Live's watch-together work.

### Downloads (when the owner allows)
- Pick quality before downloading (smaller files by default). Shows space used.
- Kept locked inside Oneova; can't be opened by other apps or copied off the phone.
- The phone checks with the server at least every 30 days; if the subscription ended, the right was removed
  or the account changed, the file is deleted.
- Limit: 5 phones per account, 10 downloads at once (can be changed without an update).

### Age and family rules (built on the teen bands that already exist)
- Every film and episode gets a rating: **All**, **7+**, **13+**, **16+**, **18+**. The partner proposes
  it, our reviewer confirms it, and a country board certificate is stored when there is one.
- Under 13: no account today, so nothing changes.
- 13–15 (`teen13`): All, 7+ and 13+ only. 16–17 (`teen16`): up to 16+.
- 18+ films need the existing `matureContent` check and a confirmed age; their reels never show in
  the feed, search or shares for younger people.
- Teens can't subscribe themselves (money is 18+ already). Later: a parent's Oneova Films pass can
  cover a linked teen, still limited to the teen's age band. A linked parent can unlock free films
  above the teen's band one by one, never 18+.
- Optional viewing PIN for a shared phone, set in Settings › Films.
- Ads rule: teen accounts and films rated 13+ and below only get family-safe ads (no alcohol,
  betting, dating or adult products).

---

## 2. How films are stored and streamed

Reuses the Reels chunk system (HLS) that has been live since 2026-12-02, all on our own Google Cloud
project `mpepe-2b4bd`. No outside streaming or video company.

```
Partner uploads master file (website, resumable)  →  private bucket gs://mpepe-2b4bd-films-masters
  → filmsOnUploaded (Cloud Function) checks the file, records it, starts the job
  → films-transcode (Cloud Run Job, the same FFmpeg container as reels-transcode, extended)
       360p · 540p · 720p · 1080p, 4-second chunks, extra audio languages, subtitles,
       poster frames, scene thumbnails for the timeline, ad break points (scene changes)
       each chunk locked with its own key
  → private bucket gs://mpepe-2b4bd-films (only reached through Cloud CDN with signed cookies)
  → film version gets status "ready for review"
Viewer presses play → filmsStartPlayback checks the right to watch → returns short-lived signed cookie
  + playlist address; chunk keys come one by one from filmsKey (checks again, rate-limited)
```

Differences from Reels, and why:
| Reels | Films |
|---|---|
| Public bucket | **Private bucket**, signed access that expires in a few hours |
| 2-second chunks | 4-second chunks (fewer files for a 2-hour film) |
| Up to 720p | Up to 1080p (4K later if partners ask) |
| No locking | Each chunk locked; key only after a right-to-watch check |
| One job per reel | Long films split into parts converted side by side, then joined (keeps each job under 1 hour) |

- Subtitles: partners upload their own; we can make missing ones with the captions and translation
  functions already live (`studioCaptions`, `studioTranslate`), clearly marked "auto subtitles" and
  only after the partner agrees.
- Cloud CDN in front of the film bucket from day one (Reels plans to add it later; the same CDN can serve both).
- Fingerprint: the job keeps a small "fingerprint" of each film's picture and sound so a re-upload of
  someone else's film by a different account is caught before review.
- Cost (rough guess, to be measured on the first real film): conversion of a 2-hour film about $1–3
  once; storage a few dollars a month per 100 films; delivery is the big cost, roughly 1 GB per hour
  watched at 720p. That's why free films need ads and why mobile data starts at 360p.
- Switch off without an update: Remote Config `films_enabled`, `films_downloads_enabled`,
  `films_ads_enabled`, per-country lists.

---

## 3. Ads

### Where ads show
- Only when someone watches a full film or episode **without a subscription that covers it**.
  Pass holders and channel subscribers never see ads in what their plan covers.
- Film reels in the feed (trailers, clips) have no ads; they are the free taster.
- **Before the film**: at most one ad, up to 30 s, skippable after 5 s.
- **Breaks inside the film**: only at scene changes the job found and the partner approved, about one
  break every 15–20 minutes, at most 2 ads per break. A small quiet dot on the timeline shows
  where breaks are. Never in the last 5 minutes.
- **Pause screen**: a small still banner beside the paused picture, gone as soon as you press play.
- Under each ad: a quiet line "No ads with the Oneova Films pass · Join" (the pass is the way out of ads).
- The ad is put into the stream on our server (the player gets one playlist with the ad chunks
  inside it), so ad blockers and skipped breaks don't break it, and the counting is honest.
- Counting: an ad counts as seen only when the phone confirms it played to the end (or past 5 s for a
  skip). Checks stop one phone or account counting too many.

### Who sells ads
- **Oneova sells them**, through a self-serve advertiser page on the website (oneova.site/ads):
  sign up as a business (reuses business KYC), upload the ad video, pick countries, languages, film
  types and age band, set a budget, pay with Oneova Pay balance or card. Each ad is reviewed by a
  person before it runs.
- **Partners can bring their own sponsor** for their own films ("Presented by…"). We still review the ad.
- Price: advertisers pay per 1,000 ads seen, with a minimum price per country set by admins. Simple
  daily budget; spending stops when the budget is used.
- Not in this version: outside ad networks, ads that follow a person across apps, ads in chat.

### The same ad system for Boost and for Reels earnings (CJ Josh, 2026-12-04)
One ad system serves films, boosted posts and reels. Same advertiser page, same review, same
counting, same money record.

**Boost (pay to show a reel or post to more people)**
- Any adult account (person, creator, shop, film partner) taps **Boost** on their own reel, post,
  live replay, shop product or film reel.
- Simple screen: goal (more views / more followers / visits to my shop / watch my film), who
  (countries, cities or "near me", age band, interests from the post's topic), budget per day and
  number of days. It shows an estimate in plain words ("about 8,000–12,000 people").
- Pay with Oneova Pay balance or card. In the app, if Play's rules require it for this kind of
  purchase, pay with coins instead (to be checked with the Play rules before building).
- A person reviews the post before the boost starts (fast lane for posts that already passed checks).
- Boosted posts show in the feed with a small "Sponsored" label, never more than about 1 in 8 reels,
  and never to teen accounts unless the post is family-safe.
- Results while it runs and afterwards: people reached, views, follows, profile visits, shop visits,
  money spent, in one small card on the post.
- Businesses can also run boosts from oneova.site/ads with more options (several posts at once,
  saved audiences, reports).

**Ads in Reels and what creators earn**
- Short ads (up to 15 s, skippable after 5 s) can show between reels, at most 1 in every 8–10 reels,
  only from advertisers who passed review. The same family-safe rule for teens.
- When an ad shows right after a creator's reel, or inside a creator's longer video (over 1 minute,
  one ad break), that creator earns a share of that ad money. Suggested: **creator 55%, Oneova 45%**
  for ads between reels, and the same 60/40 as films for ads inside a creator's long video.
- Who can earn: adult accounts with the identity check done, and original content (no re-uploads,
  checked with the same fingerprint check as films). Teens can't earn money (existing 18+ check).
- **Every post shows what it earned**: on each reel, the owner sees a small "Earnings" line (views,
  ad money, gifts, remix coins) and taps for the detail. A "My earnings" page in Me shows totals by
  day, by post and by source (ads, gifts, remix, subscriptions, films), and the date money becomes
  free to withdraw. Viewers never see someone else's earnings.
  This lives in the new single **Dashboard** under the profile, which replaces today's Earnings,
  Monetize, Insights and Analytics pieces: see `DASHBOARD_PLAN.md`.
- Earnings go to the same balance and payouts as gifts today (7-day hold, mobile money or bank).

### Who gets what (suggested, see decision 3)
All on what Oneova actually receives, after Google Play's cut and tax.
| Money | Film owners | Oneova |
|---|---|---|
| Ads Oneova sold, shown during your film | 60% | 40% |
| Sponsor you brought for your own film | 80% | 20% |
| Your channel plan | 80% | 20% |
| Oneova Films pass | 70%, shared by what each subscriber watched | 30% |

Each month the partner sees how many ads ran in their films, how many people subscribed to their
channel, how many pass minutes were watched, the money from each and their share, in plain words.

---

## 4. The partner program (film owners and companies)

### Who can join
Film owners, production companies, distributors, TV stations, film schools and independent makers.
Also Oneova creators who made their own short films.

### Signup (website first, oneova.site/partners; a small status screen in the app)
1. Sign in with an Oneova account. Choose **Person** or **Company**.
2. Identity check: reuses the existing KYC (`kycStart` / `kycSubmit`). Companies add: registration
   certificate, tax number, a director's ID, address, and who can act for the company.
3. Payout details: reuses the existing payouts (mobile money or bank, Flutterwave / Paystack),
   with the money landing in the partner's **business balance** (`pay_business_balances`) first.
4. Sign the partner agreement in the app (one screen, plain words: what we do, what they promise,
   the split, how to leave).
5. Team: invite people with roles: owner, uploader, finance (sees money), viewer.

### Rights and licence checks (before anything goes public)
For each title the partner gives:
- Proof they own or licensed it: a short form plus documents (contract, licence letter, chain of
  ownership for older films).
- **Where** it can be shown (countries), **from when to when**, and **how** (free with ads, in the
  pass, in their channel plan, clips as reels, downloads allowed or not).
- Music rights confirmation (the most common problem).
- Country classification certificate where it exists (for example Kenya's film classification board
  or Nigeria's film and video censors board), otherwise our reviewer sets the age rating.
- The fingerprint check (section 2) must come back clean.
The server enforces the dates and countries: a title disappears by itself when its licence ends or
in a country it isn't cleared for.

### Upload and review
1. Partner creates the title (film or series → seasons → episodes), fills in details, languages, cast.
2. Uploads the master file from the website (resumable, big files fine, progress shown). Posters,
   trailer, subtitles too.
   **Film reels**: the partner posts trailers and clips as reels linked to the title (or picks
   moments from the converted film and Oneova cuts the clip). The "Watch full film" button only
   appears once the title is approved and live.
3. Conversion runs (section 2). Partner can watch the converted copy and pick ad break points.
4. Review by an Oneova reviewer on /admin: rights papers, age rating, quality, picture/sound check,
   content rules. Outcomes: **Approved** / **Needs changes** (with a note) / **Refused** (with reason).
5. Partner picks a release date or publishes right away. Can pause a title any time.

### Ways to watch and subscriptions
Per title the partner picks where it goes (one or more):
- **Free with ads**: anyone can watch; the partner earns from ads.
- **In the Oneova Films pass**: pass holders watch with no ads; non-subscribers can still watch with
  ads if the partner also ticks "free with ads", or see "Join the pass".
- **Channel only**: only that partner's channel subscribers (for new releases or premium series).
  Partners can make a title channel-only for a first window (say 30 days) and then move it into
  the pass or free with ads automatically.
- Series: first episode free with ads is suggested, so the reel → episode 1 → subscribe path works.

**Channel plan (one partner's own monthly plan)**
- The partner switches it on and picks a price level per country (fixed levels so Play billing
  stays simple, for example KES 150 / 300 / 500 a month). Monthly; yearly later.
- Includes: all that partner's titles, no ads, downloads where allowed, new episodes first.
- Partner keeps 80%.

**Oneova Films pass (all partners in one plan)**
- One monthly price per country set by admins. Includes every title partners put in the pass, no
  ads, downloads where allowed.
- Suggested: first 7 days free for a person who never had the pass (once per account and phone).
- Partners' 70% is shared by what each subscriber watched that month (minutes, counting only films
  watched for at least 2 minutes, with checks against fake watching).
- A person who has both a channel plan and the pass: the channel plan pays that partner as usual;
  the pass money is shared over everything else they watched.

**Subscribing and cancelling**
- In the app through Google Play subscriptions; on the website with Oneova Pay balance or card.
- 18+ only (existing money check). One-tap cancel in Me › My films › My subscriptions; access stays
  until the end of the paid month. Play handles refunds for Play purchases; refunds come back out of
  the partner's next payout and are shown clearly.

### Earnings and payouts (existing rails only)
- Each subscription payment, monthly pass share and ad roll-up writes a line to the existing money
  record (`pay_ledger`) and adds to the partner's business balance, test and real money kept apart
  as today (`PAY_LIVE_COUNTRIES`).
- Pass money is shared once a month, after the month ends (so the watch minutes are final).
- Same 7-day hold as creator payouts (covers refunds and fraud), then withdraw through the
  existing payouts (mobile money or bank).
- Companies need higher limits than creators (today one withdrawal is capped at $2,000): a
  "partner" limit set per partner by admins after the company check.
- Monthly statement (PDF and spreadsheet) per title: views, hours watched, channel subscribers,
  pass minutes, ad money,
  their share, what was paid out. Taxes withheld where the country requires it, shown line by line.
- Refunds: if a viewer gets a refund (film didn't play), the partner's share comes back from the
  next payout, shown clearly.

### Partner dashboard
Website first (oneova.site/partners), with a small "Partner" section in the app's Me tab for quick
checks: views today, money this month, titles waiting for review, messages from reviewers.

---

## 5. Admin tools (oneova.site/admin only, never in the app)

New "Films" area in the existing admin dashboard (`documentation_web/src/admin/`), each a tab:
- **Partners**: applications waiting, company checks, approve / ask for more / refuse, set limits and
  split exceptions, pause a partner.
- **Titles review queue**: watch the converted copy, check rights papers, set age rating, approve.
  Shows the fingerprint result.
- **Rights calendar**: licences ending in the next 30 days, countries per title.
- **Ads and boosts**: advertisers to check, ads and boosted posts waiting for review, running
  campaigns, minimum prices per country, ad caps in the feed, creator ad share, pause any ad or boost at once.
- **Reports and takedowns**: viewer reports, copyright claims from outside owners (a public form on
  the website), takedown in one click with a reason, kept as a record.
- **Money**: partner balances, payouts waiting, refunds, monthly statement runs. Money actions need a
  second admin to approve above a set amount.
- **Featured**: push chosen film reels in a country's feed for a set time; set the Oneova Films
  pass price per country and the channel price levels.
- **Pass sharing**: see each month's pass share before it's paid (totals per partner, odd watching
  flagged), then approve.
- **Health**: conversions running or failed, playback errors, CDN costs this month.
Every admin action is written to an admin record (who, what, when). Admin roles: reviewer, finance,
ads, super admin.

---

## 6. Firestore and Functions changes, in build order

Each step is small, tested and committed before the next. Nothing deploys without your OK.

### Step 1: Titles, partners and rules (no money yet)
Firestore:
- `film_partners/{partnerId}`: kind (person/company), status, owner uid, KYC link, limits, split.
- `film_partners/{partnerId}/members/{uid}`: role.
- `films/{titleId}`: type (film/series), partnerId, details, languages, rating, countries, status
  (draft / converting / in review / approved / live / paused / ended), ways to watch (free with ads /
  pass / channel only, channel-only window end), licence start/end, downloadsAllowed.
- `films/{titleId}/seasons/{n}` and `.../episodes/{episodeId}` for series.
- `films/{titleId}/versions/{versionId}`: the converted copy (playlist path, ladder, ad breaks,
  fingerprint, status). Only the server writes this.
- `film_rights/{titleId}`: rights papers (private; partner members and admins only).
- `content/{postId}` gets an optional `film` link (titleId, episodeId, kind: trailer / clip / first
  minutes) on film reels. Only partner members of that title can set it; the server checks.
Rules: anyone signed in reads `live` titles allowed for their age band (age checked on the server
for lists); only partner members edit their drafts; only the server and admins change status.
Functions: `filmPartnerApply`, `filmPartnerReview` (admin), `filmTitleSave`, `filmTitleSubmit`,
`filmTitleReview` (admin), `filmsSearch` (films filter in Search: country, language, genre, year,
length, free / pass / channel, rating, subtitles; only titles allowed for the person's age band and country).
Feed: film reels go through the existing recommendation service with an age and country check and the
"about 1 in 6" cap.

### Step 2: Upload and conversion
- New private buckets `mpepe-2b4bd-films-masters`, `mpepe-2b4bd-films`, Cloud CDN with signed cookies.
- `packages/films_worker/` extends `packages/reels_worker/` (longer files, split-and-join, 1080p,
  audio tracks, subtitles, locked chunks, scene points, fingerprint).
- Functions: `filmUploadStart` (gives a resumable upload address to partner members only),
  `filmsOnUploaded`, `filmsConvertDone`, `filmsSweep` (stuck jobs).
- Key storage: chunk keys kept with Cloud KMS, never in Firestore in plain form.

### Step 3: Watching (free titles first)
- `filmsStartPlayback` (checks age band, country, licence dates, right to watch; returns signed
  cookie + playlist), `filmsKey` (hands out chunk keys, rate-limited), `filmsProgress` (saves where you stopped).
- `users/{uid}/film_progress/{titleId}`, `users/{uid}/film_list/{titleId}` (saved).
- App: "Watch full film" line on film reels, details sheet, full player (reusing the Reels player
  pieces), Films filter in Search, partner channel Films shelf, My films row in Me, settings.
  No new tab; the locked bottom bar and top row stay as they are.

### Step 4: Subscriptions (channel plans and the Oneova Films pass)
- Reuses the Play subscription checking that already exists for Plus / Pro / Biz
  (`functions/src/creator/planSubscriptions.ts`: `verifySubscriptionPurchase`,
  `playBillingNotifications`). New Play products: `oneova_films_pass` and channel levels
  `oneova_channel_l1` / `_l2` / `_l3` (monthly base plans, price per country).
- `film_subscriptions/{uid}_{target}` (target = `pass` or a partnerId): status, renews on, source
  (Play or website), mode (test / real). Only the server writes.
- `filmSubscribeWeb` (website: Oneova Pay balance or card, one-time request id so double taps never
  charge twice), `filmSubscriptionCancel`, `filmChannelPlanSave` (partner turns their plan on and picks a level).
- `filmsStartPlayback` checks: free with ads → ads plan; covered by pass or channel → no ads.
- Watch minutes for the pass: `film_watch_minutes/{yyyy-mm}/{uid}` (per title totals only, from the
  player's progress saves, with checks for fake watching). Deleted after the month is paid out.
- Channel plan payments: partner's 80% to their business balance on hold, per payment.
- `filmPassShareMonthly` (scheduled, after month end): each subscriber's pass money (after Play's cut
  and tax) × 70% shared over the partners they watched by minutes; writes `pay_ledger` lines.
- Uses the existing 18+ money check (`requireCapability('money')`).

### Step 5: Downloads
- `filmDownloadStart` (checks title allows it, device limit), `filmDownloadCheck` (every 30 days or on
  open), `users/{uid}/film_devices/{deviceId}`.
- App: locked storage per device, delete on expiry.

### Step 6: Ads
- `ad_accounts/{id}` (advertiser, KYC link), `ad_campaigns/{id}` (budget, countries, age band, film
  types, status), `ad_creatives/{id}` (converted ad video, review status).
- `filmsAdPlan` (server builds the playlist with ad chunks for a free play), `filmsAdSeen` (phone
  confirms), daily roll-up `ad_daily/{date}_{campaignId}` (no per-person tracking kept past 30 days).
- `adCampaignSave`, `adCampaignReview` (admin), `adBudgetSweep`.
- Partner's share of ad money added monthly to their business balance.
- Before release: Play listing updated (ads declaration, data safety).

### Step 6b: Boost and Reels earnings (same ad system)
- `boosts/{boostId}`: owner, post, goal, audience, daily budget, days, status, spend; review status.
- `boostCreate`, `boostPause`, `boostReview` (admin), `boostResults`; spending stops at the budget.
- Feed: the existing recommendation service places boosted posts and reel ads with the caps above.
- `post_earnings/{postId}/days/{yyyy-mm-dd}` (owner and admins read only): views, ad money, gifts,
  remix coins. `creatorEarningsDaily` (scheduled) adds the creator's ad share to their balance on hold.
- App: Boost button and results card on own posts, Earnings line on own reels, My earnings page in Me.

### Step 7: Partner money and statements
- `film_earnings/{partnerId}/months/{yyyy-mm}`: totals per title.
- `filmStatementsMonthly` (scheduled), `filmPartnerLimitSet` (admin, two-person approval above a set amount).
- Uses existing payouts and `pay_business_balances`; no new money movers.

### Step 8: Admin tools on the website
Films area tabs from section 5, reading Firestore through admin rules and calling the admin functions above.

### Step 9: Partner portal on the website + Partner section in the app

### Step 10: Phone checks and first partners
- Try on the test phone (TECNO CL6k) on Wi-Fi and mobile data, light and dark, a teen account and an
  adult account.
- Start with 2–3 friendly film owners in one country (Kenya suggested), free-with-ads titles first,
  then channel plans and the pass.

---

## Things to watch out for
- **Copyright**: the biggest risk. Strict rights check, fingerprinting, fast takedown, and a clear
  public form for owners who find their film uploaded by someone else.
- **Delivery cost**: video for 2-hour films costs far more than reels. Start with 720p as the top on
  mobile, CDN from day one, and watch the monthly cost on the admin Health tab.
- **Play rules**: subscriptions in the app must go through Play billing (Play keeps 15% of
  subscriptions); ads need the Play listing updated before release.
- **Fake watching**: the pass shares money by minutes watched, so phones or accounts playing films on
  loop to push money to one partner must be caught (limits per account per day, muted or
  screen-off plays not counted, admin review of odd patterns).
- **Taxes**: digital service tax and withholding on partner payouts differ per country. Needs a check
  with an accountant before real money for partners is on.
- **Billing must be on** for the Google Cloud project before any of this can be deployed.

## Design notes
Oneova's own look: framed stage (rounded 25 px frame), quiet dark and light surfaces, blue for main
actions, pink only for tags (Free / Pass / Channel) and the subscriber ring, compact rows, controls
that fade. Film reels look like reels with one thin extra line, not a separate screen. No copying of any
other streaming app's layout, colours or wording.
