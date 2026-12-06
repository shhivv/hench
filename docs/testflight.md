# TestFlight: what App Store Connect asks for

Copy for the public beta of Hench for iPhone, as entered in App Store Connect on 2026-12-04 for the first app record
(`com.getaero.app.mobile`, app 6843042315, SKU `hench-ios`, since deleted). The `site/` folder is deployed to
https://usehench.com (Vercel project `hench`, team shivs-primary: `cd site && vercel deploy --prod`; the domain is
registered at Porkbun, its DNS is at Cloudflare, and https://hench-eight.vercel.app still serves the same site).

## Where it stands

- 2026-12-05: build 1.0.0 (1), archived and uploaded from the Mac (not EAS), was submitted for Beta App Review in
  the external group **Public Beta**, then the submission was cancelled and the App Store Connect app deleted.
- 2026-12-06: build 1.0.0 (1) of `com.usehench.app` uploaded with the API key, added to Public Beta and submitted
  for Beta App Review (Waiting for Review).
- 2026-12-06: once a build has been uploaded, a deleted app's bundle ID and SKU can't be used again, so the iPhone
  app is now `com.usehench.app` (extensions `.notifications`, `.share`, `.alarms`; app group
  `group.com.usehench.app`), after the domain (`com.gethench.app` belongs to another developer). The iCloud container `iCloud.com.getaero.app`, which the Mac shares, stays. The new App
  Store Connect app is 6843636981 ("Hench: Your Personal Concierge", SKU `hench-iphone`), made 2026-12-06, starting
  again at build 1. External group Public Beta, public link https://testflight.apple.com/join/qyY1PRF3 (works once a build passes Beta App Review).
- Don't delete an App Store Connect app to start over: once a build is uploaded, its bundle ID is gone for good.
- App Store Connect didn't show an External Testing section until a group existed, so Public Beta was created
  through App Store Connect's own API from the signed-in page. Later builds: add them to Public Beta on the build's
  page and submit.
- Upload: `xcodebuild -exportArchive` with `method` `app-store-connect` and `destination` `upload`, with Xcode
  signed in to the team (Xcode › Settings › Accounts) or the team API key "Hench build" (Admin, key N49TGA2VJU,
  kept in `~/.appstoreconnect/private_keys/`): `-authenticationKeyPath`, `-authenticationKeyID` and
  `-authenticationKeyIssuerID` (the issuer is on App Store Connect › Users and Access › Integrations). The same key
  is the `hench-notary` notarytool profile.

## App information

- **Name:** Hench: Your Personal Concierge (exactly 30 characters, the limit)
- **Subtitle:** Text it. It gets it done.
- **Category:** Productivity
- **Privacy policy URL:** https://usehench.com/privacy
- **Support URL:** https://usehench.com/support

## Test information (TestFlight › Test Information)

**Beta app description**

> Hench is a personal concierge you text. Ask it for something, like "find the invoice from Acme and send it to
> Sam", and it does it on your Mac, in your own apps, then tells you when it's done. It asks you before it sends, buys,
> books or deletes anything. Hench for iPhone works with Hench for Mac: see https://usehench.com.

**What to test**

> Text Hench something you'd ask a person to do on your Mac: an email to find or reply to, a meeting to add, a file
> to dig up, a site to check. Try it while your Mac is locked, too. Tell us what it got wrong, what took too long, and
> anything it asked that it shouldn't have needed to.

**Feedback email:** spawnlabshq@gmail.com

**Marketing URL:** https://usehench.com

## Beta App Review (the first external build)

- **Sign-in required:** No. Hench has no accounts.
- **Contact:** the developer's name, phone and email (entered in App Store Connect; not kept in this repo).
- **Notes for the reviewer:**

> Hench for iPhone is the messaging side of a personal concierge that runs on the user's own Mac (Hench for Mac, a
> free download from https://usehench.com, notarized by Apple). You don't need a Mac to review it: on the first screen, tap **Try without
> a Mac** (under Get Started), and Hench answers as a demo. The demo runs entirely
> on the iPhone and uses every real screen. Tap a suggestion over the keyboard, or text "email Sam that I'm running late" (Hench works in Mail, shows
> each step and a live picture, and asks you to allow sending), "order The Overstory" (a purchase, which asks for Face
> ID; nothing is bought), "what's the weather?", "find a dinner spot" or "remember that Sam is vegetarian". Leave it from
> Hench's details (tap Hench at the top) › Leave the Demo.
>
> With a Mac, the iPhone finds Hench for Mac through the user's own iCloud account, or by scanning a code shown on
> the Mac. Before it looks for a Mac, Set Up asks the user, on the "Hench uses Claude" screen after Get Started, to
> agree that what they text is sent to Claude (Anthropic) from their own computer, through their own Claude account
> (in the demo, the first card in the conversation asks the same before "Your Mac"). The privacy policy is linked
> there and in Hench's details; Forget This iPhone takes the agreement back. There are no accounts, no servers of ours
> and no in-app purchases. The camera is used only to scan that pairing code; Face ID confirms purchases and deletions the user
> approves; location is used only when the user asks about something nearby; timers and alarms only when asked.

A short screen video of both sides (pair, text a task, approve with Face ID, see the result) still helps: link it at
the end of the notes if there is one.

## Before uploading

0. Set Up links to the site ("Get Hench for Mac", `SITE_URL` in `Mobile/src/state/consent.ts`) and offers the demo.
   The site's "Download for Mac" goes to the latest GitHub release (`Scripts/notarize.sh` makes it). Once Beta App
   Review passes, add the public TestFlight link to the site (`TESTFLIGHT_LINK` in `site/index.html`).
1. Regenerate and archive the iPhone app (`-allowProvisioningUpdates` registers new App IDs and makes the profiles;
   it needs Xcode signed in to the team):
   `cd Mobile && npx expo prebuild -p ios --clean`, then
   `xcodebuild -workspace Mobile/ios/Hench.xcworkspace -scheme Hench -configuration Release -destination 'generic/platform=iOS' -archivePath <tmp>/Hench.xcarchive -allowProvisioningUpdates archive`
2. Export and upload with Xcode's Organizer, or `xcodebuild -exportArchive` with an `app-store-connect` export.
3. Export compliance is already answered: Hench uses only Apple's standard encryption (TLS, CloudKit), and
   `Mobile/app.json` sets `ITSAppUsesNonExemptEncryption` to `false`, so App Store Connect doesn't ask.
4. Make an external group with a public link, add the build, and submit it for Beta App Review (usually a day or less).
