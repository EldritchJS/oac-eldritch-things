#!/usr/bin/env python3
"""Regenerate the generated part of ../EXCEPTIONS.md.

Usage: tests/exceptions-register.py /path/to/oac-apps

Reads the sources that hold exceptions (the tailored profiles in oac-apps and
the *-accepted.txt lists here) and rewrites what sits between the GENERATED
markers in EXCEPTIONS.md. The POA&M section and the prose around it are written
by hand. Run it after changing any source, so the register cannot drift.
"""
import collections, glob, os, re, sys
import yaml

here = os.path.dirname(os.path.abspath(__file__))
doc = os.path.join(here, "..", "EXCEPTIONS.md")
apps = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/oat/oac-apps")
B, E = "<!-- GENERATED:BEGIN -->", "<!-- GENERATED:END -->"
out = []

def short(s, n=420):
    s = " ".join(str(s).split())
    return s if len(s) <= n else s[: n - 1].rstrip() + "…"

out.append("### Compliance Operator rules disabled or tuned in tailored profiles\n")
out.append("Source: `values/<cluster>/{local-cluster,hosted-clusters}/compliance-operator.yaml` in oac-apps. "
           "Rules are grouped by rationale; the same rationale on several profiles is one row.\n")
for env in sorted(glob.glob(os.path.join(apps, "values", "*", "*", "compliance-operator.yaml"))):
    parts = env.split(os.sep)
    scope = parts[-3] + "/" + parts[-2]
    d = yaml.safe_load(open(env)) or {}
    groups = collections.OrderedDict()
    for p in d.get("tailoredProfiles") or []:
        sp = p.get("spec", {})
        for r in sp.get("disableRules") or []:
            groups.setdefault(("disabled", r["rationale"]), set()).add(r["name"].replace("ocp4-", ""))
        for v in sp.get("setValues") or []:
            groups.setdefault(("variable", v.get("rationale", "")), set()).add(v["name"].replace("ocp4-var-", ""))
    if not groups:
        continue
    out.append(f"#### {scope}\n")
    out.append("| Kind | Rules or variables | Why |\n| --- | --- | --- |")
    for (kind, why), names in groups.items():
        ns = sorted(names)
        shown = ", ".join(f"`{n}`" for n in ns[:4]) + (f" and {len(ns) - 4} more" if len(ns) > 4 else "")
        out.append(f"| {kind} | {shown} | {short(why).replace('|', '/')} |")
    out.append("")

out.append("### Accepted-gap lists read by `verify.sh`\n")
out.append("| List | Test | Entries |\n| --- | --- | --- |")
for name, test in [("operator-fips-accepted.txt", "T-18"), ("networkpolicy-default-deny-accepted.txt", "T-25"),
                   ("monitoring-accepted.txt", "T-27"), ("prometheusrule-accepted.txt", "T-28")]:
    lines = [l for l in open(os.path.join(here, name)) if l.strip() and not l.lstrip().startswith("#")]
    out.append(f"| [`tests/{name}`](tests/{name}) | {test} | {len(lines)} |")
out.append("")
out.append("Each entry is `name reason`; open the file for the reasons.\n")

priv = os.path.join(here, "..", "PRIVILEGED-WORKLOADS.md")
rows = [l for l in open(priv) if re.match(r"\| \d+ \|", l)]
out.append(f"### Privileged workloads\n\n{len(rows)} documented in [PRIVILEGED-WORKLOADS.md](PRIVILEGED-WORKLOADS.md), "
           "each with its compensating controls:\n")
for l in rows:
    c = [x.strip() for x in l.strip().strip("|").split("|")]
    out.append(f"- {c[1]} ({c[2]}): {c[3]}")
out.append("")

s = open(doc).read()
i, j = s.index(B), s.index(E)
open(doc, "w").write(s[: i + len(B)] + "\n" + "\n".join(out) + "\n" + s[j:])
print("wrote", doc, len(out), "lines")
