#!/usr/bin/env python3
"""Render a `kyverno apply -p` report for humans.

Reads the report (YAML) on stdin. Groups issues by resource, sorts by severity,
wraps text to the terminal and splits the WHAT / WHY / FIX / NOTE / DOCS parts
of each message (static multi-line messages and dynamic one-line `A | B | C`
messages alike).

Usage: kyverno apply ... -p | format-report.py [--brief] [--policies DIR]
Exit status: 1 if any rule failed or errored, else 0.
Env: NO_COLOR disables colour, FORCE_COLOR enables it when piped.
"""
import argparse
import glob
import os
import re
import shutil
import signal
import sys
import textwrap

import yaml

SEVERITY_ORDER = {"critical": 0, "high": 1, "medium": 2, "low": 3}
PART_RE = re.compile(r"(?:^|\s\|\s|\n)(WHAT|WHY|FIX|NOTE|DOCS):\s*")
LABELS = {"WHAT": "What", "WHY": "Why", "FIX": "Fix", "NOTE": "Note", "DOCS": "Docs"}


def colour_enabled():
    if os.environ.get("NO_COLOR"):
        return False
    return bool(os.environ.get("FORCE_COLOR")) or sys.stdout.isatty()


USE_COLOUR = colour_enabled()


def paint(text, *codes):
    return f"\033[{';'.join(codes)}m{text}\033[0m" if USE_COLOUR and codes else text


SEV_STYLE = {"critical": ("1", "97", "41"), "high": ("1", "31"), "medium": ("1", "33"), "low": ("1", "34")}


def parse_message(message):
    """-> list of (LABEL, text). Falls back to a single WHAT for plain messages."""
    pieces = PART_RE.split(message.strip())
    if len(pieces) == 1:
        return [("WHAT", " ".join(message.split()))]
    return [(pieces[i], " ".join(pieces[i + 1].split())) for i in range(1, len(pieces) - 1, 2)]


def load_policy_info(policy_dir):
    """policy name -> (title, blocks?)"""
    info = {}
    for path in glob.glob(os.path.join(policy_dir, "**", "*.yaml"), recursive=True):
        try:
            doc = yaml.safe_load(open(path))
        except Exception:
            continue
        if not isinstance(doc, dict) or "metadata" not in doc:
            continue
        name = doc["metadata"].get("name")
        title = (doc["metadata"].get("annotations") or {}).get("policies.kyverno.io/title", name)
        actions = (doc.get("spec") or {}).get("validationActions") or []
        info[name] = (title, "Deny" in actions)
    return info


def resource_label(res):
    ns = res.get("namespace")
    return f"{ns + '/' if ns else ''}{res.get('kind', '?')}/{res.get('name', '?')}"


def wrap(prefix, text, width, indent):
    return textwrap.fill(text, width=width, initial_indent=prefix,
                         subsequent_indent=" " * indent, break_long_words=False, break_on_hyphens=False)


def main():
    signal.signal(signal.SIGPIPE, signal.SIG_DFL)  # `| head` should not traceback
    ap = argparse.ArgumentParser()
    ap.add_argument("--brief", action="store_true", help="one line per issue")
    ap.add_argument("--policies", default=os.path.join(os.path.dirname(__file__), "..", "policies"))
    args = ap.parse_args()

    raw = sys.stdin.read()
    start = raw.find("apiVersion:")
    report = yaml.safe_load(raw[start:]) if start >= 0 else None
    if not isinstance(report, dict) or "results" not in report:
        sys.stdout.write(raw)  # not a report (e.g. a load error): show it untouched
        return 1

    info = load_policy_info(args.policies)
    width = max(60, min(shutil.get_terminal_size((100, 24)).columns, 110))
    results = report["results"] or []
    policies = {r["policy"] for r in results}
    resources = {resource_label(x) for r in results for x in r.get("resources", [])}

    by_resource = {}
    for r in results:
        if r["result"] in ("fail", "error", "warn"):
            for res in r.get("resources", []):
                by_resource.setdefault(resource_label(res), []).append(r)

    if not by_resource:
        print(paint("✓ No issues found", "1", "32") +
              f" ({len(policies)} policies × {len(resources)} resources)")
        return 0

    sev_counts = {}
    blocked = 0
    for items in by_resource.values():
        for r in items:
            sev_counts[r.get("severity", "medium")] = sev_counts.get(r.get("severity", "medium"), 0) + 1
            blocked += bool(info.get(r["policy"], ("", False))[1]) and r["result"] == "fail"
    total = sum(sev_counts.values())
    parts = [f"{sev_counts[s]} {s}" for s in SEVERITY_ORDER if s in sev_counts]
    print(paint(f"{total} issue{'s' if total != 1 else ''}", "1") + f" in {len(by_resource)} "
          f"resource{'s' if len(by_resource) != 1 else ''}  ·  " + ", ".join(parts) +
          (paint(f"  ·  {blocked} would be BLOCKED", "1", "31") if blocked else ""))

    def sort_key(r):
        return (SEVERITY_ORDER.get(r.get("severity", "medium"), 9), r["policy"])

    for label in sorted(by_resource, key=lambda k: (-len(by_resource[k]), k)):
        items = sorted(by_resource[label], key=sort_key)
        print()
        print(paint(label, "1", "4") + paint(f"   {len(items)} issue{'s' if len(items) != 1 else ''}", "2"))
        for r in items:
            sev = r.get("severity", "medium")
            title, blocks = info.get(r["policy"], (r["policy"], False))
            badge = paint(f"{sev.upper():<6}", *SEV_STYLE.get(sev, ("1",)))
            tag_plain, tag_style = "", ()
            if blocks and r["result"] == "fail":
                tag_plain, tag_style = " BLOCKED", ("1", "31")
            elif r["result"] == "error":
                tag_plain, tag_style = " ERROR", ("1", "35")
            tag = paint(tag_plain, *tag_style) if tag_plain else ""
            parts = parse_message(r.get("message", ""))
            if args.brief:
                what = next((t for k, t in parts if k == "WHAT"), "")
                plain = f"  {sev.upper():<6} {r['policy']}{tag_plain}  "
                lines = textwrap.wrap(what, max(30, width - len(plain)), break_long_words=False) or [""]
                head = f"  {badge} {paint(r['policy'], '1')}{tag}  "
                print(head + lines[0])
                for line in lines[1:]:
                    print(" " * len(plain) + line)
                continue
            print(f"  {badge} {paint(title, '1')}{tag}  {paint(r['policy'], '2')}")
            for key, text in parts:
                style = ("2",) if key == "DOCS" else (("1", "32") if key == "FIX" else ())
                head = paint(f"{LABELS[key]:<5}", *(("1",) + style[-1:] if style and key != 'DOCS' else style))
                body = wrap("", text, width - 14, 0)
                lines = body.split("\n")
                print(f"      {head} {paint(lines[0], *(('2',) if key == 'DOCS' else ()))}")
                for line in lines[1:]:
                    print(f"      {'':<5} {paint(line, *(('2',) if key == 'DOCS' else ()))}")
            print()
    return 1


if __name__ == "__main__":
    sys.exit(main())
