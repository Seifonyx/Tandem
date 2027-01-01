# Tandem

A fork of LiveContainer (AGPL-3.0, credit stays in README.md) for one owner's iPhone 13 Pro on iOS 27. Two aims: several
apps open at once, each full screen, with switching the apps never notice; and automatic updates of the apps inside.
`upstream` is LiveContainer/LiveContainer, `origin` is Seifonyx/Tandem. Never push to or open anything on upstream.

## Rules
- The bundle ID stays `com.kdt.livecontainer`: it installs over LiveContainer and keeps the owner's apps and their data.
- Keep changes to LiveContainer's files small, so its updates still merge. Tandem's own code has its own files.
- Tandem's strings start with `td.`, its settings with `TD`. Plain words, no jargon.
- Nothing is "fixed" until the owner has confirmed it on the phone. Whatever is changed logs proof (TandemLog).
- The icon is Tandem's own since 4.0.11 (the owner chose it on 30 December 2026): the dark one, also on a light Home Screen. `ci/icon/make.py` draws it into
  `build/icon`; `dark.png` goes to `AppIcon1024.png`, `AppIconDark1024.png` and `screenshots/`, `tinted.png` to `AppIconDark1024 1.png`.
- Everything is free: GitHub's standard Macs only.
- `docs/apps-inside.md` tells whoever builds an app for Tandem how it works (updates, what an app is told, what can't work). A change here that an app can
  notice goes in there in the same commit. On the owner's PC `D:/Development/Projects/CLAUDE.md` points every project to it.

## Full screen multitasking (LiveContainerSwiftUI/MultitaskSupport/Stage)
- `StageLogic.swift`: the rules, no UIKit. `StageManager.swift`: the handle, the pull, the switcher.
  `StageContentView.swift`: keeps an app's safe area still while its view moves.
- `LCMultitaskMode` 2, on by default (`StageManager.registerDefaults`). 0 and 1 are LiveContainer's windows.
- Only transforms move an app's view: never its size, its foreground state or its touches. A frame set while a view is
  transformed is wrong, so `updateMaximizedFrameWithSettings:` sets bounds and centre.
- A new touch never waits for the last movement: `takeOver` ends that one and lets what was seen glide into the new one. A `StageRefresh`
  keeps the screen at 120 Hz while something moves. An app needs `CADisableMinimumFrameDurationOnPhone` in its own Info.plist for that.
- Hidden apps stay in the foreground state, so music goes on. It costs battery.
- `LiveContainer/Tweaks/TDSuspendGuard.m`, in every open app: marks its open files so that iOS can pause it with one locked.
  Without it iOS ended Vesper 2 seconds after Tandem was left (0xDEAD10CC, crash reports of 25 December 2026): every app's
  files are in Tandem's container, and LiveContainer's own `Dead10ccFix` waits for a notification that LiveContainer has
  switched off since iOS 18. It also leaves `.tandem-state` in the app's container: last sign of life, playing or not.
- An app that ends while hidden or while Tandem is away keeps its card (`StageSleeper`) and opens again when it is on
  screen (`StageEnd`). One that ends in use goes, as does a reopened one that ends within 10 seconds. Locked, hidden and JIT
  apps are never remembered. `TDOpenApps` and `TDOnScreen` bring the cards back after Tandem itself ended.
- An app that starts has its card over it (`cover`) until it says in `.tandem-state` that its first screen is up (`ready`), 6 seconds at
  most. `StageServices` keeps that page mapped while the app is open, and clears it before each start (`startedAnew`). Tandem writes
  `hidden` in it, so an app nobody sees looks at its status bar every 2 seconds instead of twice a second.
- Why iOS ends an app while Tandem is away isn't known: `lastExitContext` says nothing (16 of 16 times `unknown`). From 4.4 on the log says how much memory it used when it was last alive.
- `TDLaunchChoice.h`: an app asked for by LaunchAppExtension (Shortcuts) or the share sheet while Tandem isn't running used to be started in Tandem's place by
  `LCBootstrap`, so without the handle. In full screen mode Tandem starts and the link opens it inside (`stage: ... it opens inside` in the log).
- `TDNowPlaying.m`, in every open app: tells iOS that what plays belongs to Tandem. An app goes by its own name (com.spotify.client), which isn't installed, so a
  tap on the name in iOS's player opened nothing. For web pages WebKit gets the name through `presentingApplicationAuditToken` (iOS 18.4) and a changed answer to
  `bundleProxyWithAuditToken:`; the token stays the app's own, or the sound would follow Tandem's state. iOS doesn't tell Tandem that it was opened by such
  a tap, so the app that was last on screen shows. The log says `left with Vesper, its player opens Tandem`. Confirmed on the phone on 30 December 2026.
- `was there after 1.9 s: 0.2 until Tandem's part ran, 0.7 to load it, 1.0 until it drew` (4.2) says where the time of a start goes. Vesper took 1 to 2 seconds
  up to 31 December 2026, the others about 0.6: read these numbers before changing anything about it.
- `keepHandle` looks once a second whether the handle is on top, and says what was over it.
- With one app open a tap on the handle switches (`jump`): the phone's log of 26 December 2026 had five visits to the switcher with one card.
- `StageRefresh` counts the pictures of every movement. The log says `moved with 48 pictures, 0 late, the longest took 9 ms`: late means over
  25 ms, so a stutter in Tandem itself. What an app draws isn't in it.
- Nothing in Stage may wait for another process or the disk on the main thread (the sound, `.tandem-state`, deleting an old app).
- `StageServices.swift` is what Stage needs from the rest of Tandem; `ci/harness` has stand-ins for it.
- `StageStatusBar`: the clock and battery follow the app. Its scene's client settings are no use: `statusBarDisabled` makes
  every app say "hidden" (4.0.2 hid them over every app). `TDStatusBar.m` asks the app's own screen instead, twice a
  second while it is seen, and leaves the answer in `.tandem-state`. Not known means shown.
- `PiPManager` takes over the sound only when picture in picture starts. Doing it in `init` could pause an app's music on a
  switch (likely cause, read from the code; not proven on the phone yet).
- Battery (4.1): an app ticked in Settings, Battery (`TDRestingApps`) rests 30 seconds after it was hidden: `setResting` sets its scene's
  `foreground` to NO, `wake` sets it back before it is seen again. Never while it plays (`StageRest`): a website can't say that, so it rests only
  when nothing makes a sound. Its icon and name lie over it meanwhile. The log says `rests` and `is back after 60 s of rest, it worked 0.2 s meanwhile`.
- Picture in picture is the whole app, scaled down (LiveContainer's `PiPManager`). The app is out of the switcher meanwhile.

## Updates of the apps inside (LiveContainerSwiftUI/Updates)
- `UpdateRules.swift`: the rules and the file swap, Foundation only. `UpdateManager.swift`: looks (hourly at most, when
  Tandem comes on screen), and the list above the apps. `UpdateInstaller.swift`: one update, start to end, with no screen.
- `UpdateBackground.swift`: a BGProcessingTask (`io.github.seifonyx.tandem.updates`, also in Info.plist) on power and
  network, asked for each time Tandem goes to the background, and the notification of what was updated. iOS never runs it
  after Tandem was closed in the app switcher, nor with Background App Refresh off. The log says `background: ...`.
- From 4.4 on the moment that counts is the daily renewal by Shortcuts: iOS was asked 161 times up to 1 January 2027 and never gave one. When the updater is done,
  `RefreshHandler.giveMoment` posts a `Progress`, `UpdateBackground.followRenewals` takes it, and the shortcut waits up to 25 seconds for it. What is left after that has iOS's half
  minute, then waits until Tandem is opened. `StageManager.endForUpdate` ends an app that waited untouched for an hour and plays nothing: its card stays, as when iOS ends it.
  The log says `background: after the renewal`, `updated Lumen ... in 9 s`, `done after 12 s`. How long iOS lets a shortcut run isn't known: read it there.
- Tandem can't replace itself: its own source is read too, and the button opens the updater inside (`updateTandem`, from 4.1.1), or AltStore when there is none.
- Each app installed from a source remembers it (`TDUpdateOrigin` in its LCAppInfo.plist). Only that source's entry of
  the same name updates it unasked. Every other match is offered: a source can carry a different build under the same ID.
- `GitHubReleases.swift`: updates from a GitHub project (`TDUpdateOrigin.source` is `github:owner/name`): the release's .ipa, or
  only the .dylib files the app has by the same names (Vesper), swapped one by one and signed. Such an app may also update itself, so its version is read
  from its files at every look.
- `UpdateLinks.swift`: links for apps that came as a file. TagLens and Vesper are known; for others the person adds one.
  Which release is installed is read from the app; when that can't be told (version 0) the newest is only offered. Test
  versions are a choice per app, on from the start only for someone who already has one.
- An open app waits: `TDAppEnded` (StageManager) starts the waiting updates when an app is closed.
- The installed copy is set aside as `<name>.app.tandem-old` until the update is signed, and put back if it fails or
  Tandem is closed in the middle (`UpdateFiles.recover` at the start). An open app is never updated.
- `localizeWithFormat` passes several values as one: use `String(format:)` for texts with more than one.
- LiveContainer dropped the ZSign signer after 3.8.0. Vesper signs its own updates with it, so in Tandem its one-tap
  restart after an update goes back to the list instead, where opening it signs it.

- The apps are LiveContainer's UIKit grid since 4.3 (`LCAppListViewController`, `LCAppGrid`). Tandem's parts in it: `AboveApps.swift` holds `UpdatesSection` in
  a place of its own above the grid's content (`contentInset`, as a refresh control does; inside the grid's layout the page jumped by its height), `WebsiteInstall.swift` is the + for websites. The hooks in LiveContainer's files are a line or two each.
- The Sources page is `LCSourceManagerAddOn.dylib`, a library of its own: nothing of Tandem can be used in it, and it hands an app's origin over as a dictionary.
  So the updates read a source with `SourceList` (`UpdateRules.swift`), not with LiveContainer's reader.
- `PhoneLink.swift`: whether WireGuard is on, read from the phone's own addresses (10.7.0.x). Only asked with Wi-Fi: without it the updater goes through Clash Mi.
- A renewal nobody sees runs in a process of its own (LiveProcess), which has to end itself: `UpdaterEnd` in `SideStoreClient.swift`, 60 seconds after a refresh, 10 minutes without
  Wi-Fi (there it waits for Airplane Mode), by the clock on the wall. Up to 4.2.0 it never did: done at 7:00:18, still searching the network at 15:19 (phone's log, 31 December and
  1 January). LiveContainer's own timer, and ours after it, sat in Tandem, which iOS pauses when the shortcut is over. The log says `the updater closes itself`.

## Backup (LiveContainerSwiftUI/Backup)
- `BackupFormat.swift`: the file (a head, then pieces of 1 MB, each packed and locked). `BackupFiles.swift`: which files, and the exchange.
  Both Foundation only, tried in ci/tests. `BackupLock.swift`: PBKDF2 and AES-GCM. `BackupSignIns.swift`: the apps' keychain entries.
- `BackupAuto.swift` (4.2): one a week by itself, into a folder the person picked (a bookmark, `TDBackupFolder`). Made while Tandem is on screen: up to
  31 December 2026 iOS had been asked for a moment in the background 150 times and had given none, and sign-ins are only readable while the iPhone is unlocked.
  No app is closed: `BackupSnapshot` copies app by app (iOS copies a file without its contents), and one that wrote meanwhile is copied again later.
  The log says `backup by itself: Vesper is writing (...)`, `made one of ... MB`, `put away as ...`. The last two stay; only names in `TDBackupMade` are ever deleted.
- Those can't ask for the password, so a key made from it is in the keychain (`BackupKey`). They share its salt, so every file has 16 bytes of its `own` in the head
  (version 2): without them two files would be locked with the same key and numbers, which breaks AES-GCM. Never take that out.
- What an app itself marked as not for iOS's backups stays out too (`isLeftOut`). On the owner's phone all apps and their data were about 2 GB on 31 December 2026.
- `BackupManager.test` reads a backup like restoring does and writes nothing. The log says `tested the one of ...: whole, 7 apps, ...`.
- Never in it: `Documents/SideStore` (the sign-in at Apple, the key to the phone's installer) and Tandem's certificate. The password is nowhere.
- Open apps are closed first (`StageManager.closeAll`), and none opens while `BackupManager.isBusy`. A new backup is read once from end to end.
- Restoring unpacks everything into `Documents/.tandem-restore` first and then exchanges app by app; `BackupManager.cleanUp` at every start takes
  a half finished exchange back. What isn't in the backup stays. If the kind of file changes, `BackupHead.version` counts up.

## Websites as apps (LiveContainerSwiftUI/Websites, WebsiteApp)
- `WebsiteApp` is a small app with one WKWebView. `ci/ci.sh` builds it with swiftc into `Website.zip` inside Tandem: zipped, so
  AltStore leaves it alone. `Websites.fill` gives a copy its name, icon and `TDWebsiteAddress`, and `installIpaFile` installs it.
- `SiteRules.swift` is in both and in ci/tests: addresses, where links go, name and icon from a page.
- `Place.swift`: page, scroll place and WebKit's own history every 2 seconds into the website's own container
  (`Library/Application Support/TandemWebsite`, with a log.txt), so it opens where it was after iOS closed it.
- `place.jpg` beside it is the page's last picture, shown over the page until that is there again (6 seconds at most).
- An added website is a copy of the WebsiteApp of its day; `UpdateManager.renewWebsites` renews it after Tandem was updated,
  with its address, name and container. Its icon is looked up again.
- Windows a page opens by itself (`Windows.swift`): the page gets one nobody sees, because one that is refused is tried again
  at every tap and takes the tap. Only signing in is shown. Nothing it asks for is loaded.
- `Taps.swift` runs in the page's own world, before the page: an advertisement calls a tap off before the page has it and opens a window.
  Then the calling off is left out and the window is a pretended one (a real one uses up the tap's right to play or fill the screen). Clear
  sheets at the highest z-index let taps through, and `Eyes.giveBackTap` clicks what a window took by another way. Cause read from the
  phone's log and the advertisement's script in Miruro's player (27 December 2026). The log says `the page got it` or `given back`.
- `Awake.swift`: an app inside Tandem isn't told that Tandem was left, so `StageManager.tell` says it (Darwin notifications `…tandem.left`
  and `.back`). Coming back it looks whether anything of the page is drawn. If not: its last picture over it, and the web view out of its
  window and in again. The log says `back after 37 s away: ...`. `StageManager.drawAgain` hides and shows any app for one picture then.
- `Eyes.swift` runs in every page and frame, in a world of its own: which link a finger tapped (an advertisement's click looks
  the same to WebKit), and what a player does, for the website's log.txt.
- A see-through icon gets the site's own colour behind it, or whatever it can be seen on (`SiteRules.backdrop`).
- The web view sits in `PageHolder` without constraints: full screen moves it to WebKit's own window, where they are lost and the
  video was gone once the phone was turned (seen on the simulator, 26 December 2026).
- In full screen WebKit keeps a page clear of the home bar and of 8 points more, so 28 points under a video stayed black (the owner's
  screenshot, 29 December 2026). `fullScreenChanged` turns that off, and WebKit puts it back at the end. The log says every 10 seconds
  `full screen video: 240 pictures in 10 s, 0 left out`: how smooth the video itself is.
- `Downloads.swift` (4.1): a file goes into the app's tmp first and into Files only when the person taps Save. Pulling the page down offers
  Options: find on the page, `TextSize.swift` (WebKit's `pageZoom`, kept per website), saving a PDF or picture, the extensions.
- Nothing in it is made for one particular site.
- `WebExtensions.swift` (Tandem) keeps the ad list and the extensions in `Documents/Tandem/Extensions` and copies what is on for a website
  into its app, `TandemExtensions/` (`set.json` says what). `WebsiteApp/Extensions.swift` reads it. An open
  website gets at once what the person turned on or off, and loads its page again (`SiteExtensions.look`); newer versions wait until it is closed.
- WebKit leaves `ContentRuleListAbC123` behind when a website is closed while it still prepares an extension's rules (400 MB in 4 days, 31 December 2026).
  `clearCutOff` takes them away before WebKit starts. The real one is `DeclarativeNetRequestContentRuleList.data`.
- The ad blocker is EasyList as Adblock Plus makes it for iOS, renewed every 4 days. Tandem turns it into iOS's own form
  (`AdRules`), so no website waits for it; only after an iOS update a website does that itself, once.
- iOS makes one rule of all that hide for the same addresses, and past some thousands the rest hides nothing: `ExtensionRules.grouped`.
- Extensions run in WebKit's `WKWebExtension` (iOS 18.4). A website is one window with one tab to them. Adding one grants what it asks for.
  The page waits for them, 3 seconds at most. The first start of one took 7 on a slow Mac, and a page that speaks to it before that
  gets no answer, so `look` loads such a page once more, unless a finger was on it. The log says `the page didn't wait for them`.
  A service worker never starts in an app, so `ExtensionRules.adapted` turns it into a background page.
  A zip with a name that leads outside its folder is refused (`safeNames`): `extract` would write it there.

## Icons on the Home Screen (LiveContainerSwiftUI/HomeScreen)
- iOS lets no app place an icon. `HomeScreenProfile` makes one profile with a web clip for every ticked app; the next one replaces it.
  It is opened as a data: address in Safari's own view, as LiveContainer does, and the person installs it in Settings.
- `TandemAppsWidget` (`AppGridView`) fills itself from the folders in the app group, so it needs none of that.

## Widgets (WidgetShared, TandemWidget, LiveContainerSwiftUI/Widgets, TweakLoader/TDWidgetFeed.m)
- iOS only shows widgets of apps it installed itself, so there is one widget, Tandem's, and the person picks the app in it.
- Everything goes through a folder per app in the app group, `Tandem/Widgets/<app folder name>` (`WidgetPlace`). Tandem makes
  the folder (`AppWidgets.sync`), and takes it away for a locked, hidden or left out app. An app without one writes nothing.
- `TDWidgetFeed.m` runs in every open app and writes `feed.json`: what it tells iOS anyway (now playing, shortcuts, local
  notifications, badge). `piece.jpg` is the part of its screen in `piece.json`, every 30 seconds at most.
- An app without a folder doesn't start the helper at all, and one that closed within 6 seconds of its last start goes once
  without it (`TDWidgetFeedMayStart`). An app that may be in widgets again has to be opened anew.
- `WidgetRules.face` turns that into a `WidgetFace`, `WidgetFaceView` draws it.
- **A widget for one app**: a `WidgetCard` in `TandemWidget/Cards/<bundle ID>.json`, or written by the app itself to
  `Library/Application Support/TandemWidget.json`. It goes before the automatic one; the fields are in `WidgetRules.swift`.
- Buttons: `command.json` and a Darwin notification. Play, pause and skip call what the app gave `MPRemoteCommand`. iOS pauses
  an app that isn't playing, so everything else is a link that opens it first (`td-do` in the livecontainer:// link).
- Tandem redraws the widget when an app wrote something. While Tandem is paused the widget looks by itself when a song ends.
- A website plays in WebKit's own process, so its song isn't known here. The part of its screen works.

## Build, test and release
- The tests' pictures are on the commit right after a run, as check runs "pictures" (`ci/pictures.py`): lines of
  `<test>/<name> <base64 JPEG>`.
- A web view's own swipe back does nothing on the simulator when a test makes it, not even on a plain WKWebView. The website
  app has one of its own there; on an iPhone it is Apple's, so that one can only be tried on a phone.
- Push `test/<name>`: builds the .ipa and tests. Push `main`: the same unless tested already, then a pre-release
  `v<version>` and altstore.json. One push per batch; don't push again while one runs. `[quick]` skips the tests on main.
- The version is the top heading of WhatsNew.md.
- Built on `macos-26` with Xcode 26.6, like Setpoint. LiveContainer uses `xcode-27`, where a booted simulator overloads the
  Mac since the 16 December 2026 image (actions/runner-images#15553).
- A keeper (`keeper.yml`, `ci/keeper.sh`) holds a Mac between pushes and ends after 45 minutes without one. The variable
  `KEEPER_OFF=yes` turns it off.
- Read the result: `gh api repos/Seifonyx/Tandem/commits/<sha>/check-runs --jq '.check_runs[] | .name, .conclusion, .output.summary'`
- GitHub has refused Tandem's Actions since 26 December 2026 ("Actions has been disabled for this repository"). Until that ends,
  Codemagic builds it: `codemagic.yaml` runs `ci/codemagic.sh`, which is `ci/ci.sh` without the check runs. Started by hand on
  codemagic.io (250 free minutes a month, billing stays off); its log ends with the PASS/FAIL lines, and `Tandem.ipa` and
  `results.zip` are its artifacts. `[sites]` in the last commit's message tries only the website app, `[try SwitchingTests/testFlickIsEnough 10]` one test or class so many times (with a picture in the log),
  for finding a fault cheaply. In use again since 1 January 2027, when its minutes began anew; a full run took 29 minutes that day. It has no GitHub token, so it publishes nothing.
- Bitrise is the second one since 30 December 2026: `bitrise.yml`, the same `ci/codemagic.sh`. Without a card it is 6 builds in all, and one that was
  cancelled counts too. One at a time: a second one started beside a running one was thrown away ("credits exhausted"). The 6 were used up on 30 December 2026. Pay-As-You-Go stays off.
- CircleCI is the third one, and the one to use: `.circleci/config.yml`, 30,000 free credits a month (the next one begins on 30 January 2027) at 200 a minute, so 150 minutes, no card. It has
  Xcode 26.6 and 27.3. Started by hand on branch and `what`: `all` builds the updater and a Tandem with it inside, `tandem` or `updater` one of them. A
  push starts nothing. First build 30 December 2026: `all` took 16 minutes (about 3,200 credits), every check passed. Its files are public by address (`output.circle-artifacts.com`).
- CircleCI was used up on 31 December 2026 (30,264 of 30,000). Looked at for more on that day, all by their own pages: Appcircle (no card seen, 20 builds a month of 30 minutes,
  Xcode 26.6; `ci/appcircle.sh`, not tried yet), Azure Pipelines (1,800 minutes, but only with an Azure subscription). Cirrus CI has closed.
- Tests: `ci/tests/main.swift` (rules) and `ci/harness` (the real Stage code over stand-in apps, driven by touches; from 4.3 on also the real list of apps).
  An app really running inside Tandem can only be tested on the phone.
- One simulator at a time: two started together on Codemagic's Mac weren't ready after 7 minutes (1 January 2027).
- Why an app ended on the phone: `pymobiledevice3 crash ls --mobdev2`, then the `LiveProcess-….ips` of that minute.

## Slate, the owner's keyboard, goes into every .ipa that is installed or released
- It is a project of its own (`D:/Development/Projects/Keyboard`) and lives in Tandem as the extension `com.kdt.livecontainer.Keyboard`. A Tandem
  installed without it takes the keyboard off the phone. So after the .ipa is checked, and before it is signed or installed:
  `D:/Development/Tools/pmd/Scripts/python.exe -X utf8 D:/Development/Projects/Keyboard/tools/into_tandem.py <Tandem.ipa> D:/Development/Projects/Keyboard/build/Keyboard.appex.zip <new name>.ipa`
- Good output says "whole", "the keyboard can be started" and "= 6 App IDs". Only the new file goes to the owner. The keyboard isn't built here.
- Public releases have it too, from the first one after 4.0.8 (the owner's decision, 28 December 2026). `ci/publish.sh` puts it in through
  `ci/with-slate.sh` and publishes nothing without it, so a release is made on this PC. README.md credits its word lists.
- The owner said on 30 December 2026 that Slate works great on the phone. 4.0.12 is the first public release with it; an update to 4.0.8 or older removes it.
- If the bundle ID or `Payload/LiveContainer.app` ever changes, the keyboard has to be rebuilt to match.

## The phone's log
`Documents/Tandem/tandem.log`, over Wi-Fi (try again if the phone isn't found):
`MSYS_NO_PATHCONV=1 D:/Development/Tools/pmd/Scripts/pymobiledevice3 apps pull --mobdev2 com.kdt.livecontainer.7938U8PBVR "Documents/Tandem/tandem.log" tandem.log`
Ask before deleting anything in the phone's container.

## Tandem's own updater (branch test/updater)
- SideStore's open code inside Tandem renews and updates from the phone, with the changed AltServer on this PC as the way back. Its parts:
  `Tweaks/TDUpdater.m` picks which updater is opened, `UpdaterRules.swift` and `UpdaterCopy.swift` fetch a newer one.
- It can be replaced without a new Tandem, because a new Tandem would need the sign-in that is broken: `updater.json` on `main` names a zip, its
  SHA-256 and build. The copy is signed on the phone like any app inside and lies in `Documents/SideStore/TandemUpdater`. Two starts that fail, and
  the one inside Tandem is used again. `settings` in the same file mends only what it tells Apple (`customAnisette…`).
- `ci/updater/build.sh` builds it (Bitrise's workflow `updater`): LiveContainer's SideStore at the commit in `ci/updater/version`, `changes.py` on top, and
  `as_library.py` makes the program loadable. `BUILD` counts up with each one offered. `into_app.py` puts the one `updater.json` names into Tandem.
- `TandemUpdates.swift` in it: "Refresh All Apps" installs newer versions too, other apps first, Tandem last because iOS closes it for that.
  SideStore ties itself to its own list (sidestore.io), so up to build 10 a public Tandem was never found. From build 11 on `TandemOffer.swift` reads
  altstore.json on `main`, and the .ipa is installed like one a person picked. The log says `[TandemUpdates] Tandem 4.0.12 is installed, 4.1.0 is there`.
- It signs with the certificate Tandem already has: `XPCClient.m` hands it over in memory, `changes.py` uses it when Apple still lists it. Otherwise
  the sign-in offers to cancel that one, and every app signed with it would stop opening.
- Tandem's shared data is in AltStore's group (`appGroupID` takes the one with an `Apps` folder). SideStore's own code drops that group at a renewal,
  which would cost the certificate and the shared apps, so `changes.py` keeps it. Look at this again whenever `CODE` is changed.
- Its own data is in `TandemUpdater/` in that group, never beside AltStore's: build 1 renamed AltStore's database at its first start on the phone
  (30 December 2026) and couldn't read it. Build 2 puts it back (`putAltStoreDatabaseBack`). It starts knowing no apps but Tandem: others have to be
  installed from their source in it once before it renews them.
- Extensions are always kept (`keepAll`): SideStore otherwise takes away those it doesn't know, and Slate is one.
- It reaches the phone's installer through WireGuard and `SideStore.conf`: LocalDevVPN was in no App Store on 30 December 2026.
- iOS 26.4 and later close the old (lockdown) way to an app on the phone itself: `Broken pipe`. It needs a RemotePairing file (`identifier`, `public_key`,
  `private_key`), made on this PC over the cable without a question on the phone (`com.apple.dt.remotepairingdeviced.lockdown`). Put into
  `Documents/SideStore/Documents/ALTPairingFile.mobiledevicepairing`, the updater takes it in at its next start. The PC's copy is in `build/pairing` (never online).
- WireGuard greets it again some 20 seconds after it was opened, so a renewal waits (`waitForWireGuard`).
- First renewal without the PC: 30 December 2026, 16:16, build 2, Tandem alone. Build 3 renews its parts as well (`useMainProfile`). What is on the phone:
  the profiles' dates over the cable (`MisagentService.copy_all`), never only what the updater shows.
- Without Wi-Fi (`TandemMobile.swift`, build 6): on mobile data iOS lets nothing new in to its installer, whatever the VPN; in Airplane Mode it does
  (seen on the phone, 30 December 2026). WireGuard stops in Airplane Mode, Clash Mi goes on: `ci/updater/clash-mi.yaml`.
  sing-box and Karing have taken the needed setting (`loopback_address`) out of their App Store versions. So: everything from Apple first, then Airplane Mode for
  the installing. "Refresh All Apps" comes back in between, so a shortcut can switch: refresh, Airplane Mode on, refresh, Airplane Mode off.
  Clash Mi is on only for the installing: with it on for the internet part, the sign-in helpers (anisette) timed out one after another.
  Proven with build 7 on 30 December 2026 on 5G: by hand at 18:00 (let in 15 s after it asked) and by a shortcut that started the updater
  anew at 18:04 (51 s in all), 8 of 8 profiles each time. The shortcut: refresh, refresh, Clash Mi on, wait 3, Airplane Mode on, wait 5, refresh, Airplane
  Mode off, Clash Mi off, WireGuard on. Without a VPN it doesn't work: on 127.0.0.1 and the tunnel's own address the call is taken, then hung up or left silent.
  The log says `[Tandem] mobile: ...` and `[Tandem] who answers, Wi-Fi off: ...`. Newer versions of apps wait for Wi-Fi.
- `MaintenanceManager.migrateDatabaseFiles` runs once per phone, not at every start. Builds 10 to 12 started `TandemTidy` and `TandemAsk` in it, so on the owner's
  phone neither ever ran: Update opened the updater and nothing else (31 December 2026). From build 13 on they are in `AppDelegate`. Every start says `[Tandem] update: looks, ...`.
- `TandemAsk.swift` (build 12, works from 13 on): opened by a person, it offers a newer Tandem with one tap. Tandem's Update button writes `TandemUpdater/wanted` in the
  app group and sends `io.github.seifonyx.tandem.update`: then it installs without asking. The daily run is only the backup (the owner, 30 December 2026).
- Up to 4.2.0 a look for updates belonged to the apps page: another page called it off, and leaving Tandem cut the updater's download. So the
  owner's phone had no updater 13 on 31 December 2026 and Update opened the old one again. From 4.2.1 on it goes on by itself, and Update waits for it (`UpdaterCopy.finish`).
  A copy can also be put there from the PC, as `Documents/SideStore/TandemUpdater/SideStoreApp.framework`: Tandem signs it at its next look.
- `TandemProgress.swift` (build 9): a panel with the five steps while an app is installed. iOS closes Tandem at the last one, so the updater writes
  `TandemUpdater/installing.json` in the app group and leaves two notifications (after 4 and 60 seconds). `WidgetShared/OwnInstall.swift` tells how it ended:
  each installation lies in a folder with a new name. Tandem says it above the apps, its widget (if there is one) by a notification. Confirmed on the phone with 4.0.12 on 30 December 2026 (not the widget's part).
- A green tile tapped while iOS replaces Tandem says `com.apple.extensionKit.errorDomain error 2` (once, 30 December 2026, 9:00 PM, install began 8:59:56). Likely
  because its helper is replaced too; two recorded taps afterwards, one with Tandem closed, worked. Look again if it comes without an update.
- `TandemTidy` (build 10, runs from 13 on): each installation of Tandem left its unpacked copy in the container's `tmp`, 690 MB by the evening of 30 December 2026.
- Installing a newer Tandem without Wi-Fi goes the same way as a renewal: `SendAppOperation` waits for Airplane Mode. The .ipa gets to the phone as a draft release
  (only seen when signed in to GitHub): the chat takes 30 MB at most.
- `TandemReport.swift` (build 10): writes `TandemUpdater/renewals.json` after each "Refresh All Apps" (when, whether it worked, why not), says so when nobody
  was looking, and plans a message 30 hours ahead that the next success moves. `RenewalView.swift` shows it above the apps (`Renewal.state`).
- `ALTAppGroups` in an app's Info.plist is how it finds the storage it shares with its widget (Setpoint). SideStore no longer writes it, build 4 does.
- `planWarnings`: iOS itself says when Tandem runs out, 2 days and 12 hours before. A renewal doesn't change the profile inside Tandem, so from
  4.0.10 on the day comes from the updater's `TandemUpdater/widget_data.json` in the app group when that one is later.
- Proven on the phone on 30 December 2026: a copy fetched, signed and opened by itself (builds 2 and 3), and at 16:32 all six parts of Tandem renewed
  at the first tap (build 3). At 16:50 Shortcuts renewed Tandem and Setpoint by itself (the updater had been opened 7 minutes before).
  Installing a newer Tandem: 4.0.11 on mobile data at 19:08, 4.0.12 on Wi-Fi at 20:59, both on 30 December 2026.
  4.1.1 on 31 December 2026 at 1:11 AM by the updater itself, no PC: updater 12 fetched, started 1:11:31, Tandem open again 1:12:17.
  The Update button of 4.1.1 is first used by the version after it. The daily run by Shortcuts, 5.5 hours after Tandem was last used: 31 December 2026,
  7:00, on Wi-Fi, 10 seconds in all, Tandem with its parts and Setpoint (log and the phone's own profiles).
  4.2.0 on 31 December 2026 at 18:08 by the Update button, the first time it did: 3 seconds after Tandem was opened the button was tapped, 71 seconds later 4.2.0 ran (updater 13).
- GitHub shows a new `updater.json` up to 5 minutes late: an updater offered just before Tandem is opened isn't seen until it is opened again.
- The PC's own signing tool: SideSign's CLI in Ubuntu, `~/updater/SideSign`, built with a stand-in for its emulator (`~/updater/AnisetteKit`).
- SideStore takes no contributions written by an AI: never open a pull request there.
