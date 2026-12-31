"""Looks at a finished updater: python3 check.py <zip> <build>"""
import plistlib, struct, sys, zipfile

path, build = sys.argv[1], int(sys.argv[2])
wrong, checks = [], 0


def check(what, right):
    global checks
    checks += 1
    if not right: wrong.append(what)


with zipfile.ZipFile(path) as file:
    names = file.namelist()
    root = "SideStoreApp.framework/"
    check("the zip is whole", file.testzip() is None)
    check("everything is in one folder", all(name.startswith(root) and ".." not in name for name in names))
    check("no links", not any((entry.external_attr >> 28) == 0xA for entry in file.infolist()))
    check("its build", plistlib.loads(file.read(root + "TDUpdater.plist")).get("build") == build)
    info = plistlib.loads(file.read(root + "Info.plist"))
    check("it is SideStore", info.get("CFBundleExecutable") == "SideStore")
    check("LiveContainer's settings for it", "LCAppInfo.plist" in {name[len(root):] for name in names})
    check("no extensions", not any(".appex/" in name for name in names))
    program = file.read(root + "SideStore")
    magic, processor, _, kind = struct.unpack_from("<4I", program)
    check("a library for iPhones", (magic, processor, kind) == (0xFEEDFACF, 0x0100000C, 6))
    check("its data is apart from AltStore's", b"[Tandem] AltStore's database has its own name again" in program)
    check("the parts inside Tandem are renewed", b"[Tandem] parts inside that are renewed too: " in program)
    check("it waits for WireGuard", b"[Tandem] waited " in program)
    check("without Wi-Fi it waits for Airplane Mode", b"[Tandem] mobile: everything is ready, now it needs Airplane Mode" in program)
    check("it tries the phone's own address", b"[Tandem] directly, " in program and b"attemptPairVerify" in program)
    check("a shortcut is told what really happened", b"Your apps are renewed. Airplane Mode can go off." in program)
    check("it shows how far an installation is", b"[Tandem] progress: " in program and b"TandemUpdater/installing.json" in program)
    # Swift puts texts of up to 15 characters into the code itself, where they can't be found: only look for longer ones
    check("it takes away what earlier installations left", b" leftovers of earlier installations taken away" in program)
    check("it writes down how a renewal ended", b"[Tandem] report: " in program and b"TandemUpdater/renewals.json" in program)
    check("it finds a newer Tandem", b"https://raw.githubusercontent.com/Seifonyx/Tandem/main/altstore.json" in program and b" is loaded and whole, it is installed now" in program)
    check("it offers a newer Tandem when it is opened", b"TandemUpdater/wanted" in program and b"io.github.seifonyx.tandem.update" in program and b"[Tandem] update: " in program)
    check("it says at every start whether a newer Tandem was asked for", b"[Tandem] update: looks, " in program)
    check("it tries on mobile data", b"[Tandem] without Wi-Fi: " in program and b"[Tandem] who answers, Wi-Fi " in program)
    check("an app is told the name of its shared storage", b"[Tandem] shared storage of " in program)
    print(f"SideStore {info.get('CFBundleShortVersionString')}, iOS {info.get('MinimumOSVersion')} and later, {len(names)} files, {len(program) // 1024} KB program")
print(f"updater checks: {checks - len(wrong)} of {checks} right -- {'FAIL' if wrong else 'PASS'}")
for what in wrong: print("  wrong:", what)
sys.exit(1 if wrong else 0)
