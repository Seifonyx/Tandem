"""Tandem's changes to SideStore's code. Each must fit exactly once: a newer version of the code that differs stops the build."""
import pathlib, sys

INTENT = "AltStore/Intents/App Intents/RefreshAllAppsIntent.swift"

CHANGES = [
    # A sign-in that Apple refuses is tried 6 times at most, not 40: more could get the person's Apple account locked.
    ("Dependencies/SideSign/Sources/Anisette/SignInFailover.swift",
     "public static let identitiesPerServer = 20", "public static let identitiesPerServer = 3"),
    # Newer versions are installed with the renewal (TandemUpdates.swift): the other apps first, Tandem itself last.
    (INTENT,
     """        let installedApps = await context.perform { InstalledApp.fetchAppsForRefreshingAll(in: context) }
""",
     """        await TandemUpdates.look()
        let updated = await TandemUpdates.install(tandem: false)
        let tandemWaits = await TandemUpdates.isWaiting()
        let installedApps = await context.perform {
            InstalledApp.fetchAppsForRefreshingAll(in: context).filter {
                !updated.contains($0.bundleIdentifier) && !(tandemWaits && $0.bundleIdentifier == StoreApp.altstoreAppID)
            }
        }
        if tandemWaits
        {
            // one that fails must not keep Tandem from getting its own
            var fault: Error?
            if !installedApps.isEmpty { do { try await self.renew(installedApps) } catch { fault = error } }
            if await TandemUpdates.install(tandem: true).isEmpty
            {
                // the newer one couldn't be installed: the one that is there is renewed
                let own = await context.perform { InstalledApp.fetchAltStore(in: context).map { [$0] } ?? [] }
                try await self.renew(own)
            }
            if let fault { throw fault }
            return
        }
        guard !(installedApps.isEmpty && !updated.isEmpty) else { return }
        try await self.renew(installedApps)
    }

    func renew(_ installedApps: [InstalledApp]) async throws
    {
"""),
]

root = pathlib.Path(sys.argv[1])
for name, before, after in CHANGES:
    path = root / name
    text = path.read_text(encoding="utf-8").replace("\r\n", "\n")
    if text.count(before) != 1: sys.exit(f"{name}: found {text.count(before)} times: {before}")
    path.write_text(text.replace(before, after), encoding="utf-8")
    print(f"changed {name}")
with open(root / INTENT, "a", encoding="utf-8") as file: file.write((pathlib.Path(__file__).parent / "TandemUpdates.swift").read_text(encoding="utf-8"))
print("added TandemUpdates")
