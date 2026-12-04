# Oneova Work: jobs and hiring inside Oneova

Written 2026-12-04. Plan only, nothing built or deployed yet. Ten decisions made 2026-12-04 (all job money, salaries included, through the Oneova Wallet), two open (section "Decisions still open"); live interviews and the AI skills check added the same day; waiting for CJ Josh's go before any app code.
Branch: `claude/jobs-plan` (from `claude/pay-test-money-apart`).

**In one line:** every Oneova account gets a **Work** area under its profile, with two sides: **Find
work** and **Hire**. People find **local jobs near them** and **remote jobs from anywhere in the
world**, apply in one or two taps (even by voice, in their own language), and get picked because
they **proved their skill**, not because they used the right keywords. Hirers post a job, get a short
ranked list of proven people, talk and interview in Oneova chat and calls, and pay safely: the money is
**held by Oneova until the work is approved**, then goes to the worker's Oneova balance and out to mobile
money or bank. Same account, same ID check, same wallet. A web portal on **oneova.site/work** does the
same in a browser, and everything is controlled from **oneova.site/admin**.

Working name in this doc: **Oneova Work** (the skill levels: **Skill Proof**). You can pick other names.

---

## Decided (CJ Josh, 2026-12-04)
- **Admin from the app is a link out.** People with the admin role see one extra row, "Admin", in
  Me › Settings. It opens oneova.site/admin in the browser, already signed in. The public app keeps no
  admin screens; all admin work happens on the website.
- **How Oneova earns from workers: a one-time USD 20, then 10% of each payment. Nothing else.**
  - **Applying is always free.** No credits, no paying to apply, no paying to stand out.
  - **One-time USD 20**, once per worker for life, only when they get their **first paid job**. It is
    taken from that first payment, never asked for up front (so the rule "no real job asks you to pay
    to get it" stays true). If the first payment is small, at most half of each payment goes to it until
    the USD 20 is covered. Shown in local money ("one-time KES 2,580").
  - **10% of every payment** a worker receives (milestones, hours, packages, paid calls, bonuses), on every
    job, with every hirer. The worker keeps 90%. No lower rate after a set amount.
- **Hirers pay no fee** on Oneova balance or mobile money. On card payments (mostly international
  hirers), the hirer pays a small handling fee shown before paying (the card partner's cost, about 3%).
- **All job money goes through the Oneova Wallet.** Local day jobs and small gigs too: no "pay in
  person" or cash option. The hirer holds the money in the Wallet before the work starts, and the worker
  is paid into their Wallet when the job is confirmed (the same "Job done" code or tap). Every job is
  protected, and the one-time USD 20 and 10% work the same everywhere.
- **Full-time and part-time positions:** posting is free for verified hirers, up to 3 open positions.
  More open positions or a "Featured" spot cost a small flat price per month.
- **Salaries are paid through the Oneova Wallet too** (section 7, "Salaries"). The employer puts each
  month's pay on hold before payday, and it lands in the worker's Wallet on payday. The fee on salaries
  is open decision 12.
- **Work is approved on its own** when a worker submits it and the hirer says nothing: after **7 days**,
  or **3 days for local jobs**. Protects workers from hirers who vanish. Admins can change the days in
  Settings without an app update.
- **Higher limits for job earnings.** Today a verified account can withdraw USD 200 a day and keep
  USD 500 (`LIMITS_USD` in `functions/src/pay/sendLogic.ts`). Money a verified worker earned from a held
  job payment can be withdrawn **up to USD 2,000 a day** (the creator payout ceiling, `MAX_WITHDRAW_USD`),
  and **isn't counted against the "keep" limit for 30 days**. Other money keeps today's limits. The
  usual fraud checks and the 7-day hold on card money from new hirers still apply.
- **Work is 18+ only in this version.** Teen accounts (`teen13`, `teen16`) don't see the Work row, job
  search, or work profiles, and every Work server call checks `requireCapability('money')`. Portfolios
  or unpaid school projects for 16–17 can be looked at later; paid jobs for under-18s never.
- **Jobs abroad are allowed, with strict checks** (section 6, "Jobs abroad"). This is where the worst
  scams and trafficking happen, so these jobs get the most checks in the whole system.
- **Skill tests are written by Ova and checked by people.** Ova drafts the tests for each skill (Vertex AI /
  OpenRouter, as today), an admin reviews and publishes them, and trusted top workers can suggest
  questions that an admin approves. No outside test company.
- **Hourly work is in the first version**, next to fixed price and milestones: a weekly limit of hours,
  the hirer holds each week's money first, a timer on phone and computer, hours approved weekly
  (section 7, "Hourly work").

## Decisions still open

Decisions 1–10 were decided on 2026-12-04 (listed above). Two are left. My suggestion is in **bold**.

9. *(decided, see above: no Boost, applying always free)*
10. *(decided, see above: the same 10%)*
11. **Hand-picked shortlist for bigger jobs** (an Oneova talent person, helped by Ova, picks 3–5 checked
    people within 24 hours). **Suggested: free for jobs above USD 1,000 in this version**, to win serious
    hirers; later it can be a paid service for companies.
12. **Fee on salaries.** Earlier the plan said "no cut of anyone's salary"; the worker fee is now
    "10% of every payment". **Suggested: a lower salary fee, 3% of each salary, paid by the employer on
    top (the worker gets the full salary)**, because 10% taken from a monthly wage is a lot for a
    full-time worker and makes Oneova look costly next to a bank transfer. The one-time USD 20 still
    applies from the first salary. Other options: the same 10% from the worker, or no fee on salaries.

---

## 1. Where it lives

- **No new tab, no change to the top row or bottom nav** (Reels | Chat | STUDIO(+) | Wallet | Me stay locked).
- **Me tab › "Work"**: one compact row that opens the Work area (`/work`). Inside, a small switch at the
  top: **Find work** · **Hire**. The app remembers the last side used.
- **Public profile › "Work" section**: on anyone's profile, a thin row "Available for work · Graphic
  design, Video editing · ★ 4.9 (23)" opens their work profile. Hidden when they're not open to work.
- **Search** gets a **Jobs** filter and a **People to hire** filter.
- **Ova**: "find me a driving job near me", "post a job for a plumber tomorrow in Kilimani", "how is my
  application going?" all work by voice or text, in the person's language.
- **Wallet**: a "Held for work" line when money is held for a contract, and work earnings show in the
  history like other money.
- **Chat**: each job conversation is a normal chat with a small job bar on top (title, status, next step).

Routes (all with a back path, `context.push`): `/work`, `/work/find`, `/work/hire`, `/work/job/:id`,
`/work/profile/:uid`, `/work/contract/:id`, `/work/apply/:jobId`, `/work/skills`, `/work/post`.

---

## 2. The worker's side (Find work)

### Setting up a work profile (once, about 2 minutes)
- Starts from the Oneova account: name, photo, country, languages are already known. The **verified name
  from the ID check** (`kyc/{uid}`) shows with the blue verified badge; no second sign-up.
- **Tell Ova what you do**: "I'm a tailor in Kisumu, I make dresses and suits, 6 years." Ova fills the
  profile (headline, skills, years, area) and the person fixes anything with a tap. Works by voice for
  people who don't like typing or don't have a CV.
- **Skills**: pick from a skills list (grouped: trades, driving and delivery, care and home, farming,
  beauty, building, tech, design, writing and languages, teaching, sales, office). Each skill shows its
  **Skill Proof level** (section 4).
- **Portfolio**: photos, videos, documents, links. Can reuse their own reels and photos with one tap
  ("add to portfolio"). Each item says which skill it proves. For trades: before/after photos, a short
  video of the work.
- **Work history**: past jobs on Oneova fill in by themselves (with the rating). Past jobs outside Oneova
  can be added; a past employer who is on Oneova can confirm it (then it gets a small "confirmed" tick).
- **Endorsements**: people who hired them, or worked with them, can vouch for a skill in one line.
  Endorsements from someone who actually paid them on Oneova count more and say so.
- **How I work**: local, remote or both; how far they travel (2 / 5 / 10 / 25 km or the whole city);
  days and hours; usual price ("from KES 1,500 a day", "USD 15 an hour"); time zone; languages and level.
- **Remote ready** (only for remote): a quick internet speed check, a device check (phone only / laptop),
  and the language level from a short test. Hirers see "Remote ready · laptop · good internet".
- **Open to work** switch. Off means hirers can't find them and no new invites come.
- Privacy: phone number, email and exact location are **never shown**. Hirers see the area ("Westlands,
  Nairobi"), not the address. CV files are seen only by hirers they apply to.

### Finding work
- The Find work page opens on **For you**: a short list of jobs matched to their proven skills, with
  three chips on top: **Near me** · **Remote** · **Saved**. More filters in one sheet: type (day job,
  project, part-time, full-time), pay, distance, posted today, "Payment held" only, verified hirers only.
- Each job is one compact row: title, hirer (verified badge), pay, "3 km away" or "Remote · from the UK",
  posted time, and a small pink **Payment held** tag when the money is already held by Oneova.
- Tapping opens the job page: what's needed, pay, when, where (area only), the skills it asks for and the
  person's own level for each ("You: Tested ✓"), a short line **"Why this is a match for you"**, and
  the hirer's record (jobs posted, paid on time, rating from workers).
- **Job alerts**: a quiet notification when a strong new match appears (at most a few a day, settings
  to change it). Later: SMS alerts for people with little data (costs money per SMS, so it's a later step).

### Applying (easy on purpose)
- **Quick apply** (local jobs and simple gigs): one tap. The profile and proofs go with it. Optional:
  a short voice note ("I can come tomorrow at 8") in any language; the hirer hears it or reads it
  translated (same translation as reels and chat).
- **Proposal** (projects): price (or accept the hirer's budget), how many days, an optional milestone
  split Ova suggests, a short note (Ova can help write it from what they say), and up to 3 portfolio items
  picked for this job.
- Before applying, a short check: "This job asks for a Tested level in Video editing. Take the 10-minute
  check now?" Applying is still allowed; the hirer sees the level as it is.
- **Fair limit**: a worker can send up to 20 applications a day (stops spam, gives hirers better lists).
- **My applications**: Sent · Viewed · Shortlisted · Interview · Offer · Not chosen. A hirer who closes a
  job must give a one-tap reason, so no one waits forever without an answer.

### When working
- **My work**: active contracts, the next step on each ("Submit milestone 2 by Friday"), money held,
  money coming, money paid.
- Submit work: files, photos, links, a note. Local jobs: the worker taps **"Job done"** and the hirer
  confirms with a code or a tap, the same way buyers confirm deliveries today.
- **Hourly contracts**: a **Start / Stop timer** on the contract, on the phone or in the Oneova desktop
  app. It keeps counting without internet and sends the hours when the phone is back online. Each block
  of time gets a one-line note ("cut the intro video"). The worker sees "This week: 14 h of 20 h ·
  USD 168".

---

## 3. The hirer's side (Hire)

### Who can hire
- Any adult with a verified Oneova account (`kyc/{uid}` verified). A person hiring for themselves needs
  only that.
- **Companies** hire through their **business account** with the Oneova ID business check
  (`functions/src/identity/business.ts`). Their jobs show the company name and the business badge.
- New hirers start with limits (for example 3 open jobs, one contract at a time above USD 500) that lift
  after paying workers on time.

### Posting a job (under 2 minutes)
- **Say it or type it**: "I need someone to paint a 3-bedroom house in Ruiru next week, budget 25,000."
  Ova turns it into a clear job: title, what's needed, skills, place, dates, pay, and suggested
  questions for applicants. The hirer checks and edits.
- Job types:
  - **Day job / gig** (local, one day to a few days): pay per day or per job.
  - **Project** (local or remote): fixed price with milestones.
  - **Hourly** (mostly remote, also local, for example a part-time helper): a rate per hour and a most
    hours per week; paid weekly for the hours worked (section 7, "Hourly work").
  - **Part-time / full-time position** (local, remote or both): salary range required (no hidden pay),
    contract type, start date, payday. The salary is paid into the worker's Oneova Wallet.
  - **Job abroad** (the worker moves to another country for the job): only for checked employers and
    agencies, with every job read by a person before it goes live (section 6, "Jobs abroad").
- Choose **who can apply**: anyone, or only people at a skill level ("Tested or higher in Excel"), only
  within X km, only in some countries or time zones, only some languages.
- **Hold the payment now** (projects and gigs): the hirer can put the first milestone on hold when
  posting; the job then shows the pink **Payment held** tag and gets more and better applicants.
- Every job is checked before it goes live (section 6); most pass in seconds.

### Choosing people
- **Shortlist first**: the hirer sees the best 10 applicants ranked by skill proof and fit, each with
  one line "why": "Proven in tiling · 31 jobs · 4.9 · 2 km away · can start Monday".
- **Skills-first view** (on by default): the first look shows skills, proofs, ratings and price. Photo,
  name and age details show after the hirer opens the person or shortlists them. This helps fair
  choosing by skill. The hirer can switch it off.
- **Invite**: the hirer can also invite proven people who didn't apply (they get one invite, can say no).
- Compare 2–3 people side by side (skills, proofs, price, availability).
- Simple statuses with one-tap actions: Shortlist, Message, Interview, Offer, Not this time (the person is
  told politely, and the reason is never shared if the hirer chose "prefer not to say").

### Interviews
Three ways to interview, all inside Oneova. Recording, notes by Ova and scoring only happen when the
candidate agreed at the start; a small pink dot shows the whole time they're on. No hidden recording.

**1. Live interview with the hirer (Interview room)**
- "Invite to interview" sends times to pick (in each person's own time); the worker picks one and both
  get reminders. The interview is an Oneova voice or video call (encrypted, as calls are today), opened
  from the job chat, and works on phone, desktop app and oneova.site.
- **Interview room tools**, in one small tray that hides when not used:
  - the job, the candidate's profile, Skill Scores and proofs on one side panel (hirer only);
  - **question list** prepared before the call (Ova suggests questions for the job's skills), tick them
    off as you go;
  - **live notes** and a **scorecard** per skill (1–5 with a word on why), only the hirer sees them;
  - **Ova quiet helper** (hirer only, if turned on): suggests a follow-up question when an answer is
    vague, and shows live subtitles translated when the two speak different languages;
  - **shared space** for practical tasks: share screen, a shared document or code pad, a whiteboard, or
    "show me" with the back camera for trades (the candidate shows the work in their hands);
  - **panel interviews**: up to 4 people from the hiring company join; each fills their own scorecard.
- After the call: Ova's short summary (what was asked, the strong and weak answers with times in the
  call), the scorecards side by side, and **Compare candidates** for everyone interviewed for the job.
- Low data: switch to voice only with one tap; the call keeps going on a weak connection.

**2. Ova interview (live AI interview, any time)**
- Ova runs a live voice or video interview on its own, in the candidate's language, any time of day
  (Ova Live voice on Vertex AI, as Ova uses today). Used two ways:
  - **for a job**: the hirer turns on "Ova first interview" so every applicant can do a 10–20 minute
    interview at once, and the hirer gets a ranked list with scores and the best moments;
  - **for a skill**: part of the skills check (section 4), so a worker can earn a Skill Score without
    waiting for a person.
- Ova asks the questions for the skill or job, **asks follow-ups based on the answers** (so memorised or
  copied answers don't work), and can ask for a practical part: share the screen and do a small task,
  or show something on the camera ("show me the stitches on this hem").
- At the end the candidate sees a short "how it went" with what they did well and what to practise, and
  can do it again later (retake rules in section 4).
- The hirer sees only what the candidate agreed to share: the score per skill, a short summary, and the
  best moments as short clips or quotes.

**3. Recorded answers (when live doesn't fit)**
- The hirer sets up to 5 questions; the candidate records short video or voice answers when it suits
  them (good for weak internet: answers upload when connected). Ova adds a transcript and translation,
  and can score the answers on the same skill scale.

**Fair scoring rules for all interviews (Ova and people)**
- Ova scores **only what was said and shown**: correct knowledge, the quality of the work, how clearly the
  task was explained. **Never** looks, face, skin, age, accent, gender, tribe, background, or a stammer
  or disability. Ova doesn't read emotions or "personality" from faces or voices.
- Every Ova score comes with the reasons and the moments it's based on, so a person can check it.
- A candidate can **ask for a person to look again** at any Ova score once per interview.
- **Practical check**: the hirer can also ask for a short paid trial task (a small milestone).

### Offer and contract
- **Make an offer**: price, milestones (what, how much, by when), start date, place or remote, and any
  extra terms. Ova writes the agreement in plain words from those details (a short page, not legal
  language), in both people's languages.
- **Both approve on their phones with face or fingerprint**, the same signed approval Oneova Pay already
  uses (`pay/devices.ts`). The signed agreement is kept and can be downloaded as a PDF.
- Full-time positions: the offer is a written offer letter both sign the same way, with the salary,
  payday and notice period. The salary then runs through the Wallet (section 7, "Salaries").

---

## 3b. Full freelance tools

Everything a complete freelance marketplace needs, in Oneova's own design and words.

### Contract room (one place per contract)
- Every contract has one **contract room**: the chat, files, milestones or weekly hours, money held and
  paid, the signed agreement, changes made to it (with dates), and the reviews at the end. Nothing has to
  be found in other screens.
- Actions in the room: **Add milestone**, **Change terms** (the other side approves the change with face
  or fingerprint), **Ask for changes** (up to 2 per milestone), **Add bonus**, **Pause**, **End
  contract**, **Something's wrong**.
- **Bonuses and tips**: the hirer can pay a bonus at any time, alone or with a milestone. Same fee as the
  contract.
- **Offer to more than one person**: the hirer can send the same offer to several people for work that
  needs many (for example 5 transcribers), each getting their own contract.

### Bring your own client
- A worker who already has a client outside Oneova can send them a **pay link** for a contract
  (milestones or hourly). The client signs in or makes a free account, pays, and the money is held the
  same way, with the same dispute help. Same 10% fee as any other payment.

### Ready services ("Work packages")
- Workers can sell **ready services** with a fixed price, as well as waiting for jobs: "Logo design, 3
  ideas, 2 changes, 3 days, USD 40". Up to 3 levels per package (Basic, Standard, Premium) with what each
  includes, and extras ("Fast delivery +USD 10").
- The hirer buys it straight away. The money is held, the worker delivers in the contract room, and the
  hirer approves (or it's approved on its own after 3 days). Same 90% to the worker.
- **A package can have its own reel**: a short video showing the work, shown in Reels with a small
  "Get this service" button. People find work packages in the feed where they already spend time.
- Hirers browse packages in **Hire › Services**, with the same filters and skill levels as people.

### Paid consultations
- A worker can offer a **paid call**: 30 or 60 minutes of advice for a set price ("Talk to a tax
  consultant, USD 20 for 30 min"). The hirer books a time, pays (money held), and the call happens in an
  Oneova video call from the contract room. The money is released when the call has taken place (both
  joined, at least 80% of the time), or refunded if the worker didn't join.

### Several focused profiles
- A worker who does different kinds of work can have **up to 3 focused profiles** under one account
  (for example "Video editor" and "Translator"), each with its own headline, price, portfolio and
  matching skills. Reviews and Skill Proof stay with the person; each profile shows the ones for its work.

### Teams (worker groups and small agencies)
- Workers can form a **Team** with a team profile (name, team lead, members and their skills, team
  portfolio, team reviews). Hirers can hire the team; the team lead takes the contract and picks who does
  the work.
- The lead sets **how money is shared**: each member's share is paid straight into each member's own
  Oneova balance when a milestone or week is released. The lead never holds members' money.
- A team needs a verified lead; a team that earns above a level set by admins also needs a business
  check (Oneova ID business).

### Company hiring accounts
- A business account can add **colleagues** with roles: **Post and hire**, **Approve payments**,
  **Look only**. A spending limit per person, and big payments need a second colleague's approval.
- One monthly statement for the company with every contract, and invoices for each payment.
- **Saved people lists** ("Good designers") shared within the company, and **re-hire** in one tap.

### The hirer's record (what workers see before applying)
- Payment checked (a card or balance is ready), total paid to workers on Oneova, how often they hire
  after posting, average rate they pay, open jobs, reviews from workers, how fast they reply, their
  country and local time now. Workers can avoid hirers who post and never hire.

### Finding the right people faster
- **Screening questions** on a job (up to 5), and **attachments** with proposals.
- **Saved searches** with alerts, for both sides ("Remote React jobs above USD 15/h").
- **Invite list**: a hirer can invite up to 20 people per job; they see they were invited.
- **Hand-picked shortlist** for bigger jobs (decision 11).
- **Oneova Expert** tier, above Proven: Proven people who also passed a live interview with an expert
  reviewer in their skill. Kept to a small top group and re-checked every year.
- **Availability**: "Available now / from Monday / full this month", and **usually replies within an
  hour**, both shown on the profile.

### Invoices, statements and taxes
- Every payment makes a receipt for the hirer and an earnings slip for the worker (with both names, the
  work, the amount, the fee and the date), downloadable as PDF.
- Monthly and yearly earnings statements for workers, and spending statements for hirers.
- Tax taken at the source (where a country requires it) comes later, country by country.

---

## 4. Skills check and matching

### Skill Proof levels (shown on every skill)
| Level | What it means | How someone gets it |
|---|---|---|
| **Claimed** | The person says they can do it | Adding the skill |
| **Tested** | Passed an Oneova skill check | Test passed (section below) |
| **Shown** | Real work reviewed and accepted as proof | Work samples or a live demo checked by a reviewer |
| **Proven** | Paid work on Oneova with good ratings in this skill | At least 3 approved paid jobs in this skill rated 4+ |
| **Certified** *(extra tick)* | A real certificate or licence was checked | Document checked with the issuer, or by a reviewer |

Levels can go down: a run of poor ratings or a confirmed cheat removes "Proven" or "Tested".

### Skills check for every kind of skill (scored by Ova)

**All kinds of skills.** The skills list covers every kind of work, not only office and tech, grouped
for easy picking, for example:
- **Trades and building**: plumbing, electrical, carpentry, masonry, welding, painting, tiling, roofing.
- **Driving, delivery and machines**: driving (car, motorbike, truck), forklift, mechanics, phone repair.
- **Home, care and beauty**: cleaning, cooking, child care, elder care, hair, nails, make-up, tailoring.
- **Farming and food**: crops, animals, irrigation, food processing, catering.
- **Sales and customer care**: selling, call centre, shop keeping, market work.
- **Office and money**: bookkeeping, data entry, Excel, admin, HR, mobile money agent work.
- **Tech**: coding (many languages), websites, apps, data, IT support, networks, cyber safety.
- **Design and media**: graphic design, video editing, photography, music, animation, 3D.
- **Writing and languages**: writing, translation, transcription, teaching languages, interpreting.
- **Teaching and health**: tutoring, nursing, pharmacy, community health (licence needed for some).
- **Professional**: law, accounting, marketing, project work, research.
Admins can add skills at any time (no app update). Each skill has its own **check recipe**.

**How a check works.** Each skill's recipe mixes the parts that fit it. A tailor isn't asked to write an
essay, and a coder isn't asked to show a hem:
| Part | What happens | Good for |
|---|---|---|
| **Quick questions** | timed questions, drawn from a large set so no two people get the same | rules, safety, knowledge |
| **Practical task** | do a small real task in the app and send it (edit a clip, fix a spreadsheet, write code that runs, translate a paragraph) | office, tech, design, writing |
| **Ova interview** | a short live talk with Ova about the work, with follow-up questions | every skill, especially for people who don't read or write much |
| **Show it on camera** | do or show the work live or in one recorded take, Ova looks at it | trades, beauty, care, cooking, farming |
| **Work samples** | photos, videos or files of past work, checked as real | everyone |
| **Certificate or licence** | uploaded and checked | jobs that need one by law |

All of it works in the person's language (spoken or written), on the phone, with low data. People who
can't read well can do the whole check by voice.

**How Ova scores it.** Our own AI only: Ova's Vertex AI and OpenRouter models for talk and text (as today),
and open vision models running on our own Google Cloud for photos and videos of work. No outside
testing company.
- Each skill has a **marking guide** (what a beginner, a good worker and an expert would do), written by
  Ova and approved by an admin, with real example answers for each level so marking stays steady.
- Ova marks every part against the guide **twice, separately**; if the two marks are far apart, or the
  result is close to a level line, a person (admin or trusted top worker) checks it.
- Code is run, not just read. Spreadsheets and translations are checked against the right answers.

**The Skill Score.** Each checked skill gets a **score from 0 to 100** and a plain label:
| Score | Label |
|---|---|
| 0–49 | Still learning (not shown on the profile) |
| 50–69 | Good |
| 70–84 | Strong |
| 85–100 | Expert |
- With the score, the person sees what they did well and what to practise, part by part.
- A score of 50+ gives the **Tested** level; a score of 85+ plus a passed Ova interview with a person
  checking is needed for the **Oneova Expert** tier (section 3b).
- Scores are **private until the person chooses to show them**. Shown scores appear on the profile next
  to the skill ("Video editing · Strong · 78"), and hirers can filter by them ("Strong or higher").
- Scores last 2 years; after that "checked in 2026" shows until the person takes it again. Paid work on
  Oneova keeps a skill up to date on its own.

**Fair play.**
- At the start the camera checks it's the same face as the ID check (the existing ID selfie).
- During the check: time limits, copy-paste off, leaving the app pauses the check, and for higher scores
  the camera stays on. Ova notices a second voice giving answers or answers read from somewhere else, and
  marks the attempt for a person to check (never bans on its own).
- Retakes: after 7 days, then 30 days. A confirmed cheat removes the score and blocks checks for 6 months.

**Fair to everyone.** Admins see pass rates and average scores per skill by country and language. If a
check is much harder for one language or country, it is fixed before more people take it.

### Proof of work
- Portfolio items can be sent for review as proof of a skill. A reviewer (admin or trusted top worker,
  paid per review later) checks they're real and match the skill: no stolen photos (reverse image
  check on our own Google Cloud), no AI-made fakes passed off as real work.
- Certificates and licences (driving licence, nursing licence, trade certificate, degree): uploaded to the
  same private storage as ID photos, checked by a reviewer, and with the issuer where it has a way to check.

### How matching ranks people (and jobs)
A score for each person and job, worked out on the server (never in the app):
1. **Skill proof** for the skills the job needs (biggest part): Proven > Shown > Tested > Claimed,
   plus Certified when the job needs a licence, and the **Skill Score** (and the Ova interview score
   for this job, when the hirer used one) within each level.
2. **Track record in this kind of work**: ratings, jobs finished, on time, repeat hirers.
3. **Fit**: distance and travel range (local), time zone and hours overlap (remote), languages, price
   within budget, available on the dates.
4. **Reliability**: replies fast, few cancelled contracts, few disputes lost.
5. **Room for newcomers**: a share of every shortlist (about 2 of 10) goes to the best new people who are
   Tested or Shown but have no jobs yet, marked "New on Oneova Work". Without this, new people never start.

What never counts: gender, religion, tribe or ethnicity, age (beyond 18+), or payments of any kind. Paid "Featured"
jobs are labelled and never change how people are ranked. The text of the job and the profile still
helps (Ova understands meaning, not just exact words), using the same meaning search already used in
`globalSemanticSearch`.

For workers, jobs are ranked the same way from the other side, plus how well the hirer pays and treats
workers.

---

## 5. Ratings, reviews and endorsements

- After every finished or ended contract, **both sides rate each other** within 14 days: stars plus 2–3
  quick points (for workers: quality, on time, communication; for hirers: clear brief, paid on time,
  respectful), and an optional short comment.
- **Both reviews appear at the same time** (after both are in, or after 14 days), so no one rates in
  revenge.
- Only paid work on Oneova can be reviewed. No reviews from strangers, no buying reviews.
- A person can reply once, publicly, to a review about them. Reviews with insults, personal data or lies
  can be reported and removed by admins (with a reason kept).
- **Job success**: one simple number per worker: of their contracts, how many ended well. Shown as
  "96% of jobs ended well".
- **Badges** (pink accents, small): Verified (ID check), Business verified, Remote ready, Top rated (top
  10% in a skill with 10+ jobs), Fast reply, Rising (new and doing well). Kept few, so they mean something.

---

## 6. Trust and safety

### Fake jobs and scams
- **Every new job is checked** before it goes live: Ova reads it for scam signs and either lets it
  through, sends it to the admin review queue, or blocks it with a plain reason. Known signs:
  - asking the worker to **pay anything** (registration fee, training fee, uniform, "processing", visa),
  - pay far above normal for the work ("earn USD 500 a day from home"),
  - moving to another app or asking for phone numbers or ID copies early,
  - "free visa", "travel paid, pay us back later", or jobs far from home that skip the "Jobs abroad"
    checks below,
  - copy-pasted jobs seen elsewhere from other accounts, many jobs from a brand-new account.
- **Rule in plain words, everywhere: "No real job on Oneova ever asks you to pay to get it."** It shows
  on job pages and in the first job chat.
- New hirers' first jobs go through review, and hirers who **hold the payment** first get a faster check.
- In job chats, Oneova gently warns (doesn't block) when someone shares a phone number, an outside payment
  link, or asks to pay outside Oneova: "Jobs on Oneova are paid only through the Oneova Wallet. Paying
  outside it means no protection." Repeated attempts to take payment outside the Wallet freeze the
  account until an admin looks.
- A pattern of reports or of workers saying "this hirer didn't pay" freezes the hirer's jobs until an
  admin looks.

### Fake profiles
- Applying for paid work and hiring both need the ID check (name on ID = name on work profile, face
  matched to the ID; `functions/src/creator/kyc.ts`).
- One person, one work profile: duplicate checks on ID number, face, device and payout method.
- Portfolio and certificate checks (section 4). AI-made "work samples" are not accepted as proof.
- Fake reviews are blocked by design (paid work only); rings of accounts rating each other are flagged.

### Jobs abroad (worker moves to another country)
Allowed, with these checks. A job abroad that fails any of them doesn't go live.
- **Who can post:** only a **verified business** (Oneova ID business check) that is the real employer
  in the destination country, or a **recruitment agency with a valid licence** in the worker's country
  where the law asks for one (for example the national employment authority's list in Kenya). Admins
  check the licence, and it is checked again every 6 months. No private persons, no new accounts.
- **A person reads every job abroad** before it goes live, and again whenever it changes. Ova's scam
  check runs too, but never approves one on its own.
- **The worker never pays anything**: no recruitment fee, visa fee, ticket, medical or training cost
  taken from the worker, now or "paid back from salary". The employer pays these. One report of a
  worker being asked to pay freezes the employer's jobs.
- **Everything written up front, before applying:** country and city, employer's real name, the job,
  monthly pay in the destination money and about how much that is in the worker's money, hours and days
  off, housing and food, who pays travel there and back, contract length, and how to leave early.
- **The signed agreement must match the job page.** If the offer is worse than the job page (lower pay,
  different job, different country), Oneova blocks it and warns the worker.
- **The worker keeps their own passport and phone.** This is said on the job page, in the agreement and
  in the first chat. An employer who asks for them is banned.
- **Extra check on the worker's side:** a plain-words "Before you go" sheet: the real visa type for this
  job, the worker's embassy in that country, the national labour office's help line, and what a fake
  offer looks like. The worker must open it before accepting.
- **After arrival:** the "Going to a job" check-in becomes a weekly "All good?" for the first 3 months,
  with the trusted contact told if there's no answer two weeks in a row. An "I need help" button in the
  job chat goes straight to the trust team, with the embassy contact ready.
- **Track record shown:** how many workers this employer or agency has placed through Oneova, and their
  ratings from those workers. Low ratings or complaints remove them.
- **Pay:** the salary goes through the Oneova Wallet like other positions. For jobs abroad the employer
  **must hold the first month's salary before the worker travels**, and every later month before
  payday. The worker can keep the salary in the destination money or change it to their home money and
  send it to family by mobile money. A missed payday is reported to the trust team at once.
- Admin Settings has a list of destination countries that are allowed, and a stop switch for any one.

### Safety for local in-person jobs
- Worker's exact address is never shown; the job's exact place is shown only after an offer is accepted.
- **"Going to a job"** button: shares the job place and expected end time with a trusted contact, and
  sends a check-in ("All good?") at the end time. No answer → the trusted contact is told.
- Safety tips on the first in-person job (meet in a public place first, tell someone where you are).
- Domestic and care work: hirer must be verified, the worker sees the hirer's record and reviews from
  other workers, and an emergency "I need help" in the job chat reaches the trust team.

### Fair treatment
- Salary range required on positions. Pay below a minimum the admin sets per country and job type is
  blocked ("This pay is below what Oneova allows for this work in Kenya").
- Workers can report a hirer for harassment, unpaid work or unsafe work; these go to the top of the queue.

---

## 7. Money and fees (plain words)

### How a paid job works
1. **Hirer puts money on hold.** For each milestone (or the whole gig) the hirer pays into Oneova with
   mobile money, card, bank or their Oneova balance (the existing pay-in flow, `payCreate` in
   `functions/src/pay/intents.ts`, with a new purpose: work). The money sits **on hold for this contract**,
   not with the worker and not spendable by the hirer. Both see "KES 20,000 held for Milestone 1".
2. **Worker does the work** and submits it.
3. **Hirer approves** (or asks for changes, up to 2 times, or opens a dispute). No answer in 7 days (3
   for local jobs) = approved automatically.
4. **Money is released**: the worker gets their share in their **Oneova balance** at once; Oneova's fee
   goes to Oneova. The worker withdraws to mobile money or bank with the existing withdrawal
   (`payWithdraw`, `functions/src/pay/balancePayouts.ts`, verified payout method from the ID check).
5. **Cancelling**: if the contract is cancelled before work is submitted and both agree, the held money
   goes back to the hirer. If they don't agree, it's a dispute (section 8).

Built the same way as shop orders today (`escrow:{orderId}` in `functions/src/commerce/orderEscrow.ts`):
the money is held in its own ledger account `job:{contractId}:{milestoneId}` in `pay_ledger`, every move
is written once (a double tap can't pay twice), and **the amount always comes from the server**, never
from the app.

### Salaries (full-time and part-time positions)
- **Held before payday.** The employer puts each month's (or each week's) salary on hold in the Wallet at
  least 3 days before payday: from the business balance automatically if they turned that on, otherwise
  with a pay request. On payday it lands in the worker's Wallet, with a payslip (gross, any fee, net).
- **Pay many people at once.** Company accounts see a **Payroll** list: everyone on a salary, amounts,
  next payday, and one "Hold this month's pay" for all of them (approved by a colleague with "Approve
  payments", second approval above the set amount).
- **Not covered in time:** the worker and the employer are told 3 days and 1 day before. A payday missed
  by more than 7 days freezes the employer's new jobs and goes to the trust team.
- **Changes:** pay rises, bonuses and the last salary when someone leaves (with notice pay) are all made
  in the contract room and signed by both.
- Fee: open decision 12. The higher job-earnings withdrawal limits apply to salaries.
- Taking income tax and social contributions off salaries (what an employer must do in some countries)
  is not done by Oneova in this version; the employer stays responsible, and the payslip says so.

### Hourly work
- **Weekly limit and money held first.** An hourly contract has a rate and a most-hours-per-week
  (for example USD 12 an hour, up to 20 hours). Before each week starts, the hirer's money for the full
  weekly limit (USD 240) is put on hold, the same way as a milestone: taken from the hirer's Oneova
  balance if they turned on "pay each week from my balance" (approved once with face or fingerprint),
  otherwise the hirer gets a pay request two days before. If a week isn't covered, the timer stays off
  and the worker is told. The worker never works hours that aren't covered. Hours not worked go back to the hirer, or stay for the next week if the hirer chooses.
- **How hours are counted.** The timer on phone or computer, plus a short note per block. Optional,
  only if both agree in the contract: **work snapshots** from the computer app, a picture of the screen
  every ~10 minutes in random order. The worker sees every snapshot first and can delete one (that block's
  time is then removed). Snapshots are never taken from the phone camera and never from other apps' private
  windows; they are kept 30 days, seen only by the two people (and an admin in a dispute).
- **Hours added by hand** (forgot the timer, offline work for a local helper): allowed, marked "added
  by hand", and the hirer must approve them one by one.
- **Weekly approval.** The week ends Sunday night (in the hirer's time zone). The hirer has **5 days** to
  look at the hours and question any block. Hours not questioned are paid on their own on day 5, from the
  money already held: the worker's 90% to their Oneova balance, Oneova's 10%.
- **Questioned hours** follow the dispute steps in section 8. Only the questioned hours stay on hold; the
  rest is paid on time.
- **Pausing or ending**: the hirer can pause (no new week funded) or end the contract at any time; hours
  already worked are still paid. The worker can end it too.
- Fits the 18+, ID check, test-money and cross-border rules above, unchanged.

### Fees
Decided: applying is free; a worker pays a one-time USD 20, taken from their first paid job; after that
Oneova keeps 10% of every payment and the worker keeps 90%. Hirers pay no fee except a card handling fee (about 3%); all job money goes through the Oneova
Wallet (no pay in person); up to 3 open positions are free to post (see Decided). Every screen that involves money shows, before anyone pays, in one line:
"You pay KES 20,000 · Wanjiru gets KES 18,000 · Oneova fee KES 2,000." No hidden charges.

### Test money stays apart
The current rule stays: countries not in `PAY_LIVE_COUNTRIES` run on test money. **A contract uses one
kind of money only.** If the hirer or the worker is in a test-money country, the whole contract is on
test money and says "Test money" on every screen. Real money and test money never meet.

### Hirers abroad paying workers in Africa (cross-border)
- The hirer pays in their own money by card (the card partners already wired: Flutterwave, Paystack;
  mobile money where the hirer is in Africa). The contract has **one contract currency**, usually US
  dollars for international jobs, chosen when the offer is made.
- The money is held in that currency. When it's released, the worker can keep it in US dollars in their
  Oneova balance, or change it to their own money at the day's rate (`fx_rates/USD`, refreshed every hour
  by `fxRefresh`), shown before they accept: "USD 200 → about KES 25,700 today".
- Withdrawing to mobile money or bank uses the local payout partner as today. The worker always sees what
  will arrive on their phone before confirming.
- Card payments from abroad can be taken back by the card owner's bank for some weeks. To protect workers:
  a card payment from a new hirer is held a little longer before the worker can withdraw it (7 days, the
  same hold creators have now), and Oneova carries the risk of a taken-back payment for approved work,
  then blocks that hirer.
- Paying between two African countries (a hirer in Nigeria, a worker in Kenya) works the same way, with
  the contract currency in either side's money or US dollars.

### Age and checks
- Holding money, getting paid and withdrawing all go through `requireCapability('money')` (18+), the ID
  check, the device approval with face or fingerprint, and the existing limits and fraud checks.
- Earnings statement per month and per year (downloadable) for each worker, for their own tax. Taking tax
  off at source is per country and comes later.

---

## 8. Disputes (when something goes wrong)

1. **Talk first.** "Something's wrong" in the contract opens a short guided sheet: what happened, what
   would fix it (redo, part payment, full refund, full payment). The other side has 3 days to answer.
   Many end here with a **split** both accept (for example 60% to the worker, 40% back to the hirer).
2. **Oneova help.** If they don't agree, the case goes to the trust team: both sides upload proof (the
   chat history, files, photos, the agreement and what was delivered are attached automatically). Ova
   writes a fair summary for the reviewer; **a person decides**, never Ova alone.
3. **Decision within 7 days** in most cases, explained in plain words, with the money released or
   returned as decided. One appeal, looked at by a different admin.
- While a dispute is open the held money stays held. A worker who did the work and was approved
  (or auto-approved) is protected: that money can't be pulled back except for proven fraud.
- Losing many disputes lowers reliability and can freeze an account.

---

## 9. Web portal (oneova.site/work)

Part of the existing site (`documentation_web/`, served on oneova.site), same Oneova sign-in.
- **Public job pages** (`/work/job/:id`): anyone can read a job and share the link; search engines can
  find them, which brings new users. Applying asks to sign in or get the app.
- **Find work and search** on the web, the same filters as the app.
- **Public work profiles** (`/work/:handle`): skills with Skill Proof levels, portfolio, reviews, badges,
  and the "Check this ID" link to the existing Oneova ID check page (`/verify`). Workers can put this link
  on their CV and social pages.
- **Hirer desk** (made for laptops, for companies and international hirers): post jobs, see applicants
  in a table, compare, message (synced with the app's chat), schedule interviews, send offers, hold and
  release payments by card or balance, download agreements and receipts.
- **Worker desk**: proposals with file uploads from a computer (useful for remote work), contracts,
  earnings.
- Same look as the rest of oneova.site: blue first, pink accents, compact rows, light and dark.

---

## 10. Admin tools (oneova.site/admin)

New sections in `documentation_web/src/admin/AdminDashboard.jsx`, next to Feedback, Support tickets and
Docs. Every admin action is a server call that checks the admin role (as `requireAdmin` in
`functions/src/identity/common.ts` does) and writes an audit record (who, what, when, why).
- **Jobs**: the review queue (jobs Ova flagged or from new hirers), with approve / ask for changes /
  remove + reason. Search all jobs, take any job down.
- **Jobs abroad**: its own queue (every job abroad is read by a person), employer and agency licence
  checks with the 6-month re-check date, allowed destination countries with a stop switch per country,
  and the weekly check-ins that got no answer.
- **Reports and safety**: reports on jobs, hirers, workers and chats, sorted by danger; freeze or ban
  accounts; see the account's history.
- **People**: a person's work profile, levels, reviews, contracts, disputes, money held; change a skill
  level with a reason.
- **Skills list and recipes**: add or change skills and groups, each skill's check recipe and marking
  guide, example answers per level, which parts need a licence.
- **Score reviews**: Ova marks that were far apart or close to a level line, cheat flags, and "look again"
  requests, with the recording, transcript and Ova's reasons side by side.
- **Fairness numbers**: pass rates and average scores per skill by country and language, with an alert
  when one group does much worse.
- **Skill checks**: the list of skills; tests per skill (questions, practical tasks, pass marks); review
  Ova's drafted questions; see pass rates and cheating flags; book reviewers for live checks.
- **Proof reviews**: portfolio items, certificates and live-check videos waiting for a decision.
- **Freelance tools**: packages waiting for review, hand-picked shortlist
  requests with a 24-hour timer, Oneova Expert interviews, teams and company accounts.
- **Disputes desk**: each case with both sides' proof and Ova's summary; buttons to release, refund or
  split. Any decision above an amount you set (for example USD 500) needs **a second admin to approve**.
- **Money view**: total held right now, released, refunded, fees earned, per country and per currency;
  test money shown apart.
- **Settings**: fees, auto-approve days, newcomer share, minimum pay per country and job type, allowed
  countries and categories, application limits, scam words list. Changes take effect without an app update
  (`work_settings/config`).
- **Numbers**: jobs posted, filled, time to first applicant, time to hire, disputes, top skills by
  country.

And in the app (decided): admins see one "Admin" row in Me › Settings that opens this site. Nobody
else sees it, and the website checks the admin role again on every action.

---

## 11. What makes it stand out (Oneova's own way)

- **Ova interviews and Skill Scores for every kind of work**: a live AI interview in your own language,
  any time, and a 0–100 score with feedback, from a plumber to a coder, marked by our own AI and checked
  by people.
- **Skill first, proof first**: levels that mean something, and a fair share of every shortlist for
  newcomers.
- **Voice and own language**: set up a profile, apply and post a job by talking, in Swahili, Hausa,
  French, Amharic and more; the other side reads it in theirs.
- **Works for people without a CV**: a tailor, mechanic or farmer proves skill with photos, a short video
  and a live check.
- **Local and world in one place**: the same profile gets a plumbing job 3 km away and a remote
  translation job from abroad.
- **Payment held before work starts**, paid to mobile money, with pay shown up front in the worker's money.
- **Low data**: lists are text first, images load on tap, works on cheap phones.
- **Already in the app people use every day**: reels can be a portfolio, chat is where they already talk,
  and the wallet is already there.

---

## 12. Firestore and Functions (in build order)

Each phase is built, checked (`flutter analyze`, guard test, function tests) and recorded in
`docs/plans/BUILD_LOG.md` before the next one starts. Server functions use test money first. **No deploy
without your OK.**

### New collections (server-written where it matters)
| Collection | Holds | Who writes |
|---|---|---|
| `work_profiles/{uid}` | headline, skills claimed, how I work, open to work, area (rough place, geohash) | owner (checked fields) |
| `work_profiles/{uid}/portfolio/{id}` | portfolio items and which skill each proves | owner |
| `work_profiles/{uid}/focus/{id}` | up to 3 focused profiles (headline, price, skills, portfolio picks) | owner |
| `work_skills/{uid}` | Skill Proof level per skill, job success, badges | server only |
| `work_history/{uid}/items/{id}` | past jobs (Oneova ones server-written; outside ones owner-written) | both, as marked |
| `endorsements/{id}` | who vouches for whom, for which skill | server (via call) |
| `skill_tests/{testId}` | questions, tasks, pass marks (questions never sent all at once) | admins only |
| `skill_attempts/{id}` | one test attempt, answers, mark, flags | server only |
| `skills_catalog/{skillId}` | the skill, its group, its check recipe and marking guide with example answers | admins only |
| `skill_scores/{uid}/skills/{skillId}` | Skill Score 0–100, label, parts, date, shown or private | server only |
| `work_interviews/{id}` | live interviews: times, people, agreed recording/notes, scorecards, Ova summary | server (via call) |
| `ai_interviews/{id}` | Ova interviews: job or skill, transcript, scores with reasons and moments, review asked | server only |
| `recorded_answers/{id}` | recorded answers: questions, answer files, transcripts, scores | server (via call) |
| `proof_reviews/{id}` | portfolio, certificate and live-check reviews | server / admins |
| `jobs/{jobId}` | the job, status (draft, review, open, closed), checks result | server (via call) |
| `jobs/{jobId}/applications/{uid}` | application, voice note link, status | server (via call) |
| `contracts/{id}` | both people, terms, signed approvals, currency, money kind (test or real) | server only |
| `contracts/{id}/milestones/{mid}` | amount, due date, status (held, submitted, approved, released) | server only |
| `contracts/{id}/paydays/{id}` | salaries: amount, payday, held, paid, payslip link | server only |
| `contracts/{id}/weeks/{weekId}` | hourly: weekly limit held, hours approved, questioned, paid | server only |
| `contracts/{id}/time/{blockId}` | hourly: one timer block (start, end, note, by hand or timer) | server (via call) |
| `contracts/{id}/snapshots/{id}` | hourly, only when agreed: snapshot file link, deleted flag; kept 30 days | server (via call) |
| `work_packages/{id}` | ready services: levels, extras, delivery days, reel link | owner (checked fields) |
| `consultations/{id}` | paid calls: time, price, joined times, status | server only |
| `work_teams/{teamId}` | team profile, members, money shares | lead (shares changed via call, members told) |
| `hirer_orgs/{orgId}` | company colleagues, roles, spending limits, saved lists | server (via call) |
| `saved_searches/{uid}/items/{id}` | saved searches and alert settings | owner |
| `work_invoices/{id}` | receipts and earnings slips (PDF link) | server only |
| `work_reviews/{id}` | ratings both ways, hidden until both are in | server only |
| `work_disputes/{id}` | the case, proof, decision, approvals | server only |
| `work_reports/{id}` | reports on jobs, people, chats | server (via call) |
| `work_settings/config` | fees, limits, countries, minimum pay | admins only |

Rules: every collection above added to `firestore.rules` with the same pattern as the pay and KYC
collections (server-only writes for money, levels, reviews and contracts; owner-only reads for private
parts). Storage: `work/{uid}/...` for portfolio (public items readable by signed-in users), certificates
under the existing private `kyc/` style rules.

### Phases

**Phase 1: Work profile (no money).**
App: Me › Work, profile setup with Ova, skills, portfolio (reuse reels), how I work, public Work section
on profiles. Functions: `workProfileSave`, `workProfileFromVoice` (Ova fills the profile),
`workPortfolioAdd`. Admin: People section (read-only).

**Phase 2: Jobs, search and applying (no money).**
App: post a job (with Ova), Find work (For you, Near me, Remote, Saved), job page, quick apply and
proposals, My applications, Hire shortlist, job chats with the job bar. Functions: `workJobCreate` (with
the scam check), `workJobUpdate`, `workJobSearch` and `workMatch` (ranking on the server, meaning search
from `globalSemanticSearch`, geohash for distance), `workApply`, `workApplicationStatus`, `workReport`,
`workAlertsDaily` (scheduled job alerts). Admin: Jobs review queue, Reports. No money moves
in this phase: paid jobs open once the Wallet hold in Phase 4 is built.

**Phase 3: Skills check, Skill Scores and interviews.**
App: the full skills list, skill checks by recipe (quick questions, practical tasks, Ova interview, show on
camera, samples, certificates), Skill Scores with feedback, proof uploads, the Interview room (scheduling,
question list, notes, scorecards, shared space, panel, Ova quiet helper), Ova interviews for jobs and
skills, recorded answers, Compare candidates. Functions: `skillTestStart` (face matched to the ID selfie),
`skillTestAnswer`, `skillTestFinish`, `skillScoreMark` (Ova marks twice against the marking guide;
far-apart or borderline marks go to a person), `skillTaskRun` (runs code and checks files in a closed
sandbox), `skillVisionMark` (open vision model on our own Google Cloud), `aiInterviewStart` (short-lived
Ova Live session for this interview only), `aiInterviewFinish` (scores with reasons and moments),
`interviewSchedule`, `interviewScorecardSave`, `interviewSummary` (only with agreement),
`recordedAnswersSave`, `scoreReviewAsk`, `proofSubmit`, `proofReview` (admin), `workLevelsRecompute`
(scheduled). Admin: Skills list and recipes, Skill checks, Score reviews, Proof reviews, fairness numbers.

**Phase 4: Contracts and held payments (test money first).**
App: offers, plain-words agreement, sign with face or fingerprint, milestones, hold payment, submit, approve,
"Held for work" in Wallet; hourly contracts with the timer (phone and desktop app), weekly hours sheet,
hand-added hours, optional work snapshots, weekly approval. Hourly functions: `workWeekFund` (scheduled
each week: from the balance if the hirer agreed, else a pay request; holds the weekly limit in `job:{contractId}:{weekId}`), `workTimeSync` (timer blocks; server
checks no overlaps, no more than the weekly limit, no future time), `workTimeQuestion`, `workWeekRelease`
(scheduled, day 5), `workSnapshotUpload` / `workSnapshotDelete`. Functions: `workOfferCreate`, `workOfferAccept` (signed via `pay/devices.ts`),
`workMilestoneFund` (new pay-in purpose `work` in `payLogic.ts` / `intents.ts`; on paid: ledger lines into
`job:{contractId}:{milestoneId}`), salaries: `workPayrollFund` (holds the month in
`job:{contractId}:{payday}`), `workPayday` (scheduled release with payslip), `workPayrollReminders`,
`workMilestoneSubmit`, `workMilestoneApprove` (release: worker share to
`user:{uid}`, 10% to platform, plus the one-time USD 20 from the first payment(s), at most half of
each, tracked in `work_skills/{uid}.startFeeLeftMinor`), `workAutoApprove` (scheduled), `workContractCancel`. Cross-border: contract
currency, rate shown from `fx_rates/USD`, card hold for new hirers. **Needs your OK before real money is
switched on**. The higher job-earnings limits (decided above) are built here, in `sendLogic.ts` and
`balancePayouts.ts`.

**Phase 4b: Full freelance tools on top of contracts.**
App: contract room (bonuses, change terms, offer to many), Bring your own client pay link, Work packages
(with package reels and Hire › Services), paid consultations, focused profiles, the hirer's record,
screening questions, saved searches, invite list, receipts and earnings slips.
Functions: `workBonusPay`, `workTermsChange`, `workDirectContractLink`, `workPackageSave`,
`workPackageBuy`, `workConsultBook`, `workConsultSettle` (checks both joined the call),
`workInvoiceMake` (on every release). Admin: packages in the Jobs queue.

**Phase 5: Reviews, endorsements and disputes.**
App: two-way reviews, endorsements, job success, badges, "Something's wrong" flow, safety check-in for
local jobs. Functions: `workReviewSubmit`, `workReviewsReveal` (scheduled), `workEndorse`,
`workDisputeOpen`, `workDisputeRespond`, `workDisputeDecide` (admin, second admin above the set amount),
`workSafetyCheckin`. Admin: Disputes desk, Money view.

**Phase 5b: Teams and company accounts.**
App and web: team profiles, team money shares paid to each member, company colleagues and roles,
second-person approval for big payments, company statements, shared saved lists, hand-picked shortlists
(decision 11), Oneova Expert tier. Functions: `workTeamSave`, `workTeamShares`, `hirerOrgInvite`,
`hirerOrgRole`, `hirerOrgApprove`, `workPickShortlist` (admin), `workExpertReview` (admin).

**Phase 6: Web portal.**
oneova.site/work: public job pages and work profiles, search, hirer desk and worker desk on the same
functions as the app.

**Phase 7: Polish and later pieces.**
Positions and featured jobs pricing, admin Settings and Numbers, SMS alerts,
teen portfolios (16–17, unpaid only), tax statements by country.

---

## 13. How we'll know it works

- A new worker can set up a profile by voice in under 2 minutes.
- A hirer gets at least 5 good applicants on a typical local job within a day.
- Most local jobs are filled within 3 days; most remote projects within 7.
- Under 2% of contracts end in a dispute; most disputes settle at step 1.
- No scam job stays visible for more than a few minutes after the first report.
- Workers are paid within minutes of approval, and withdraw to mobile money the same day.
