#!/usr/bin/env python3
"""Tandem's AltStore/SideStore source.
    python3 ci/altstore.py notes <version>                              that version's lines in WhatsNew.md
    python3 ci/altstore.py source <build> <version> <ipa> <old source>  the source with this build in it, printed
AltStore only installs an app whose source lists every permission it has: those are read from the real .ipa by
ci/check-ipa.py (permissions.json beside it)."""
import datetime, hashlib, json, os, re, sys

REPO = "https://github.com/Seifonyx/Tandem"
RAW = "https://raw.githubusercontent.com/Seifonyx/Tandem/main/"
ICON = RAW + "screenshots/AppIcon1024.png"
ABOUT = ("Opens several apps at once, each filling the screen, and switches between them without stopping any of them.\n\n"
         "Tandem is built on LiveContainer by the LiveContainer team, and installs in its place: the apps in it stay.")


def notes(version):
    on, lines = False, []
    for line in open("WhatsNew.md", encoding="utf-8"):
        heading = re.match(r"^##\s*(\S+)", line)
        if heading:
            on = heading.group(1) == version
        elif on and line.strip():
            lines.append(line.rstrip())
    return "\n".join(lines) or "- Improvements and fixes."


def source(build, version, ipa, old):
    try:
        previous = json.load(open(old, encoding="utf-8"))["apps"][0]["versions"]
    except (OSError, ValueError, KeyError, IndexError):
        previous = []
    entry = {
        "version": version, "buildVersion": version,
        "date": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "localizedDescription": re.sub(r"(?m)^- ", "• ", notes(version)) + "\n\nBuild " + build,
        "downloadURL": REPO + "/releases/download/v" + version + "/Tandem.ipa",
        "size": os.path.getsize(ipa), "sha256": hashlib.sha256(open(ipa, "rb").read()).hexdigest(), "minOSVersion": "15.0",
    }
    permissions = json.load(open(os.path.join(os.path.dirname(ipa), "permissions.json"), encoding="utf-8"))
    return {
        "name": "Tandem", "identifier": "io.github.seifonyx.tandem.source", "website": REPO,
        "subtitle": "Several apps at once, side by side", "iconURL": ICON, "tintColor": "1C2333",
        "apps": [{
            "name": "Tandem", "bundleIdentifier": "com.kdt.livecontainer", "developerName": "Seifonyx, LiveContainer team",
            "subtitle": "Several apps at once", "localizedDescription": ABOUT, "iconURL": ICON, "tintColor": "1C2333",
            "category": "utilities", "versions": [entry] + [v for v in previous if v.get("version") != version][:15],
            "appPermissions": permissions,
        }],
        "news": [],
    }


if sys.argv[1] == "notes":
    print(notes(sys.argv[2]))
else:
    json.dump(source(*sys.argv[2:6]), sys.stdout, indent=2, ensure_ascii=False)
    print()
