# TestFlight: what App Store Connect asks for

Copy for the public beta of Hench for iPhone (`com.getaero.app.mobile`, App Store Connect app 6843042315, SKU
`hench-ios`), as entered there on 2026-12-04. The `site/` folder is deployed to
https://hench-eight.vercel.app (Vercel project `hench`, team shivs-primary: `cd site && vercel deploy --prod`) until
usehench.com is bought.

## Where it stands

- 2026-12-05: build 1.0.0 (1), archived and uploaded from the Mac (not EAS), was submitted for Beta App Review in
  the external group **Public Beta**. Its public link, live once Apple approves the build:
  https://testflight.apple.com/join/cQtjvKzJ (no tester limit, feedback on).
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
> see https://hench-eight.vercel.app). Without a Mac, the app opens to its connect screen, which explains how to set
> up the Mac app. With one, the iPhone finds it through the user's own iCloud account, or by scanning a code shown on
> the Mac, and the user texts Hench in a single conversation. There are no accounts, no servers of ours and no in-app
> purchases. The camera is used only to scan that pairing code; Face ID confirms actions the user approves; location
> is used only when the user asks about something nearby.

The reviewer has no Mac running Hench, so record a short screen video of both sides (pair, text a task, approve with
Face ID, see the result) and link it in the notes. That's what keeps a companion app from being rejected for not
working: add the link to the end of the notes.

## Before uploading

0. Once usehench.com is live, have the iPhone say where to get the Mac app: when it finds no computer
   (`NONE_FOUND` in `Mobile/src/app/connect.tsx`) it says "Open Hench on your computer", but not where Hench for Mac
   comes from. Add "Don't have it yet? Get it at usehench.com." Without it, a tester with no Mac app, or the reviewer,
   is stuck.
1. Archive the iPhone app again: the build on hand predates the delivered/read receipts and the new icon.
   `xcodebuild -workspace Mobile/ios/Hench.xcworkspace -scheme Hench -configuration Release -destination 'generic/platform=iOS' -archivePath <tmp>/Hench.xcarchive archive`
2. Export and upload with Xcode's Organizer, or `xcodebuild -exportArchive` with an `app-store-connect` export.
3. Export compliance is already answered: Hench uses only Apple's standard encryption (TLS, CloudKit), and
   `Mobile/app.json` sets `ITSAppUsesNonExemptEncryption` to `false`, so App Store Connect doesn't ask.
4. Make an external group with a public link, add the build, and submit it for Beta App Review (usually a day or less).
