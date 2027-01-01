# How Tandem works, for the apps inside it

For whoever builds or changes an app that runs in Tandem: what it does for the app, what the app must do, and what can't work.
Checked against Tandem 4.4.0's code on 1 January 2027. Tandem's own notes are in `AGENTS.md`; when they and this differ, the code decides.
A change in Tandem that an app can notice is written here in the same commit.

## What Tandem is
- An iPhone app, a fork of LiveContainer. Apps are installed into it as unsigned .ipa files; Tandem signs them with its own certificate. They need no App ID,
  and don't count towards the three apps of a free Apple account.
- Each open app is a process of its own and fills the screen. Several are open at once. A small handle at the edge of the screen switches between them.
- iOS knows only Tandem. An app inside has its own bundle ID and its own files, but to iOS it is a part of Tandem.
- Tandem renews its signature every day by a shortcut. An app inside needs no renewal of its own and no AltStore.

## New versions: the person taps Update in Tandem, or does nothing
- Above the list of apps Tandem shows "Updates": each app with a newer version has an **Update** button, and there is **Update all** when there are several.
- It also installs them by itself (Settings, "Update apps automatically", on from the start): on Wi-Fi only. It looks when Tandem comes on screen, once an hour at
  most, and from 4.4 on also right after the daily renewal in the morning.
- An open app is never replaced. Its turn comes a few seconds after it is closed. In the morning one that waited untouched for an hour and plays nothing is ended for it.
- The app's files and settings stay. If anything fails, the old version is put back.
- So tell the owner: "close the app, then tap **Update** in Tandem, or wait". Never send them through AltStore, a computer, or a new install for a new version.
- An app needs no updater of its own. It can't replace itself while it is open; at most it may say that a newer version is out.

### What a release needs so that Tandem finds it
Tandem reads the newest 30 releases of the app's GitHub project, without signing in. So:
1. The project is public, and the release isn't a draft.
2. The release has the **.ipa** attached, and only one. With several, one must be called exactly like the app.
3. The tag holds the version, and it goes up: `v0.3.0`, `build-17`, `ios-v1.2`. Everything from the first digit on is the version. A tag without a digit, like `latest`, is skipped.
4. The **bundle ID never changes**. Another one is a different app, and the update is refused.
5. The release is a full one. A **pre-release** is only seen where "Test versions too" is on for that app.
6. `CFBundleShortVersionString` is the same version as in the tag. An app installed from a file is recognised by it.

An app can be updated by some of its files instead: a release without .ipa but with `.dylib` files of the same names as the app's (Vesper does that).
An AltStore source (JSON) works as well: one entry for the bundle ID, the newest version first.

### The first time
- Tandem, **+**, "Install from URL", and the .ipa's address: `https://github.com/<owner>/<project>/releases/download/v<version>/<App>.ipa`.
  `livecontainer://install?url=<address, percent-encoded>` does the same from a link.
- Installed from such an address, Tandem remembers the project by itself and updates from it from then on. That is why to hand out this address and not a file.
- Installed from a file it has no link: "Needs a link to update by itself" stands above the apps. Settings, "Where apps update from" takes the project's address.

## What an app is told, and what not
- **It doesn't hear that it was left.** iOS keeps saying that it is in the foreground, whether another app inside is on screen or Tandem itself was left.
  Nothing may depend on `didEnterBackground`, `willEnterForeground` or `scenePhase`: save as you go, and again every few seconds.
- Tandem says it instead, with two Darwin notifications (no content): `io.github.seifonyx.tandem.left` when Tandem goes off the screen, and
  `io.github.seifonyx.tandem.back` when it is there again. A paused app may get the first one only when it runs again, so look at the clock too.
- **Behind another app** inside Tandem it goes on running at full speed, and that costs battery. Whether it is there: `.tandem-state` in the app's home folder
  (`NSHomeDirectory()`), a page of memory laid out as in `LiveContainer/Tweaks/TDAppState.h`; `hidden` is 1 then. Read it, never write to it.
- The owner can have an app rest while it is hidden (Settings, Battery): it stops 30 seconds later unless it plays, and goes on afterwards. Only then
  its scene really goes to the background, so the usual calls may come.
- When Tandem is left, iOS pauses what doesn't play sound. A connection is dead afterwards: notice the silence and connect anew.
- iOS may end a paused app at any time, without a word. Its card stays in Tandem and the app opens afresh. So it must come back where it was.
- Whether it runs in Tandem: the environment has `LC_HOME_PATH`.

## What works
- Files and settings (`UserDefaults`), databases, the keychain (its own, apart from other apps').
- The network, also the local one and plain http. Found by Bonjour are only the kinds in `LiveProcess/Info.plist`; any address can be called directly.
- Sound in the background, with the player on the lock screen: a tap on it opens Tandem with that app.
- Camera, microphone, photos, location, Face ID, Bluetooth, calendars, reminders, contacts, motion, speech and Siri have their permission text. iOS asks in Tandem's
  name, and the answer counts for all apps inside. The app's own text isn't shown. What needs a permission still has to be tried on the phone once.
- Local notifications. If iOS never asks for them, "Fix Local Notifications" in the app's settings in Tandem helps; "Fix File Picker" does for choosing files.
- 120 pictures a second, with `CADisableMinimumFrameDurationOnPhone` in the app's own Info.plist.
- Picture in picture of the whole app, from the switcher.

## What can't work inside
- Push notifications from a server.
- Extensions of its own: widgets, keyboards, share sheets, Live Activities from a widget extension. iOS only knows those of apps it installed itself.
- Its own kind of link (`myapp://`), and links of its website opening the app. From outside use
  `livecontainer://livecontainer-launch?bundle-name=<folder>.app&open-url=<the link, base64>`; the app gets that link as usual. The app itself can open its own links.
- Refreshes planned with `BGTaskScheduler`: iOS has never given even Tandem one. A long task the person started (`BGContinuedProcessingTask`, iOS 26) has a switch
  in the app's settings in Tandem, which fixes its name; not tried here yet.
- iCloud, Apple Pay, Sign in with Apple and everything else that needs an entitlement of its own.
- Alarms of iOS (AlarmKit): the text iOS wants for them is only in Tandem itself.

## Widget, for free
iOS shows only Tandem's widget, and the owner picks the app in it. By itself it shows what the app plays, its Home Screen shortcuts, its badge and its local notifications.
An app can have a face of its own: it writes `Library/Application Support/TandemWidget.json` in its home folder, and Tandem draws it. Everything in it is optional:

```json
{ "title": "Today", "text": "3 lessons left", "note": "{alert|Nothing new}", "icon": "book", "color": "#3a4660",
  "buttons": [{ "title": "Start", "icon": "play.fill", "action": "shortcut:start" }], "tap": "url:myapp://today" }
```

More fields: `cover`, `piece`, `progress`, `controls` (true or false). Texts can hold `{song}`, `{artist}`, `{album}`, `{badge}`, `{alert}`, `{alertText}`, `{app}`.
An `action` is `play`, `toggle`, `next`, `previous`, `shortcut:<its type>` or `url:<a link for the app>`; anything else opens the app. The file may have 64 KB. The fields are in `WidgetShared/WidgetRules.swift`.

## Backup
Tandem's weekly backup takes the app's files, settings and keychain. What the app can load again belongs in `Library/Caches`, or marked as not for backups (`isExcludedFromBackup`).

## Looking for a fault
- What Tandem did with an app is in `Documents/Tandem/tandem.log` in Tandem's container: opened, ended, updated, and why an update didn't work. `AGENTS.md` has the command.
- Nothing is fixed until the owner saw it on the phone or a log proves it: a simulator runs the app without Tandem, so none of the above shows there.
- A fault in Tandem itself is mended in the Tandem project, not worked around in the app.

## The apps of this owner
| App | Updates from |
|---|---|
| Vesper | `Seifonyx/Vesper`, its `.dylib` files only. It can also update itself |
| TagLens | `Seifonyx/TagLens` |
| Reach | `Seifonyx/Reach`, by its first install from there |
| Websites added with + | nothing to do: renewed with Tandem |
| Slate, the keyboard | not an app inside: a part of Tandem's own .ipa, and only comes with a new Tandem |
| Setpoint | installed on its own beside Tandem, because its widget needs that. The updater in Tandem renews it |

Any other app gets there by the first install above.
