# How much of a Steam release can be automated (MAT-T867)

Date: 2026-12-25. Asked for: a Steam twin of PlayPublish, one command per game from a profile (JSON) to a
live store page and an uploaded build.

Method: every Steamworks fact below was read from the public Steamworks documentation on 2026-12-25
(URLs in section 8). Where a fact comes from press or a third party, or could not be checked, it is marked
**unverified**. Nothing was tried against a real Steamworks account: the studio has none yet, so every
statement about how the partner site's forms behave under a driven browser is untested.

## 1. Recommendation

About two thirds of a Steam release can run from one command. Steam has a real upload tool and a real
build API, but **no API at all for the store page**. So SteamPublish is three layers, and the middle one
is the PlayPublish method.

### 1.1 Through steamcmd and the Web API (no browser)

| Step | How | Notes |
| --- | --- | --- |
| Write the app and depot build scripts | Generate `app_build_<appid>.vdf` and `depot_build_<depotid>.vdf` from the profile | Keys: `AppID`, `Desc`, `ContentRoot`, `BuildOutput`, `Preview`, `SetLive`, `Depots`; depot: `FileMapping`, `FileExclusion` |
| Dry run | `"Preview" "1"` | Uploads nothing, writes the file manifest and logs |
| Upload the build | `steamcmd +login <build account> +run_app_build <script> +quit` | Works for the game, the demo and the playtest (each is its own app ID) |
| Put the build on a beta branch | `SetLive` in the script | steamcmd cannot set the `default` branch |
| Put the build on the default branch | Web API `ISteamApps/SetAppBuildLive` with `betakey=public` | Before release: no confirmation. After release: needs a `steamid` and that person approves in the Steam Mobile app |
| Read builds, branches, depots | `ISteamApps/GetAppBuilds`, `GetAppBetas`, `GetAppDepotVersions` | To confirm the upload landed |
| Read wishlists daily | `IPartnerFinancialsService/GetAppWishlistReporting` (app, date; totals, by country, by language) | Needs a Financial API Group key |
| Read sales daily | `IPartnerFinancialsService/GetChangedDatesForPartner`, `GetDetailedSales` | Same key |
| Read reviews | `IUserReviewsService` | For the marketing report |
| Make every image at the right size and check it | Launch-kit generator (section 4) | Size, format, "no text on the hero", transparent logo |
| Check the profile before anything is typed | Local validation | At least 5 screenshots, at least 5 tags, one trailer, every required image, system requirements, release date 2 weeks out |

Build account: a second Steam account that has only "Edit App Metadata" and "Publish App Changes To Steam"
on the studio's apps. Log in once by hand with its Steam Guard code; steamcmd then keeps a token in
`<steamcmd>\config\config.vdf` and later runs log in with the user name alone. Keep that file in the
Vault, restore it before each run and save it back after (it can change on a successful login). Typing
the password again makes a new token and a new code. The other route (a TOTP code from the account's
mobile-authenticator shared secret) is what the `game-ci/steam-deploy` action recommends, but the secret
is shown only once when the authenticator is set up; **unverified** on our account.

### 1.2 Through SteamPublish's own browser, the way PlayPublish does it

The publisher Web API has 33 interfaces and none of them edits a store page, uploads store art, sets a
price, sets a release date or submits for review. All of that is web forms on partner.steamgames.com. A
signed-in WebView2 pane with a `steam-kit.js` (find controls by visible label, trusted input, file upload
without a dialog, a log and a screenshot per step, `--only <step>` to re-run) can carry out:

| Step | Partner-site page | Comes from the profile as |
| --- | --- | --- |
| Create the app from a paid app credit | Steamworks home | name, type |
| Basic info | Edit Store Page > Basic Info | name, developer, publisher, links, genres, player modes, supported features, languages, controller support, support contact |
| Tags | Tag Wizard (published on its own, separate from the page) | ordered list, 5 to 20 |
| Descriptions | Description tab | short description (plain text, "a few hundred characters"), About This Game (formatted; images under 5 MB each, 15 MB in all), per language |
| System requirements | Basic Info | minimum per platform, recommended optional |
| Store and library images | Graphical Assets tab | launch kit files |
| Screenshots | Screenshots tab | at least 5, 1920x1080 or larger, at least 4 marked suitable for all ages; language suffix for localised ones (`foo_japanese.jpg`) |
| Trailers | Trailers tab | file, category, order; wait for conversion |
| Content survey | General, Mature, Generative AI sections | answers plus an `otherwise` default, as PlayPublish does for IARC |
| Release date | App landing page | exact date plus one of five display formats |
| Price | Store packages, pricing & release dates | USD price, accept the suggested regional prices |
| Depots, launch options, install folder, redistributables | Edit Steamworks Settings | from the profile; then Publish |
| Achievements | Stats & Achievements > Bulk Import/Export | CSV of definitions, CSV of names per language, icons named `<API_NAME>_ACHIEVED.png` / `_UNACHIEVED.png` |
| Demo and playtest apps | "All associated packages, DLC, demos and tools" > Add Demo | their own checklists and builds |
| Publish the store page, mark "ready for review" | Publish tab, landing-page checklist | pause first, see 1.3 |
| Register for a Next Fest or a themed fest | Event registration page | pause first |

Two cautions. First, Valve's pages say nothing for or against driving the partner site with a script;
whether the Steam Distribution Agreement restricts it is **unverified**, because the agreement is only
readable after sign-up. Read it then. The tool should type at human pace, one account, one page at a
time, as PlayPublish does. Second, the partner site changes without notice, so every step needs the
`inspect` dump and resumable runs PlayPublish already has.

### 1.3 Stays with the owner

| Step | Why |
| --- | --- |
| Join Steamworks: sign the NDA and Distribution Agreement, give the legal name, bank account and tax form (W-9 for a US person), pass identity checks | Legal identity; the name must match the bank and tax papers. Same rule as PlayPublish's "payments profile" |
| Pay the $100 app fee per game | A payment on the owner's card; only an admin can; the credit sticks to the account that paid |
| Sign in to the partner site and approve Steam Guard | Never bypassed |
| Approve in the Steam Mobile app each time a build goes live on the default branch of a released game | Valve requires a person's phone |
| Play the game through Steam for 5 minutes before submitting the build | It is a checklist item; reviewers also do it on a clean machine |
| Truthful answers to the content survey and the AI disclosure | The tool types them, the owner signs them off once per game in the profile |
| Press "Mark as ready for review", "Post as Coming Soon" and "Release App" | External and hard to undo. The tool gets to the button, shows a summary and waits (`steampublish continue`) |
| Reply to reviewer feedback | Free-text exchange with Valve |
| Choose price, release date and discount | Business decisions; the release date locks 2 weeks before it |
| Record the trailer footage, approve the key art | The kit resizes and checks; it does not decide what the game looks like |
| Ask for a Steam Deck review, answer its result | Request link is not open to all partners yet |

### 1.4 The command

`steampublish new <game>` starts a profile and lists what is missing. `steampublish kit <game>` makes and
checks every image. `steampublish plan <game>` writes the submission script. `steampublish run <game>`
carries it out to the first pause. `steampublish build <game> [--branch beta]` uploads through steamcmd.
`steampublish report <game>` pulls wishlists, sales and reviews. This mirrors PlayPublish's new / plan /
run / continue, so the two can share the profile shape, the planner and the kit.

## 2. Timeline of a first release, with its waits

| Day | Step | Wait | Who |
| --- | --- | --- | --- |
| 0 | Join Steamworks, sign papers, pay $100, enter bank and tax, identity check | Valve says 15 to 30 days for the checks; tax details cannot be changed meanwhile | Owner |
| 0 | The first-titles clock starts when the fee is paid | **21 days** between paying the fee and releasing (see note) | — |
| ~15 to 30 | App ID in hand: kit, store page, tags, survey, price, trailer, depots | Price check by Valve: 1 to 2 business days | Tool |
| +0 | Mark store page ready for review | 3 to 5 business days typical; Valve says submit 7 business days ahead | Owner presses |
| +5 | Post as Coming Soon; wishlists open; Community Hub goes live | **At least 14 days** as Coming Soon before release | Owner presses |
| any | Upload builds to a beta branch, then default | none | Tool |
| before release | Play 5 minutes through Steam, mark build ready for review | Onboarding page says 1 to 5 days; the release page gives no fixed time | Owner + tool |
| release − 14 | Release date can no longer be changed | — | — |
| release | Press Release App: package published, launch discount starts, wishlist emails go out | — | Owner |
| release + 30 | First price change or new discount allowed | 30 days | — |

Shortest honest path: about 5 to 7 weeks from sign-up to release, set by the identity and tax checks and
then review plus the 14 days of Coming Soon. That path launches with almost no wishlists, so it suits the
PlayPublish-style demo game used to prove the pipeline, not a real launch. For a real game the page
should be up months ahead and go through one Next Fest.

Note on 21 versus 30 days: the Steam Direct page and the onboarding page both read "A 21-day waiting
period between when you paid the app fee and when you can release your game" on 2026-12-25. Older guides,
and the brief for this research, say 30 days. Treat 21 as current and 30 as the safe planning number; the
30 days Valve still mentions is the upper bound of the tax and identity check.

Second and later games skip the sign-up: pay $100, get the app ID at once. Whether the 21-day wait still
applies depends on what Valve counts as "your first few titles"; the number of titles is not published
(**unverified**).

## 3. The marketing funnel on Steam

- **Wishlists.** Open the moment the page is Coming Soon. At release every wishlister gets an email or a
  push. Later discounts notify them only at 20% or more, on the cheapest package, for longer than 8 hours.
  Each app has a 2-week cooldown between emails. Numbers update daily and can be read by API (1.1).
- **Demo.** A separate app ID tied to the game, free to make, with its own build and review. It can sit as
  a button on the game's page or have its own page. Once, within 14 days of going playable, the owner can
  notify all wishlisters and followers. After the demo is released, the base game's page must be published
  again for the Download Demo button to show. No in-app purchases in a demo.
- **Playtest.** Free, a child app ID, shown as a section on the game's page. Sign-up is limited (the tool
  could grant batches), open, or by friend invite. Simplified review (capsules and icons only). Cannot be
  charged for. Does not touch wishlists or reviews.
- **Next Fest.** A week of demos, three times a year (February, June, October), one entry per game, ever.
  The game must be unreleased with a public page and a public demo. **The February 2027 edition
  (Feb 22 to Mar 1) is cancelled**: Valve announced it on 2026-11-30, citing review backlogs (press
  reports; the Steamworks events page shows it as cancelled). The next is **June 14 to 21, 2027**. Counting
  back: demo sent for build review by 3 weeks before (May 24, 2027), or by 5 weeks before (May 10) to be
  playable in the press preview that starts 11 days before. Registration closing date is not on the page
  yet (**unverified**). No fee is mentioned.
- **Themed fests and seasonal sales.** Registration is a web form per event. 2027 dates listed today:
  Spring Sale Mar 18 to 25, Summer Sale Jun 24 to Jul 8, plus about a dozen themed fests from January to
  June (Couch Co-Op Feb 8 to 15, Rhythm Mar 8 to 15, Racing Apr 12 to 19, Real-Time Strategy May 10 to 17
  and others). The tool can read this page and tell the owner which fests fit a game's tags.
- **Events and announcements.** Posts on the game's hub need the two event images in section 4. Posting
  them is a web form (browser layer).

## 4. Every asset, with its size (the launch kit)

All sizes are pixels, width x height, as Steamworks lists them today. Valve's templates are linked from
the Store Graphical Assets page.

### 4.1 Store page (all required unless noted)

| Asset | Size | Format | Rules |
| --- | --- | --- | --- |
| Header capsule | 920 x 430 | PNG or JPG (format not stated; **unverified**) | Art plus the game's logo; no other text |
| Small capsule | 462 x 174 | same | Logo nearly fills it; Steam shrinks it to 184 x 69 and 120 x 45 |
| Main capsule | 1232 x 706 | same | Art plus logo; front-page carousel |
| Vertical capsule | 748 x 896 | same | Art plus logo; seasonal sale pages |
| Screenshots, at least 5 | 1920 x 1080 or larger, 16:9 | JPG or PNG | Gameplay only: no concept art, awards or marketing copy; at least 4 marked suitable for all ages |
| Page background (optional) | 1438 x 810 | same | Ambient; if absent Steam makes one from the last screenshot |
| Bundle header (only for bundles) | 707 x 232 | same | Logo legible |
| Images inside About This Game (optional) | free | under 5 MB each, 15 MB in all | No links, no fake Steam buttons, no ads for other games |

### 4.2 Library (all required)

| Asset | Size | Format | Rules |
| --- | --- | --- | --- |
| Library capsule | 600 x 900 | PNG or JPG | Key art plus logo, nothing else |
| Library header | 920 x 430 | PNG or JPG | Like the header capsule (which is used if this is absent) |
| Library hero | 3840 x 1240 | PNG | **No text or logo at all**; keep the subject inside the centred 860 x 380 safe area |
| Library logo | 1280 wide and/or 720 tall | PNG, transparent background | Logo only; placed bottom-left, top-centre, centre or bottom-centre |

### 4.3 Icons (required)

| Asset | Size | Format | Notes |
| --- | --- | --- | --- |
| Shortcut icon | 256 x 256 (or 512 x 512) | ICO or PNG | Steam makes the ICO from a PNG |
| App icon | 184 x 184 | JPG | Library list, chat, notifications; transparency turns black |
| Mac icon (only with a macOS build) | not stated | ICNS | — |

### 4.4 Trailer (at least one required; one marked gameplay)

| Item | Value |
| --- | --- |
| Resolution | up to 1920 x 1080, 16:9 (1280 x 720 also fine) |
| Container, codecs | MP4, MOV or WMV; H.264 video, AAC audio at 44.1 or 48 kHz |
| Frame rate, bitrate | 30 or 60 fps; 5,000 kbps or more (Valve's preset: 20 Mbps video, 192 kbps audio) |
| Custom poster (optional) | 1920 x 1080 JPG or PNG, a frame from the video, no text |
| Made by Steam | 600 x 380 poster, 232 x 130 thumbnail, a 6-second micro-trailer from the first trailer |
| Rules | First trailer mostly gameplay; the game cannot be released while a trailer is converting |

### 4.5 Others

| Asset | Size | Format | When |
| --- | --- | --- | --- |
| Achievement icon, earned and unearned | 256 x 256 (64 x 64 minimum), square | PNG or JPG | One pair per achievement; up to 100 achievements until the app is vetted |
| Event cover | 800 x 450 | PNG or JPG | Every announcement or event |
| Event header (optional) | 1920 x 622 | PNG or JPG | Top of the event page |
| Artwork override capsules | same four sizes as 4.1 | same | Only these may carry text such as "Update out now"; at most 14 days; text localised |

Rules for every capsule (in force since 2022-09-01): only the game's art, name and official subtitle. No
review scores, award logos, discount text, calls to action or other products. Art must be PG-13. Breaking
this limits the game's visibility and bars it from sales and events.

The kit generator therefore takes four inputs per game (key art with room to crop, a transparent logo,
5 or more 1920 x 1080 captures, a trailer master) and makes 10 store-and-library images, 2 icons, the
event pair and the achievement pairs, then checks sizes, transparency and that the hero carries no text.

## 5. Other checks the tool can prepare but not decide

- **Content survey.** Three parts, all required before review: general content (makes regional age
  ratings), mature content (everything in the uploaded build must be declared, reachable or not), and
  generative AI. Some answers cannot be changed after approval without Steam Support.
- **AI disclosure.** Since Valve reworded the form in January 2026 (press reports), it covers AI-made
  content the player sees or hears, shipped with the game or shown in its marketing: art, sound, story,
  localisation. Tools used only to work faster, such as code assistants, are out of scope. Pre-generated
  content needs a description of how it was used. Content generated while the game runs also needs a
  description of the guardrails against illegal output. The disclosure is shown on the store page (press
  reports; the Steamworks page read today does not say). For this studio, whose art comes in part from
  Midjourney, the answer is yes with a description, and the same text can live in the developer profile.
- **Steam Deck and Steam Machine.** Ratings are Verified, Playable, Unsupported, Unknown. Verified needs
  full controller support with the right glyphs, on-screen text entry, text readable at 1280 x 800,
  30 fps at the default settings, no launcher that needs a mouse. Valve picks games to review itself;
  a "Steam Hardware Compatibility Review" request link exists under Technical Tools but is not open to
  every partner yet. The game must have passed build review first; results come in about a week. Not
  automatable; the tool can only run the checklist against the game's settings. The separate Steam Frame
  review page could not be read (**unverified**).
- **Pricing.** Propose a USD price, accept or edit Steam's suggestions for the other 36 currencies, Valve
  checks it in 1 to 2 business days, then it must be published. A launch discount is set before release.
  No price change or new discount for 30 days after release. Minimum about $0.99.
- **Review.** Reviewers install on a clean machine and check that the build matches the page: features,
  languages, achievements, cloud saves, controller claims. The validation step in 1.1 should compare the
  profile's claims against the build for the same reason.

## 6. Costs

| Item | Cost | Notes |
| --- | --- | --- |
| Steam Direct app fee | $100 per game, plus VAT/GST where it applies | Not refundable; paid back in the payout after the game passes $1,000 adjusted gross revenue. Steam Wallet funds cannot pay it |
| Demo, playtest, Next Fest, themed fests | $0 | No fee stated on any of their pages |
| Steamworks SDK, steamcmd, Web API keys | $0 | — |
| Valve's share of sales | 30% up to $10 million | Standard figure, not re-read today (**unverified**) |
| Second Steam account for builds | $0 | Needs its own email and Steam Guard |
| itch.io | $0 to list; the seller picks itch's share (default 10%) | Share figure not re-read today (**unverified**) |
| Epic Games Store | $100 per game, recoupable; Epic takes 0% of the first $1 million per game per year, then 12% | From Epic's own pages via search; the distribution page itself returned 403 to the fetch |

## 7. Secondary stores, briefly

- **itch.io.** The closest to fully automatic. `butler push <folder> <user>/<game>:<channel>` uploads only
  what changed; the channel name sets the platform (`windows`, `linux`, `mac`); `--userversion 1.2.0` sets
  the version. In CI, set `BUTLER_API_KEY` (from itch's API keys page) and no login is needed. No review,
  no waiting period, no fee. The game page itself (text, images, price) is a web form made once by hand or
  by the browser layer; whether butler can create a page was not stated on the pages read (**unverified**,
  believed no).
- **Epic Games Store.** Self-publishing through the Developer Portal: $100 per game, a store page and a
  build both reviewed by Epic, builds uploaded with the BuildPatchTool command-line tool using a client ID
  and secret (the tool's page did not load today, so its details are **unverified**). It needs Epic
  account sign-in support or an exemption, and achievements if the game has them elsewhere (**unverified**,
  from memory). Worth a twin only after Steam works.

Order of work: Steam first (the audience), itch.io second (a day's work: one `butler` call in the same
build command), Epic last.

## 8. Sources

Steamworks documentation, read 2026-12-25:

- Steam Direct: https://partner.steamgames.com/steamdirect
- Onboarding: https://partner.steamgames.com/doc/gettingstarted/onboarding
- App fee: https://partner.steamgames.com/doc/gettingstarted/appfee
- Content survey: https://partner.steamgames.com/doc/gettingstarted/contentsurvey
- Review process: https://partner.steamgames.com/doc/store/review_process
- Release process: https://partner.steamgames.com/doc/store/releasing
- Coming Soon: https://partner.steamgames.com/doc/store/coming_soon
- Release dates: https://partner.steamgames.com/doc/store/release_dates
- Store page: https://partner.steamgames.com/doc/store/page
- Written description: https://partner.steamgames.com/doc/store/page/description
- Tags: https://partner.steamgames.com/doc/store/tags
- Localisation: https://partner.steamgames.com/doc/store/localization
- Pricing: https://partner.steamgames.com/doc/store/pricing
- Trailers: https://partner.steamgames.com/doc/store/trailer
- Graphical assets overview: https://partner.steamgames.com/doc/store/assets
- Store graphical assets: https://partner.steamgames.com/doc/store/assets/standard
- Library assets: https://partner.steamgames.com/doc/store/assets/libraryassets
- Community and client icons: https://partner.steamgames.com/doc/store/assets/community
- Event assets: https://partner.steamgames.com/doc/store/assets/eventassets
- Graphical asset rules: https://partner.steamgames.com/doc/store/assets/rules
- Demos: https://partner.steamgames.com/doc/store/application/demos
- Branches: https://partner.steamgames.com/doc/store/application/branches
- Playtest: https://partner.steamgames.com/doc/features/playtest
- Achievements: https://partner.steamgames.com/doc/features/achievements/ach_guide
- Uploading to Steam (steamcmd, SteamPipe): https://partner.steamgames.com/doc/sdk/uploading
- Web API overview: https://partner.steamgames.com/doc/webapi
- Web API keys: https://partner.steamgames.com/doc/webapi_overview/auth
- ISteamApps: https://partner.steamgames.com/doc/webapi/ISteamApps
- IPartnerFinancialsService: https://partner.steamgames.com/doc/webapi/IPartnerFinancialsService
- Wishlists: https://partner.steamgames.com/doc/marketing/wishlist
- Upcoming events: https://partner.steamgames.com/doc/marketing/upcoming_events
- Next Fest: https://partner.steamgames.com/doc/marketing/upcoming_events/nextfest
- Steam Deck and Machine compatibility: https://partner.steamgames.com/doc/steamdeck/compat

Other:

- game-ci/steam-deploy (steamcmd in CI, TOTP or config.vdf): https://github.com/game-ci/steam-deploy
- Next Fest February 2027 cancelled (press): https://shacknews.com/article/151510/steam-next-fest-feb-2027-canceled
  and https://www.invenglobal.com/articles/29291/valve-cancels-february-2027-steam-next-fest
- AI disclosure reworded, January 2026 (press):
  https://www.pcgamer.com/software/ai/steam-updates-ai-disclosure-form-to-specify-that-its-focused-on-ai-generated-content-that-is-consumed-by-players-not-efficiency-tools-used-behind-the-scenes/
  and https://www.videogameschronicle.com/news/valve-has-significantly-rewritten-steams-rules-for-how-developers-much-disclose-ai-use
- butler push: https://itch.io/docs/butler/pushing.html
- butler login and `BUTLER_API_KEY`: https://itch.io/docs/butler/login.html
- Epic revenue share: https://store.epicgames.com/en-US/news/epic-games-store-updates-revenue-share-keep-100-of-the-first-1m-per-product-per-year
- Epic distribution (403 to the fetch, read through search only): https://store.epicgames.com/en-US/distribution

## 9. Unverified, in one list

1. Anything about how the partner site behaves under a driven browser: no account exists to try it on.
2. Whether the Steam Distribution Agreement restricts scripted use of the partner site.
3. The fee-to-release wait: 21 days on Valve's pages today, 30 in older sources; and how many titles count
   as "first few".
4. Accepted file formats for capsules (the pages show `.png` and `.jpg` examples only) and the exact
   character limit of the short description.
5. TOTP login for the build account from a shared secret.
6. Registration deadline for Next Fest June 2027.
7. Whether the AI disclosure is shown on the store page (press says yes).
8. Steam Frame review, Valve's 30% share, itch.io's share, Epic's BuildPatchTool and Epic's requirements.
