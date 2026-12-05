# TestFlight: what App Store Connect asks for

Copy for the public beta of Hench for iPhone (`com.getaero.app.mobile`, App Store Connect app 6843042315, SKU
`hench-ios`), as entered there on 2026-12-04. The `site/` folder is deployed to
https://hench-eight.vercel.app (Vercel project `hench`, team shivs-primary: `cd site && vercel deploy --prod`) until
usehench.com is bought.

## Where it stands

- 2026-12-05: build 1.0.0 (1), archived and uploaded from the Mac (not EAS), was submitted for Beta App Review in
  the external group **Public Beta** (public link https://testflight.apple.com/join/cQtjvKzJ), then the submission
  was cancelled: the App Store Connect app is to be deleted and made again, and a new build submitted with the demo
  below. Update the app id, SKU and public link here once it is.
- App Store Connect didn't show an External Testing section until a group existed, so Public Beta was created
  through App Store Connect's own API from the signed-in page. Later builds: add them to Public Beta on the build's
  page and submit.
- Upload: `xcodebuild -exportArchive` with `method` `app-store-connect` and `destination` `upload` needs Xcode
  signed in to the team (Xcode › Settings › Accounts).

## App information

- **Name:** Hench: Personal Concierge
- **Subtitle:** Text it. It gets it done.
- **Category:** Productivity
- **Privacy policy URL:** https://hench-eight.vercel.app/privacy
- **Support URL:** https://hench-eight.vercel.app/support

## Test information (TestFlight › Test Information)

**Beta app description**

> Hench is a personal concierge you text. Ask it for something, like "find the invoice from Acme and send it to
> Sam", and it does it on your Mac, in your own apps, then tells you when it's done. It asks you before it sends, buys,
> books or deletes anything. Hench for iPhone works with Hench for Mac: see https://hench-eight.vercel.app.

**What to test**

> Text Hench something you'd ask a person to do on your Mac: an email to find or reply to, a meeting to add, a file
> to dig up, a site to check. Try it while your Mac is locked, too. Tell us what it got wrong, what took too long, and
> anything it asked that it shouldn't have needed to.

**Feedback email:** spawnlabshq@gmail.com

**Marketing URL:** https://hench-eight.vercel.app

## Beta App Review (the first external build)

- **Sign-in required:** No. Hench has no accounts.
- **Contact:** the developer's name, phone and email (entered in App Store Connect; not kept in this repo).
- **Notes for the reviewer:**

> Hench for iPhone is the messaging side of a personal concierge that runs on the user's own Mac (Hench for Mac,
> see https://hench-eight.vercel.app). You don't need a Mac to review it: on the first screen, tap **Try without
> a Mac** (under the Agree button, or at the bottom of Set Up), and Hench answers as a demo. The demo runs entirely
> on the iPhone and uses every real screen. Tap a suggestion over the keyboard, or text "email Sam that I'm running late" (Hench works in Mail, shows
> each step and a live picture, and asks you to allow sending), "order The Overstory" (a purchase, which asks for Face
> ID; nothing is bought), "what's the weather?", "find a dinner spot" or "remember that Sam is vegetarian". Leave it from
> Hench's details (tap Hench at the top) › Leave the Demo.
>
> With a Mac, the iPhone finds Hench for Mac through the user's own iCloud account, or by scanning a code shown on
> the Mac. Before it connects, the app asks the user, in the first card in the conversation, to agree that what they
> text is sent to Claude (Anthropic) from their own computer, through their own Claude account. There are no accounts, no servers of ours and no in-app
> purchases. The camera is used only to scan that pairing code; Face ID confirms purchases and deletions the user
> approves; location is used only when the user asks about something nearby; timers and alarms only when asked.

A short screen video of both sides (pair, text a task, approve with Face ID, see the result) still helps: link it at
the end of the notes if there is one.

## Before uploading

0. Set Up links to the site ("About Hench for Mac", `SITE_URL` in `Mobile/src/state/consent.ts`) and offers the demo.
   Once the notarized Mac app can be downloaded there, enable "Download for Mac" on the site and say "Get Hench for
   Mac" in the app; when usehench.com is bought, change `SITE_URL`.
1. Archive the iPhone app again: the build on hand predates the delivered/read receipts and the new icon.
   `xcodebuild -workspace Mobile/ios/Hench.xcworkspace -scheme Hench -configuration Release -destination 'generic/platform=iOS' -archivePath <tmp>/Hench.xcarchive archive`
2. Export and upload with Xcode's Organizer, or `xcodebuild -exportArchive` with an `app-store-connect` export.
3. Export compliance is already answered: Hench uses only Apple's standard encryption (TLS, CloudKit), and
   `Mobile/app.json` sets `ITSAppUsesNonExemptEncryption` to `false`, so App Store Connect doesn't ask.
4. Make an external group with a public link, add the build, and submit it for Beta App Review (usually a day or less).
