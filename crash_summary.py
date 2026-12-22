"""Print the useful parts of an iOS .ips crash report: crash_summary.py <file>"""
import json
import sys

text = open(sys.argv[1], encoding="utf8").read()
head, body = text.split("\n", 1)
report = json.loads(body)
print("app:", json.loads(head).get("app_version"), "| os:", report.get("osVersion", {}).get("train"))
for key in ("exception", "termination", "asi", "vmRegionInfo", "lastExceptionBacktrace"):
    if key in report and key != "lastExceptionBacktrace":
        print(f"{key}:", json.dumps(report[key])[:900])
images = report.get("usedImages", [])


def frames(items, limit=22):
    for frame in items[:limit]:
        image = images[frame["imageIndex"]] if frame.get("imageIndex", -1) < len(images) else {}
        print("   ", image.get("name", "?"), frame.get("symbol", hex(frame.get("imageOffset", 0))),
              "+", frame.get("symbolLocation", ""))


if report.get("lastExceptionBacktrace"):
    print("exception backtrace:")
    frames(report["lastExceptionBacktrace"])
for thread in report.get("threads", []):
    if thread.get("triggered"):
        print("crashed thread:", thread.get("name") or thread.get("queue"))
        frames(thread["frames"])
