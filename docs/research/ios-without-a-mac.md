# iPhone and iPad apps without a Mac (MAT-T866)

Researched 2026-12-25 from vendor pricing pages and Apple, Unity, GitHub, Codemagic, Expo, Kotlin, Rork and Grok docs.
No account was opened and no build was run. Prices are US dollars before tax unless marked. Anything marked
**(unverified)** could not be confirmed on a primary page this session. Build lengths are estimates, not measurements.

## 1. Recommendation

**The short answer:** yes, the whole path (build, sign, upload, TestFlight, store release) works from Windows 11
with no Mac. The compile step always runs on a Mac, because Apple only accepts iOS apps built with Xcode 26 or later
and Xcode only runs on macOS. So "no Mac" really means "a Mac rented by the minute from a build service". Signing and
upload run on that same rented Mac, driven by an App Store Connect API key, so nobody has to click through Xcode.

One route per product kind:

| Product kind | Route | Why |
|---|---|---|
| **Unity games** (Convergence, retro-style games) | **Unity Build Automation**, Mac "Standard" builder, with a post-build script that uploads the `.ipa` to TestFlight | It is the only route where Unity itself keeps the Unity + Xcode images current. It works on every Unity plan, Personal included (the free minutes are the same in every plan column). 100 free Mac minutes a month, then $0.07 a minute. Codemagic is ruled out for Unity: its guide requires a Unity Plus or Pro licence. Fallback if costs grow: GameCI on GitHub Actions (cheaper, more setup). |
| **Kotlin apps** (TrekUI) | **Kotlin Multiplatform + Compose Multiplatform, built on Codemagic** | Kotlin can reach iOS, but Kotlin's own docs say a macOS machine with Xcode is needed to build. Codemagic gives 250 free Mac M2 minutes a month, creates the signing certificate and profiles itself from an API key (no Mac, no Keychain), and uploads to TestFlight from one YAML file. The port is the real cost: see 2.3. |
| **Web apps and games** (HTML/JS) | **Capacitor wrapper, built on Codemagic** (same account and YAML style as Kotlin) | One vendor for both non-Unity kinds. A Capacitor build is short, so it fits in the free minutes. Use Expo EAS instead only for an app written in React Native / Expo from the start. |

**Expected cost** at 3 to 6 iOS builds a week (13 to 26 a month): **about $0 to $50 a month** for build services,
plus **$99 a year** for the Apple Developer Program. Details in section 3.

**What "Grok Bot" most likely is:** **Grok Build**, which on 2026-12-17 added cloud Mac virtual machines (beta) so its
coding agents can build an iOS app in Xcode and run it in the iOS Simulator. It is real and one week old. It is a
coding agent with a cloud Mac, not a store pipeline: its docs say nothing about code signing, TestFlight or App Store
upload. See 2.9. No product named "Grok Bot" was found.

**The one piece of Apple hardware worth buying:** a used iPhone (and later an iPad) for testing through TestFlight.
Nothing on Windows can run an iOS app, and Apple's reviewers will find what an untested build hides.

## 2. The options

### 2.1 Unity Build Automation (recommended for Unity)

- Unity's hosted build service. Builds iOS on Mac builders from the repo, no local Mac.
- **Price** (unity.com pricing page): free each month, on every plan: 200 Windows minutes, 100 Linux minutes,
  **100 Mac minutes (Standard)**. After that Mac is **$0.07/min Standard, $0.12 Premium, $0.20 Ultra**. Two builds at
  once are included; more are $10 a month each. Unity's forum post "Unity DevOps updates in 2026" dates these terms
  from 2026-03-01.
- Whether the 100 Mac minutes renew every month: the pricing table lists them as included compute and a forum reply is
  reported to say monthly. **(unverified from an official page.)**
- If the free allowance runs out with no payment method, DevOps locks the project to read-only. A budget cap in
  dollars can be set in the dashboard.
- **Signing:** upload a `.p12` certificate file, its password, and a `.mobileprovision` profile. Unity's doc makes
  the `.p12` with Keychain Access on a Mac. The same file can be made on Windows with OpenSSL (create a key and a CSR,
  upload the CSR at developer.apple.com, download the `.cer`, combine into a `.p12`). This is a standard technique
  but is **not in Unity's docs (unverified in this session)**.
- **Upload:** Build Automation has no built-in App Store upload. Unity's support article (updated 2026-11-27) gives
  a post-build shell script that runs `xcrun altool` with an App Store Connect API key held in three environment
  variables (`ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_BASE64`). fastlane is reported to be preinstalled too.
- Known weakness: Unity's status page shows Mac builder outages in 2026 (one in the EU closed 2026-05-25).

### 2.2 GitHub Actions with GameCI (fallback for Unity; also fine for Kotlin and web)

- **Price** (docs.github.com): standard macOS runner **$0.062/min**, Linux 2-core $0.006/min, Windows $0.010/min.
  Larger Macs: 12-core $0.077, M2 Pro 5-core $0.102. Each job rounds up to a whole minute.
- Included each month for private repos: **$12 of compute on Free, $18 on Pro and Team** (the docs now state a dollar
  amount, not minutes). At the Mac rate that is about 190 or 290 Mac minutes. Standard runners are free in public repos.
- **GameCI flow:** the Unity step runs on a cheap Linux runner and writes an Xcode project; a macOS runner then
  archives, signs and uploads with fastlane. Only the short second step pays the Mac rate.
- GameCI supports a Unity Personal licence (the `.ulf` file from Unity Hub on Windows goes in a GitHub secret).
- Signing uses fastlane `match` (certificates kept encrypted in a private git repo) and an App Store Connect API key.
  GameCI ships a workflow that generates the certificates on a macOS runner, so no local Mac is needed. Its docs still
  say a Mac "is recommended for debugging" the workflow.
- More moving parts than 2.1: two jobs, a Gemfile, a Fastfile, a match repo, about seven secrets.

### 2.3 Kotlin Multiplatform and Compose Multiplatform (the Kotlin answer)

- Yes, Kotlin can reach iOS. Compose Multiplatform for iOS has been stable since version 1.8.0 (May 2025).
- Kotlin's quickstart is plain about it: "You need a macOS machine with Xcode installed to build iOS apps." On
  Windows the shared code compiles for Android and desktop only. The iOS half is built by a cloud Mac.
- What it means for TrekUI: the Android code does not simply recompile. Anything that uses Android-only APIs
  (Views, Android services, Play libraries, minSdk-23 work-arounds) has to move behind shared interfaces, and the UI
  has to be Compose. That is a porting project, to be sized before committing.
- With no simulator on Windows, each iOS check is a cloud build plus a TestFlight install (10 to 30 minutes a round),
  or a session on a rented Mac (2.8) or a Grok Build Mac agent (2.9).

### 2.4 Codemagic (recommended for Kotlin and web)

- **Price** (codemagic.io/pricing and docs): personal accounts get **250 free Mac mini M2 minutes a month**
  (reset on the 1st; not on Team accounts). Then **$0.095/min M2, $0.114/min M4**, Linux and Windows $0.045/min.
  Unlimited plan: $3,990 a year (M2, 3 builds at once). Some third-party pages still say 500 free minutes; both
  Codemagic pages say 250.
- With an App Store Connect API key it **generates the distribution certificate and fetches profiles itself**, and
  `submit_to_testflight: true` uploads the build. Nothing has to be made on a Mac.
- Supports Kotlin Multiplatform, Capacitor/Ionic, Flutter, React Native and native projects.
- **Unity:** its Unity guide requires a Unity Plus or Pro licence with a serial number. Not suitable on Personal.

### 2.5 Expo EAS Build and Submit

- **Price** (expo.dev/pricing): **Free: up to 15 iOS and 15 Android builds a month**, low-priority queue, 45-minute
  limit. **Starter: $19 a month** with $45 of build credit, then **$2 per iOS build** (medium) or $4 (large),
  high-priority queue, 2-hour limit. Production: $199 a month with $225 credit. Submit is included on every plan
  and runs from Windows.
- Best signing experience of all: `eas build` creates and stores the certificate and profiles after one sign-in.
- Made for Expo / React Native. Expo's docs say it works for "any native project", but nothing was found on
  Capacitor or Kotlin projects on it. **(unverified for those.)** Choose it for apps written in Expo from day one.

### 2.6 Capacitor (the web wrapper)

- Wraps an HTML/JS app in a native iOS shell (a web view). The output is an ordinary Xcode project, so any Mac
  build service can build it: Codemagic, GitHub Actions, or a Capacitor-only service.
- Capacitor-only services: Capawesome Cloud ("from $9/month", flat, from a marketing page) and Capgo (from $12 a
  month with 60 build minutes, $0.08/min after, iOS at 2x). **(Both unverified on a pricing table.)** Ionic Appflow
  still advertises iOS builds without a Mac; its price and future were not confirmed.
- Risk to know: Apple rejects apps that are only a website in a wrapper (App Review guideline 4.2, minimum
  functionality). A game or a real app passes; a brochure site does not. **(From memory, not re-read this session.)**

### 2.7 Xcode Cloud

- **Price** (Apple): **25 compute hours a month are included in the $99 membership**. More: 100 h $49.99, 250 h
  $99.99, 1,000 h $399.99 a month.
- Apple's page says "Get started by configuring a workflow in Xcode" and lists Xcode 15 or later as a requirement.
  Whether the first workflow can be made on the web in App Store Connect with no Mac at all could not be confirmed.
  **(unverified.)**
- No Unity support of its own: it builds an Xcode project that already sits in the repo. Not recommended as the main
  route. Worth a second look only after a workflow has been set up once from a rented Mac.

### 2.8 Rented cloud Macs (remote desktop to a real Mac)

| Service | Price | Notes |
|---|---|---|
| Scaleway Mac mini M4 | €0.22/hour (16 GB), €0.29 (32 GB), about €149/month | 24-hour minimum, so about €5.30 per session. From Scaleway pages via search; the pricing page refused a direct fetch. |
| AWS EC2 Mac | mac2.metal (M1) about $0.65/hour, mac-m4.metal about $1.23/hour | Dedicated Host with a **24-hour minimum** (confirmed on AWS), so about $16 or $30 per use. Hourly rates are from third-party price tables **(unverified on AWS)**. New accounts start with a quota of zero. |
| MacinCloud | about $1/hour or $4/day pay-as-you-go; managed about $25 to $29/month; dedicated $49 to $125/month | Third-party figures that disagree with each other **(unverified)**. Managed plans have no admin rights. |

Use one of these for a day when something needs Xcode's own windows: a crash that only shows in the Simulator, a
first Xcode Cloud workflow, a signing puzzle. Not as the daily pipeline: a per-minute build service is cheaper and
needs no upkeep.

### 2.9 "Grok Bot": Grok Build, and Rork

- **Grok Build** (grok.com; page footer names SpaceX Super Intelligence LLC; support address is at x.ai). On
  2026-12-17 its Cloud Agents gained **macOS virtual machines in beta**: Apple silicon, macOS 26, Xcode 27.2 (26.6
  and 16.4 selectable), iOS Simulator. An agent can compile the app, run it in the Simulator, attach screenshots
  and video to a pull request, and hand over the remote desktop. "Simulator runs need no Apple account or signing."
  - Price: included at no extra cost during the beta on any plan with Cloud Agents; "behavior, pricing, and limits
    may change". No later price is published.
  - Limits: a machine lives at most 7 days; scripts cannot download Xcode; GitHub, Bitbucket Cloud or its own git
    host only.
  - **Not covered anywhere in its docs: code signing, TestFlight, App Store upload, Unity.** One news report says
    plainly that it does not get around Apple's signing and distribution rules.
  - Fit for this studio: a useful way to *see* a Kotlin or web app run on an iPhone simulator from Windows. Not a
    replacement for the build-and-submit routes above.
  - Earlier, in August 2026, Grok also gained a "Build" feature that makes apps and sites from a prompt on SuperGrok
    and X Premium plans. That is an app generator, not a compiler for existing projects.
- **Rork** (rork.com). An AI app builder: describe an app, it writes it. Paid plans **$20, $50 and $200 a month**
  (credits). It now writes native Swift for iOS ("Rork Max") and Kotlin for Android; older reviews describe Expo and
  EAS underneath. Its FAQ: "Rork builds on its own machines, so no Mac, Xcode, or extra build account is needed";
  only an Apple Developer account. It suits new small apps made inside Rork. It does not build an existing Unity,
  Kotlin or Capacitor project.
- **Honest verdict:** nothing is called "Grok Bot". Given the date, the owner most likely heard about Grok Build's
  Mac agents. If the story was older than mid-December 2026, it was more likely Rork or Expo EAS.

### 2.10 Uploading and signing without Xcode's windows

- **App Store Connect API key** (a `.p8` file plus a key ID and issuer ID) replaces the Apple ID password and the
  2FA prompt for every automated step. Make it once in App Store Connect on the web.
- **fastlane** (`match`, `build_app`, `pilot`/`upload_to_testflight`) runs on the cloud Mac and takes that key.
- Apple's upload page lists Xcode, Xcode Cloud, `altool`, Transporter and the **App Store Connect API**
  ("You can upload your app binary with the App Store Connect API", `POST /v1/buildUploads`). Apple's page calls
  Transporter a macOS app; a Transporter guide lists Windows 11 and Linux versions, and forum posts report trouble
  with them. In practice the upload runs on the same cloud Mac that built the app, so this rarely matters.
- Apple's table: iOS apps must be **built with Xcode 26 or later**. Hosted services keep up with this each spring.

## 3. Cost table (per month)

Assumptions: 13 to 26 iOS builds a month (3 to 6 a week). Build length is an estimate: Unity 30 Mac minutes on
Unity's builder; on GitHub, 20 Linux minutes plus 15 Mac minutes; Kotlin Multiplatform 15 Mac minutes; Capacitor
8 Mac minutes. Real numbers will differ; the first week of builds will show by how much.

| Route | Sum | 13 builds | 26 builds |
|---|---|---|---|
| Unity Build Automation (Unity) | (minutes - 100 free) x $0.07 | **$20** | **$48** |
| GitHub Actions + GameCI (Unity), private repo on Free | ($1.05 a build) - $12 included | **$2** | **$15** |
| GitHub Actions + GameCI (Unity), public repo | free | $0 | $0 |
| Codemagic (Kotlin, 15 min) | (minutes - 250 free) x $0.095 | **$0** | **$13** |
| Codemagic (Capacitor web, 8 min) | same | **$0** | **$0** |
| Expo EAS Free (Expo apps) | 15 iOS builds free | $0 | not enough |
| Expo EAS Starter (Expo apps) | $19 + $2 a build beyond the $45 credit | $19 | $26 |
| Xcode Cloud | 25 hours included | $0 | $0 |
| Scaleway Mac mini M4, always on | about €149 | €149 | €149 |
| Rork | plan price | $20 to $200 | $20 to $200 |

Fixed costs on top:

| Item | Cost |
|---|---|
| Apple Developer Program | $99 a year ($8.25 a month) |
| D-U-N-S number (only when enrolling as the LLC) | free, up to 5 business days |
| A used iPhone and iPad for testing | one-off, a few hundred dollars |

A realistic mixed month (some Unity, some Kotlin or web builds, 13 to 26 in all) lands between **$0 and about $50**.

## 4. The owner's own steps

These need a person. No service does them for you.

1. **Apple Account with two-factor authentication on.** Apple requires 2FA for enrolment. A phone number that
   receives codes is needed; whether that works with no Apple device at all was not confirmed **(unverified)**.
2. **Enrol in the Apple Developer Program, $99 a year,** at developer.apple.com/programs/enroll (a web flow exists).
   - As an individual: legal name, address, phone. The legal name becomes the seller name on the store.
   - As the LLC: a **D-U-N-S number** for the legal entity (free from Dun & Bradstreet; allow up to 5 business days,
     then 2 more for Apple to see it), an email on the company's domain, a real public website on that domain, and
     authority to sign for the company. The company name becomes the seller name. Apple's forum has reports of
     organisation enrolments taking 2 to 4 weeks or more.
3. **Sign the agreements** in App Store Connect, and for paid apps or in-app purchases fill in the banking and tax forms.
4. **Create the App Store Connect API key** (Users and Access, Integrations; App Manager role) and download the
   `.p8` file. It downloads once. Store it in Vault and paste it into the build service's secrets.
5. **Create each app record** in App Store Connect: name, bundle ID, category, age rating, privacy answers,
   privacy-policy URL, support URL, price.
6. **Screenshots.** Apple's table today: iPad apps need at least one **13-inch iPad** screenshot (2064 x 2752 or
   2048 x 2732). For iPhone the page fetched this session names the Dynamic Island *medium* display (1179 x 2556 or
   1206 x 2622) as the required one, while several 2026 guides say the 6.9-inch set (1320 x 2868 or 1290 x 2796) is
   the one to supply. **These disagree (unverified);** make the 6.9-inch and the 13-inch sets and check the table at
   upload. One to ten per size, PNG or JPEG, no transparency. Unity games can render these exact sizes from the
   Game view on Windows; web apps from a browser window set to the size.
7. **Test on a real iPhone and iPad** through TestFlight. Team members ("internal testers") get builds without
   review (per community posts; Apple's page does not state it outright). The first build sent to outside testers
   goes through TestFlight App Review. Up to 10,000 outside testers.
8. **Submit for App Review** and answer the reviewer's questions. Every release is reviewed by a person at Apple.
9. **Renew once a year:** the $99 membership and the distribution certificate.

Everything else (build, sign, upload, release notes, pushing a build to a TestFlight group) can be scripted.

## 5. Could not verify

- Whether Unity's 100 free Mac minutes renew monthly (official wording).
- Unity Build Automation signing with a `.p12` made on Windows with OpenSSL (standard, but not in Unity's docs).
- Whether a first Xcode Cloud workflow can be created with no Mac.
- Whether Expo EAS builds Capacitor or Kotlin Multiplatform projects cleanly.
- Scaleway, AWS hourly and MacinCloud prices on the vendors' own pricing pages (Scaleway returned 403, MacinCloud 404).
- Capawesome, Capgo and Ionic Appflow prices.
- Which iPhone screenshot size Apple requires today (two sources disagree).
- Apple Account 2FA with no Apple device; the 100 internal-tester limit; App Review guideline 4.2 wording.
- Grok Build's price after the beta, and whether its Mac agents can sign and upload.
- All build lengths in section 3.

## 6. Sources

Apple
- https://developer.apple.com/programs/enroll/
- https://developer.apple.com/support/D-U-N-S/
- https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds
- https://developer.apple.com/documentation/appstoreconnectapi/post-v1-builduploads
- https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications
- https://developer.apple.com/help/app-store-connect/test-a-beta-version/invite-external-testers
- https://developer.apple.com/testflight/
- https://developer.apple.com/xcode-cloud/get-started
- https://developer.apple.com/documentation/xcode/configuring-your-first-xcode-cloud-workflow

Unity
- https://unity.com/products/pricing-updates
- https://docs.unity.com/en-us/build-automation/pricing-and-usage
- https://docs.unity.com/en-us/devops/pricing/free-plan
- https://discussions.unity.com/t/unity-devops-updates-in-2026/1711090
- https://discussions.unity.com/t/is-mac-build-100-free-minutes-for-unity-build-after-q1-of-2026-every-month-or-only-once/1696004
- https://docs.unity.com/en-us/build-automation/sign-build-artifacts/sign-an-ios-application
- https://support.unity.com/hc/en-us/articles/27576236407956-How-to-upload-an-IPA-from-Build-Automation-to-Apple-Connect
- https://status.unity.com/incidents/375254

GitHub and GameCI
- https://docs.github.com/en/billing/reference/actions-runner-pricing
- https://docs.github.com/en/billing/concepts/product-billing/github-actions
- https://game.ci/docs/github/deployment/ios/
- https://game.ci/docs/github/activation/

Codemagic
- https://codemagic.io/pricing/
- https://docs.codemagic.io/billing/pricing/
- https://docs.codemagic.io/yaml-quick-start/building-a-unity-app/
- https://docs.codemagic.io/yaml-code-signing/signing-ios/

Expo
- https://expo.dev/pricing
- https://docs.expo.dev/build/introduction/
- https://docs.expo.dev/custom-builds/get-started/

Kotlin
- https://kotlinlang.org/docs/multiplatform/quickstart.html
- https://blog.jetbrains.com/kotlin/2025/05/compose-multiplatform-1-8-0-released

Capacitor services
- https://capawesome.io/solutions/build-without-mac/
- https://capgo.app/best/capacitor-cloud-build/
- https://ionic.io/appflow/pricing

Cloud Macs
- https://scaleway.com/en/pricing/apple-silicon (403 on direct fetch; figures via search)
- https://www.scaleway.com/en/mac-mini-runners/
- https://aws.amazon.com/ec2/instance-types/mac/
- https://instances.vantage.sh/aws/ec2/mac-m4.metal
- https://go.runs-on.com/instances/ec2/mac2
- https://macincloud.freshdesk.com/support/solutions/articles/8000044698-what-is-macincloud-s-pay-as-you-go-server-plan-
- https://www.greenmini.nl/compare/macincloud-alternative/ (competitor page)

Grok Build and Rork
- https://grok.com/news/grok-build-adds-mac-vms
- https://docs.grok.com/build/agents-window/cloud-agent/macos
- https://www.digitaltrends.com/computing/grok-build-virtual-mac-xcode-iphone-app-development
- https://www.iclarified.com/104622/grok-build-adds-virtual-macs-to-build-and-test-iphone-apps
- https://propakistani.pk/2026/08/21/you-can-now-build-android-ios-apps-using-supergrok/
- https://rork.com/pricing
- https://docs.rork.com/faq/publishing

fastlane
- https://docs.fastlane.tools/actions/pilot/
