#!/usr/bin/env python3
"""Checks that Tandem.ipa has everything it needs to install over LiveContainer and open several apps at once.
    python3 ci/check-ipa.py Tandem.ipa
Also writes permissions.json beside it (the entitlements and privacy texts AltStore wants listed in the source)."""
import json, os, plistlib, re, subprocess, sys, tempfile, zipfile

ipa = sys.argv[1]
checks, wrong = 0, []


def check(what, ok):
    global checks
    checks += 1
    if not ok:
        wrong.append(what)


with tempfile.TemporaryDirectory() as tmp:
    subprocess.run(["unzip", "-q", ipa, "-d", tmp], check=True)
    app = os.path.join(tmp, "Payload", "LiveContainer.app")
    info = plistlib.load(open(os.path.join(app, "Info.plist"), "rb"))
    print("bundle", info["CFBundleIdentifier"], "version", info["CFBundleShortVersionString"], "name", info["CFBundleDisplayName"])
    # the same ID as LiveContainer: it installs in its place and the apps in it stay
    check("the app's ID is com.kdt.livecontainer (is %s)" % info["CFBundleIdentifier"], info["CFBundleIdentifier"] == "com.kdt.livecontainer")
    check("the app is called Tandem", info["CFBundleDisplayName"] == "Tandem")
    check("the app keeps the livecontainer:// address", any("livecontainer" in t.get("CFBundleURLSchemes", []) for t in info["CFBundleURLTypes"]))
    check("the app can play in the background", "audio" in info["UIBackgroundModes"])
    check("iOS may wake it to update apps", "processing" in info["UIBackgroundModes"]
          and "io.github.seifonyx.tandem.updates" in info["BGTaskSchedulerPermittedIdentifiers"])
    entitlements, privacy = set(), {}
    parts = [app] + [os.path.join(app, "PlugIns", p) for p in sorted(os.listdir(os.path.join(app, "PlugIns")))]
    for part in parts:
        name = os.path.basename(part)
        plist = plistlib.load(open(os.path.join(part, "Info.plist"), "rb"))
        for key, value in plist.items():
            if key.endswith("UsageDescription") and isinstance(value, str):
                privacy.setdefault(key, value)
        out = subprocess.run(["codesign", "-d", "--entitlements", "-", "--xml", part], capture_output=True).stdout
        signed = plistlib.loads(out) if out else {}
        print(name, len(signed), "entitlements")
        check("%s has LiveContainer's app group" % name, bool(signed.get("com.apple.security.application-groups")))
        check("%s has the version of the app" % name, plist["CFBundleShortVersionString"] == info["CFBundleShortVersionString"])
        entitlements |= set(signed)
        if name == "LiveProcess.appex":
            check("apps in it can play in the background", "audio" in plist["UIBackgroundModes"])
            check("LiveProcess is the app's extension", plist["CFBundleIdentifier"] == "com.kdt.livecontainer.LiveProcess")
    check("LiveProcess.appex, which each open app runs in, is there", any(p.endswith("LiveProcess.appex") for p in parts))
    for framework in ("LiveContainerSwiftUI", "LiveContainerShared", "TweakLoader", "ZSign", "CydiaSubstrate"):
        found = any(framework in n for n in zipfile.ZipFile(ipa).namelist())
        if framework == "ZSign":
            print("ZSign in the app:", found)  # Vesper's updater looks for it; upstream has moved to another signer
            continue
        check("%s is in the app" % framework, found)
    shared = open(os.path.join(app, "Frameworks", "LiveContainerShared.framework", "LiveContainerShared"), "rb").read()
    check("open apps let iOS pause them with a file locked", b"io.github.seifonyx.tandem.guard" in shared and b"can-suspend-locked" in shared)
    site = os.path.join(app, "Website.zip")
    check("the app for websites is there", os.path.exists(site))
    if os.path.exists(site):
        with zipfile.ZipFile(site) as z:
            inside = plistlib.loads(z.read("Payload/Website.app/Info.plist"))
            check("it is a complete app", inside["CFBundleExecutable"] == "Website" and z.read("Payload/Website.app/Website")[:4] == b"\xcf\xfa\xed\xfe")
    entitlements -= {"application-identifier", "com.apple.developer.team-identifier"}
    json.dump({"entitlements": sorted(entitlements), "privacy": privacy},
              open(os.path.join(os.path.dirname(os.path.abspath(ipa)), "permissions.json"), "w"), indent=2)

print("biggest: " + ", ".join("%s %d KB" % (i.filename.split(".app/", 1)[-1], i.compress_size // 1024)
                              for i in sorted(zipfile.ZipFile(ipa).infolist(), key=lambda i: -i.compress_size)[:14]))
print("ipa checks: %d of %d right -- %s" % (checks - len(wrong), checks, "FAIL" if wrong else "PASS"))
for w in wrong:
    print("  wrong:", w)
