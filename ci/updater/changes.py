"""Tandem's changes to SideStore's code. Each must fit exactly once: a newer version of the code that differs stops the build."""
import pathlib, sys

CHANGES = [
    # A sign-in that Apple refuses is tried 6 times at most, not 40: more could get the person's Apple account locked.
    ("Dependencies/SideSign/Sources/Anisette/SignInFailover.swift",
     "public static let identitiesPerServer = 20", "public static let identitiesPerServer = 3"),
]

root = pathlib.Path(sys.argv[1])
for name, before, after in CHANGES:
    path = root / name
    text = path.read_text(encoding="utf-8")
    if text.count(before) != 1: sys.exit(f"{name}: found {text.count(before)} times: {before}")
    path.write_text(text.replace(before, after), encoding="utf-8")
    print(f"changed {name}")
