"""Puts the updater into Tandem before it is packed, the way LiveContainer packs its "LiveContainer+SideStore" (.github/build_github.sh).
    python3 ci/updater/into_app.py <LiveContainer.app> <updater.json>
The updater is the one updater.json names, so a new Tandem always has the newest. Its SHA-256 has to be right.
"""
import hashlib, io, json, pathlib, plistlib, shutil, sys, time, urllib.request, zipfile

app, offer = pathlib.Path(sys.argv[1]), json.loads(pathlib.Path(sys.argv[2]).read_text(encoding="utf-8"))
if not (app / "Frameworks/SideStoreSupport.framework").is_dir(): sys.exit("LiveContainer's part for the updater isn't in the app")

data = None
for attempt in range(3):
    try:
        with urllib.request.urlopen(offer["url"], timeout=60) as answer: data = answer.read()
        break
    except OSError as error:
        print("download:", error); time.sleep(3)
if data is None or hashlib.sha256(data).hexdigest() != offer["sha256"].lower(): sys.exit("the updater isn't the one updater.json names")
with zipfile.ZipFile(io.BytesIO(data)) as file:
    if not all(name.startswith("SideStoreApp.framework/") and ".." not in name for name in file.namelist()): sys.exit("the updater's zip is wrong")
    file.extractall(app / "Frameworks")
updater = app / "Frameworks/SideStoreApp.framework"
(updater / "SideStore").chmod(0o755)
if plistlib.loads((updater / "TDUpdater.plist").read_bytes())["build"] != offer["build"]: sys.exit("the updater has another build")

place = app / "Info.plist"
info = plistlib.loads(place.read_bytes())
info["ALTAppGroups"] = ["group.com.SideStore.SideStore"]
types = info.setdefault("CFBundleURLTypes", [])
known = {scheme for one in types for scheme in one.get("CFBundleURLSchemes", [])}
for name, scheme in (("sidestoreurlscheme", "sidestore"), ("sidestorebackupurlscheme", "sidestore-com.kdt.livecontainer")):
    if scheme not in known: types.append({"CFBundleURLName": "com.kdt.livecontainer." + name, "CFBundleURLSchemes": [scheme]})
for key in ("INIntentsSupported", "NSUserActivityTypes"):
    info[key] = list(dict.fromkeys(info.get(key, []) + ["RefreshAllIntent", "ViewAppIntent"]))
place.write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))

# the way into the updater from iOS's own settings, for a Tandem that doesn't open any more
place = app / "Settings.bundle/Root.plist"
settings = plistlib.loads(place.read_bytes())
if not any(one.get("Key") == "LCOpenSideStore" for one in settings["PreferenceSpecifiers"]):
    settings["PreferenceSpecifiers"].append({"Type": "PSToggleSwitchSpecifier", "Title": "Open the updater", "Key": "LCOpenSideStore", "DefaultValue": False})
place.write_bytes(plistlib.dumps(settings))

# "Refresh All Apps" in Shortcuts
for name in ("Intents.intentdefinition", "ViewApp.intentdefinition"): shutil.copy(updater / name, app / name)
actions = app / "Metadata.appintents"
if actions.exists(): sys.exit("the app has actions for Shortcuts of its own now: the two have to be put together")
shutil.copytree(updater / "Metadata.appintents", actions)
place = actions / "extract.actionsdata"
text = place.read_text(encoding="utf-8")
for before, after in (("9SideStore20RefreshAllAppsIntentV", "16SideStoreSupport20RefreshAllAppsIntentV"),
                      ("9SideStore26RefreshAllAppsWidgetIntentV", "16SideStoreSupport26RefreshAllAppsWidgetIntentV")):
    if before not in text: sys.exit(f"{before} isn't in the updater any more")
    text = text.replace(before, after)
place.write_text(text, encoding="utf-8")
print(f"the updater, build {offer['build']}, is in the app")
