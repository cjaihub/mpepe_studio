# One dashboard for every account: stats, money and engagement

Written 2026-12-04. Plan approved 2026-12-04 (name "Dashboard", free Professional mode, 90 days of
daily detail). Nothing built or deployed yet.
Branch: `claude/africa-films-plan`. Goes with `FILMS_PLAN.md` (ads, boosts, subscriptions, films):
this is where people see what all of that earns them.

**In one line:** remove the scattered Earnings, Monetize, Insights and Analytics pieces under the
profile and replace them with **one advanced dashboard** of Oneova's own design: every number about
your audience, your posts, your engagement and every way you earn, in one place. Plus a full admin
version on oneova.site/admin.

---

## What is there today (and why it goes)

| Where | What it opens | Problem |
|---|---|---|
| Own profile → **Earnings** button | `/profile/earnings` → the wallet | Wallet, not earnings |
| Profile menu → **Monetize** | `/profile/monetization` (`MonetizationDashboard`) | Separate list of "features", little real data |
| Profile menu → **Insights** | `/creator/insights` (`CreatorInsightsScreen`) | Real daily numbers (`creator_daily`), but views only |
| Side drawer / Me drop-up → **Insights / Analytics** | `/social_hub/analytics` (`AnalyticsCommandCenter`) | Other platforms' stats, a different screen again |
| Feed side panel → **Analytics**, **Monetization** | same as above | Same, with hard-coded colours |
| `CreatorStudioService.getAnalytics` | — | Returns **made-up numbers** (12,450 views, $45.50); breaks the no-fake-data rule |

Five doors, four screens, one of them fake. People can't tell where their money comes from.

**After:** one **Dashboard** button on your own profile (next to Edit profile), and one Dashboard row
in the profile menu. All the old routes open the matching part of the new dashboard, so old links
and Ova shortcuts still work. The fake service is deleted. The wallet stays where it is (Wallet tab)
for spending, sending and withdrawing; the dashboard links to it for withdrawals.

---

## Decisions (approved by CJ Josh, 2026-12-04, as suggested below)

1. **Name.** Suggested **"Dashboard"** on the button. Careful with "Pro": Oneova already sells plans
   called Plus / **Pro** / Biz (`oneova_pro`), so "Pro dashboard" would sound paid.
2. **Professional mode.** Suggested: **a free switch any adult account can turn on** (Settings ›
   Account › Professional mode). It unlocks the full dashboard, earning (ads share, subscriptions,
   boosts), a category label on the profile ("Film maker", "Musician", "Shop") and contact buttons.
   Everyone else still gets a simple dashboard (views, followers, top posts). Teens: simple dashboard
   only, no money parts.
3. **How far back.** Suggested: daily detail for 90 days, monthly totals forever. Paid plans don't
   change this (no paywall on your own numbers).

---

## 1. The dashboard (app, own profile only)

Oneova look: compact rows and small charts, blue lines and bars, pink only for "new" and for money
that just arrived, light and dark mode. Summary first, detail on tap. Date picker at the top:
Today · 7 days · 28 days · 90 days · a month · custom. Every number shows the change against the
period before ("+12% vs last 28 days"). Missing data shows "not enough data yet", never 0.

### Home (the first screen)
- Four small tiles: **Money earned**, **Views**, **New followers**, **Engagement rate**
  (likes + comments + shares + saves ÷ views, in plain words: "people who reacted").
- One chart (switch between those four).
- **What's working**: 3 plain sentences from Ova ("Your reels posted after 7 pm get twice the views",
  "Your Swahili film clip brought 40 subscribers"). Optional; turns off in settings.
- Shortcuts: Withdraw, Boost a post, Set up a subscription.

### Money (every way you earn, one list)
One row per source with this period's amount and a tiny trend line:
- **Gifts** in lives and on posts (diamonds) — existing.
- **Remix coins** — existing.
- **Ads on your reels and long videos** (new, `FILMS_PLAN.md` §3).
- **Your channel subscription** (new) and **Oneova Films pass share** (new, for film partners).
- **Shop sales** (existing business balance) and **jobs / hire payments** (when the jobs plan lands).
- **Referrals** (if/when that ships).
Below: **Waiting** (still in the 7-day hold, with the date it frees up), **Ready to withdraw**,
**Paid out** (list of payouts with status), **Statements** (monthly PDF and spreadsheet, tax lines
where the country needs them). Test money is never mixed in (shown only to testers, marked "Test").
Tap a source → by day, by post, by country.

### Content (every post, live, film)
- Sortable list: views, watch time, average % watched, likes, comments, shares, saves, new followers
  from it, money from it. Filter by type (reel, photo, live, film, story).
- Each post opens its own page: views over the first 48 hours, **where viewers came from** (For You,
  Following, profile, search, shares, boost), **where they stopped watching** (a line across the
  video's length), who reacted (new vs returning followers), money from it, and a Boost button.
- Lives: peak viewers, average watch time, gifts, new followers, the moments with most chat.

### Audience
- Followers over time (gained and lost), countries and cities, languages, age groups and men/women
  (shown once 100 followers are counted; groups under 10 people are folded into "Other", so nobody can be singled out), **when your followers
  are on Oneova** (a day × hour heat grid), new vs returning viewers, top fans (gifts, comments),
  other creators your audience also follows.

### Engagement
- Engagement rate over time, comments per post, reply rate (how many comments you answered), shares
  and where they went (chat, other apps), saves, profile visits, link taps, remixes of your posts,
  story replies, how quickly your posts get their first 100 views.

### Growth and goals
- Set a goal (followers, monthly money, views); a line shows if you're on track. Reuses the Ova
  growth goals work (`lib/ova_assistant/growth/`).
- **Weekly posting goals** (added 2026-12-04 at CJ Josh's request). Three small habits for the week,
  Monday to Sunday in the person's own time zone:
  - **Posts** (reels, photos, films), **Stories**, and **Replies** (answering comments on your posts).
  - Shown as a short card on the Dashboard Home, under the four tiles: one thin blue progress bar
    per habit, filling up as you go, pink when reached. No empty rings at zero.
  - Plain hints instead of bare numbers: "2 more posts to reach your goal", "Reached! 3 stories this
    week". Early in the week with nothing done it says "New week, new start", not "0/10".
  - Starting goals are suggested from the person's last 4 weeks (a bit above their usual), never a
    fixed 10/14/10. Tap the card to change any goal or switch a habit off. Saves by itself.
  - Counted from real data only: own `content` docs created this week (posts), own stories this
    week, and own comment replies on own posts this week. Kept as weekly totals next to
    `creator_daily` so the card loads fast.
  - Optional nudges (off by default): one notification on Thursday if a goal is behind. Never
    more than one a week. Teens get the card without any money wording.
  - Ova can answer "How am I doing this week?" from the same numbers.
- Other platforms (YouTube, Instagram, Facebook, TikTok) stay in one "Other platforms" section,
  moved from today's analytics screen (`creator_analytics_service.dart`), clearly marked as their numbers.

### Business accounts
Shops get extra tabs: orders, sales, best products, visits → orders, returns (moves
`/business/insights` here). Film partners get: titles, minutes watched, subscribers, pass share,
ad money (partner portal on the website shows the same numbers).

### Export
Download any table as a spreadsheet; monthly statement as PDF. Ask Ova: "How did my last live do?"
opens the right page.

---

## 2. Where the numbers come from (real data only)

Today `functions/src/creator/insights.ts` already keeps daily totals per creator
(`creator_daily/{uid}/days/{date}`: views, plays, watch time, completes, likes, comments, shares,
follows gained/lost, gift diamonds) and per post. Extend it, don't replace it:

| New | How |
|---|---|
| Per post per day `content_daily/{postId}/days/{date}` | same triggers, plus traffic source (the feed already knows which tab played it) |
| Where people stopped watching | the feed's watch-time batches (`recordWatchTime`) send the stop point in 5% steps; stored as 20 counters per post |
| Audience groups | daily job counts followers by country, language, age group; stored only as totals, groups under 100 hidden |
| Active hours | counters per weekday × hour from views of the creator's posts |
| Money per source | one roll-up `earnings_daily/{uid}/days/{date}` fed from `pay_ledger` and the wallet ledger, split by source |
| Lives | the Live functions write a summary when a live ends |

Privacy: only totals are kept for the dashboard, never a list of who watched. Viewers' own data is
not shown to creators beyond the totals. Owner and admins read; only the server writes.

---

## 3. Admin panels on the website (oneova.site/admin)

New **Dashboard & money** area in the existing admin (`documentation_web/src/admin/`):
- **Platform overview**: daily active people, new accounts, posts, lives, watch time, by country;
  money in (coins, subscriptions, boosts, ads) and money out (payouts), Oneova's share.
- **Look up any account** (reason required, logged): see their dashboard as they see it, their
  earnings by source, holds, payouts, flags.
- **Money control**: hold or release earnings, approve big payouts (two admins above a set amount),
  refunds and take-backs, split settings per source (ads, subscriptions, pass, boosts), exceptions
  per partner.
- **Ads and boosts**: as in `FILMS_PLAN.md` §5.
- **Fake activity**: accounts or posts with odd views/likes/watching patterns, bought followers,
  loops; freeze earnings while checking.
- **Top lists**: top creators, posts, lives, films by country this week.
- **Reports**: monthly money report, tax withheld per country, exports.
Every admin action is logged (who, what, when, why). Roles: support, finance, ads, super admin.

---

## 4. Build order (each step small, tested, committed; nothing deployed without your OK)

1. **Clean up**: delete the fake `CreatorStudioService.getAnalytics` numbers; add the Dashboard
   button and route `/dashboard` (tabs: home, money, content, audience, engagement, growth); point
   `/profile/earnings`, `/profile/monetization`, `/creator/insights`, `/social_hub/analytics` and the
   menu/drawer/side-panel items to it. Remove the Earnings and Monetize buttons.
2. **Home + Content + Audience basics** from the data that exists today (`creator_daily`, post counts).
3. **Server roll-ups**: `content_daily`, stop points, traffic source, active hours, audience groups
   (new triggers/jobs in `functions/src/creator/insights.ts`, rules: owner read, server write).
4. **Money tab**: `earnings_daily` from the ledgers; holds, payouts, statements.
5. **Professional mode** switch and profile category; simple dashboard for everyone else and teens.
6. **Engagement + Growth** tabs (reuse Ova growth goals), weekly posting goals card on Home,
   Other platforms section moved in.
7. **Business and film partner tabs**.
8. **Admin area** on the website.
9. New money sources appear by themselves as the films / ads / boosts / jobs pieces land
   (each writes its source name into the ledger).
10. Phone check on the TECNO test phone, light and dark, adult and teen accounts.

## Things to watch out for
- Several agents have touched these screens (wallet, insights, analytics, Ova growth). Build on the
  newest branch and keep the wallet screens as they are.
- Counting costs: per-post daily counters add Firestore writes; keep them batched like `recordWatchTime`.
- No fake or sample numbers anywhere, also not as placeholders.
