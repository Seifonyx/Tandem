#!/usr/bin/env python3
"""Puts the pictures the tests took on the commit, small, as check runs "pictures" (a run's own files can only be
fetched once its job ends, and the keeper's lasts for hours). Each line of their text is <test>/<name> <base64 JPEG>.
    python3 ci/pictures.py build/out/shots <repo> <sha>
"""
import base64, json, os, subprocess, sys, tempfile

folder, repo, sha = sys.argv[1:4]
try:
    tests = json.load(open(os.path.join(folder, "manifest.json"), encoding="utf-8"))
except (OSError, ValueError):
    sys.exit("no pictures")
found = []
for test in tests:
    for one in test.get("attachments", []):
        name = one.get("exportedFileName", "")
        if name.lower().endswith((".png", ".jpg", ".jpeg", ".heic")):
            label = test.get("testIdentifier", "?").split("/")[-1].strip("()") + "/" + one.get("suggestedHumanReadableName", name)
            # those of a test that failed first
            found.append((not one.get("isAssociatedWithFailure", False), "no way" not in label, label.replace(" ", "_"), os.path.join(folder, name)))
texts = [""]
with tempfile.TemporaryDirectory() as small:
    for i, (_, _, label, path) in enumerate(sorted(found)):
        out = os.path.join(small, "%d.jpg" % i)
        subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "35", "-Z", "760", path, "--out", out], capture_output=True, timeout=30)
        if not os.path.exists(out):
            continue
        line = label + " " + base64.b64encode(open(out, "rb").read()).decode() + "\n"
        if len(line) > 60000:
            continue
        if len(texts[-1]) + len(line) > 60000:
            texts.append("")
        texts[-1] += line
for text in [t for t in texts if t][:8]:
    body = {"name": "pictures", "head_sha": sha, "status": "completed", "conclusion": "neutral",
            "output": {"title": "pictures", "summary": "%d of the tests' pictures" % text.count("\n"), "text": text}}
    subprocess.run(["gh", "api", "-X", "POST", "repos/%s/check-runs" % repo, "--input", "-"], input=json.dumps(body), text=True, stdout=subprocess.DEVNULL, timeout=60)
