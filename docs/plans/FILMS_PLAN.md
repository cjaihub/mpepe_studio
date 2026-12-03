# Oneova Films: African films and series inside Oneova

Written 2026-12-04. Plan only, nothing built or deployed yet. Waiting for CJ Josh's OK before any app code.
Branch: `claude/africa-films-plan` (from `claude/pay-test-money-apart`).

**In one line:** a home for African films and series next to Reels. People can watch for free with
ads, rent or buy. Film owners and companies sign up, prove they own the rights, upload, set a price,
and get paid through the payouts Oneova already has. Admin work happens on oneova.site/admin.

Working name in this doc: **Oneova Films**. You can pick another name.

---

## Decisions I need from you first

These change what gets built. My suggestion is in **bold**.

1. **Where Films sits in the app.** The bottom bar and the top row are locked. Choices:
   - a) **Add a "Films" chip to the top row (Following · For You · Biz · Films).** Most visible. Needs your OK because that row is locked.
   - b) Films opens from Discover, search and from trailer reels only. No change to locked parts, but harder to find.
2. **How people pay.** Google Play requires its own billing for films watched in the app, the same as coins.
   - a) **Rent and buy with Oneova Coins.** Coins are already sold through Play billing, so no new store setup. One price shown in coins and local money ("120 coins · about KES 150").
   - b) Separate Play products per film. Slow (each film needs a Play product) and messy.
   Oneova Pay balance can be used on the website (oneova.site/films), where Play's rule does not apply.
3. **How the money is shared.** Suggested:
   - **Rent or buy: the film owner keeps 80%**, Oneova keeps 20%. Worked out on what Oneova actually receives, after Google Play's cut and tax. Same 80% creators already get from gifts.
   - **Free with ads: the film owner gets 60% of the ad money earned while their film plays**, Oneova keeps 40% (Oneova finds the advertisers, runs the ad system and serves the video).
   - Owners who bring their own advertiser (sponsor) keep 80% of that sponsor money.
4. **Ads in the app.** Right now Oneova tells Google Play it has **no ads** and the advertising ID was removed. Ads in films means updating the Play listing (ads declaration and data safety form). Suggested: **our own ad system on our own Google Cloud, no outside ad networks, no advertising ID, no tracking across apps.** Ads are chosen by the film, the country and the time, not by following a person around.
5. **Copy protection.** Studios selling films will ask how we stop copying.
   - **Start: locked video chunks** (each chunk locked with a key that only our server hands out to a signed-in person who has the right to watch), screen recording blocked on the player, short-lived links.
   - Later, if big studios require it: Google's Widevine protection (Google gives the licence; no outside streaming company involved).
6. **Downloads to watch offline.** Suggested **yes, when the film owner allows it**: kept locked on the phone, play only inside Oneova, rentals expire 48 hours after you press play (or 30 days if never started).

---

## 1. What viewers see and do

### Browse (the Films home)
- Top: one large "Now showing" slot that plays the trailer silently inside Oneova's framed stage
  (25 px rounded frame, same as framed Reels), title, one blue **Watch** button and a pink **Rent** or
  **Free** tag. Fades controls after a few seconds, like Reels.
- Below: thin rows that scroll sideways. "Continue watching", "New from Nigeria", "Swahili series",
  "Free with ads", "Your country's top 10", "Because you watched…", "Short films by Oneova creators".
- Filters as small chips: Country, Language, Free / Rent / Buy, Genre, Series / Films. No big grid of posters.
- Search shares the app's search screen and finds films, series, actors and partners.
- Light and dark mode, blue first, pink only for tags and the live/now dot.

### Details page
- Trailer at top, then title, year, length, age rating, languages, subtitles, country.
- One clear main action: **Watch free** / **Rent 48 h · 120 coins** / **Buy · 400 coins** / **Continue (S1 E3)**.
- Under it: short story, cast (cast with Oneova accounts link to their profiles), partner's page,
  episodes list for series (season picker), "More like this".
- Small actions: Save, Share (to chat or a reel), Download (when allowed), Report.
- The partner's verified badge so viewers know it's the real owner.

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
- The phone checks with the server at least every 30 days; if the rental ended, the right was removed
  or the account changed, the file is deleted.
- Limit: 5 phones per account, 10 downloads at once (can be changed without an update).

### Age and family rules (built on the teen bands that already exist)
- Every film and episode gets a rating: **All**, **7+**, **13+**, **16+**, **18+**. The partner proposes
  it, our reviewer confirms it, and a country board certificate is stored when there is one.
- Under 13: no account today, so nothing changes.
- 13–15 (`teen13`): All, 7+ and 13+ only. 16–17 (`teen16`): up to 16+.
- 18+ films need the existing `matureContent` check and a confirmed age; they never show in rows,
  search or trailers for younger people.
- Teens can't rent or buy (coins are 18+ already). A linked parent can unlock free films above the
  teen's band one by one, never 18+.
- Optional viewing PIN for a shared phone, set in Settings › Films.
- Kids' ads rule: no ads for alcohol, betting, dating or adult products on 13+ and below, and none
  ever shown to a teen account.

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
- Free films and free episodes only. Rented or bought films never show ads.
- **Before the film**: at most one ad, up to 30 s, skippable after 5 s.
- **Breaks inside the film**: only at scene changes the job found and the partner approved, about one
  break every 15–20 minutes, at most 2 ads per break. A small quiet dot on the timeline shows
  where breaks are. Never in the last 5 minutes.
- **Pause screen**: a small still banner beside the paused picture, gone as soon as you press play.
- **Films home**: one marked "Sponsored" slot per screen at most, looks like a normal row card.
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
- Not in this version: outside ad networks, ads that follow a person across apps, ads in Reels or chat.

### Who gets what (suggested, see decision 3)
| Money | Film owner | Oneova |
|---|---|---|
| Ads Oneova sold, shown during your film | 60% | 40% |
| Sponsor you brought for your own film | 80% | 20% |
| Rent and buy (after Google Play's cut and tax) | 80% | 20% |

Each month the partner sees how many ads ran in their films, the money they made and the rate per
1,000 views, in plain words.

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
- **Where** it can be shown (countries), **from when to when**, and **how** (free with ads, rent, buy,
  downloads allowed or not).
- Music rights confirmation (the most common problem).
- Country classification certificate where it exists (for example Kenya's film classification board
  or Nigeria's film and video censors board), otherwise our reviewer sets the age rating.
- The fingerprint check (section 2) must come back clean.
The server enforces the dates and countries: a title disappears by itself when its licence ends or
in a country it isn't cleared for.

### Upload and review
1. Partner creates the title (film or series → seasons → episodes), fills in details, languages, cast.
2. Uploads the master file from the website (resumable, big files fine, progress shown). Posters,
   trailer, subtitles too. The trailer can also be posted as a Reel that links to the film.
3. Conversion runs (section 2). Partner can watch the converted copy and pick ad break points.
4. Review by an Oneova reviewer on /admin: rights papers, age rating, quality, picture/sound check,
   content rules. Outcomes: **Approved** / **Needs changes** (with a note) / **Refused** (with reason).
5. Partner picks a release date or publishes right away. Can pause a title any time.

### Prices
Per title the partner picks one or more:
- **Free with ads**
- **Rent** (48 hours from first play, 30 days to start) — suggested range shown per country.
- **Buy** (keep watching for as long as the title is on Oneova; if the licence ends we tell buyers
  early and, where the law requires, give coins back).
- Series: per episode, per season or whole series; first episode free is suggested.
- Launch offers: lower price for a set time.
Prices are in coins in the app with the local money estimate next to it; on the website in local money.

### Earnings and payouts (existing rails only)
- Each rent, buy and ad view writes a line to the existing money record (`pay_ledger`) and adds to
  the partner's business balance, test and real money kept apart as today (`PAY_LIVE_COUNTRIES`).
- Same 7-day hold as creator payouts (covers refunds and fraud), then withdraw through the
  existing payouts (mobile money or bank).
- Companies need higher limits than creators (today one withdrawal is capped at $2,000): a
  "partner" limit set per partner by admins after the company check.
- Monthly statement (PDF and spreadsheet) per title: views, hours watched, rentals, sales, ad money,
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
- **Ads**: advertisers to check, ads waiting for review, running campaigns, minimum prices per country,
  pause any ad at once.
- **Reports and takedowns**: viewer reports, copyright claims from outside owners (a public form on
  the website), takedown in one click with a reason, kept as a record.
- **Money**: partner balances, payouts waiting, refunds, monthly statement runs. Money actions need a
  second admin to approve above a set amount.
- **Featured rows**: choose the "Now showing" slot and curated rows per country.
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
  (draft / converting / in review / approved / live / paused / ended), offers (free / rent / buy + prices),
  licence start/end, downloadsAllowed.
- `films/{titleId}/seasons/{n}` and `.../episodes/{episodeId}` for series.
- `films/{titleId}/versions/{versionId}`: the converted copy (playlist path, ladder, ad breaks,
  fingerprint, status). Only the server writes this.
- `film_rights/{titleId}`: rights papers (private; partner members and admins only).
Rules: anyone signed in reads `live` titles allowed for their age band (age checked on the server
for lists); only partner members edit their drafts; only the server and admins change status.
Functions: `filmPartnerApply`, `filmPartnerReview` (admin), `filmTitleSave`, `filmTitleSubmit`,
`filmTitleReview` (admin), `filmsCatalog` (lists rows for a person's country and age band).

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
- App: Films home, details, player (reusing the Reels player pieces), settings, search.

### Step 4: Rent and buy with coins
- `film_access/{uid}_{titleId}`: what a person may watch and until when. Only the server writes.
- `filmRent`, `filmBuy` (take coins, write `pay_ledger` lines, add the partner's 80% to their
  business balance on hold, give access; one-time request id so double taps never charge twice),
  `filmRefund` (admin or automatic when playback failed).
- Uses the existing coin checks (18+, `requireCapability('coins')`).
- Website: rent/buy with Oneova Pay balance (test money kept apart as today).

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
  then rentals.

---

## Things to watch out for
- **Copyright**: the biggest risk. Strict rights check, fingerprinting, fast takedown, and a clear
  public form for owners who find their film uploaded by someone else.
- **Delivery cost**: video for 2-hour films costs far more than reels. Start with 720p as the top on
  mobile, CDN from day one, and watch the monthly cost on the admin Health tab.
- **Play rules**: films in the app must be paid through Play billing (we use coins); ads need the Play
  listing updated before release.
- **Taxes**: digital service tax and withholding on partner payouts differ per country. Needs a check
  with an accountant before real money for partners is on.
- **Billing must be on** for the Google Cloud project before any of this can be deployed.

## Design notes
Oneova's own look: framed stage (rounded 25 px frame), quiet dark and light surfaces, blue for main
actions, pink only for tags and the "now" dot, compact rows, controls that fade. No copying of any
other streaming app's layout, colours or wording.
