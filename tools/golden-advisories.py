#!/usr/bin/env python3
"""golden-advisories: checks every component version in golden.lock against the GitHub Advisory Database.

Complements the image scans (Trivy reads the OS and library packages inside each image); this check covers the
applications themselves by their upstream version. Exits 1 if any advisory affects a golden version and is not
listed with a reason in security/accepted-advisories.txt.

    GITHUB_TOKEN=... tools/golden-advisories.py      (the token only raises the API rate limit)
"""
import json, os, re, sys, urllib.request
from packaging.specifiers import SpecifierSet
from packaging.version import Version, InvalidVersion

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
lock = {}
for line in open(os.path.join(ROOT, "golden.lock")):
    m = re.match(r"^([A-Z0-9_a-z]+)=(\S*)", line)
    if m:
        lock[m.group(1)] = m.group(2)

# (ecosystem, package, version, what it is)
CHECKS = [
    ("pip", "vllm", lock["UPSTREAM_VLLM"], "vLLM engine (IMG_VLLM)"),
    ("go", "github.com/maximhq/bifrost/transports", lock["UPSTREAM_BIFROST"], "Giga Frost gateway (Bifrost)"),
    ("go", "github.com/maximhq/bifrost/core", lock["UPSTREAM_BIFROST"], "Giga Frost gateway (Bifrost core)"),
    ("go", "github.com/caddyserver/caddy/v2", lock["UPSTREAM_CADDY"], "HTTPS proxy (Caddy)"),
    ("go", "github.com/docker/docker", lock["PIN_DOCKER_CE"], "Docker engine"),
    ("go", "github.com/moby/moby", lock["PIN_DOCKER_CE"], "Docker engine (moby)"),
    ("go", "github.com/containerd/containerd/v2", lock["PIN_CONTAINERD"], "containerd"),
    ("go", "github.com/docker/compose/v5", lock["PIN_COMPOSE"], "docker compose"),
    ("go", "github.com/docker/buildx", lock["PIN_BUILDX"], "docker buildx"),
    ("go", "github.com/NVIDIA/nvidia-container-toolkit", lock["PIN_NVIDIA_CTK"], "NVIDIA Container Toolkit"),
    ("pip", "huggingface-hub", lock["PIN_HF_HUB"], "hf download tool"),
]

accepted = set()
acc_file = os.path.join(ROOT, "security", "accepted-advisories.txt")
if os.path.exists(acc_file):
    for line in open(acc_file):
        line = line.split("#", 1)[0].strip()
        if line:
            accepted.add(line.split()[0])

def advisories(eco, pkg):
    url = f"https://api.github.com/advisories?ecosystem={eco}&affects={pkg}&per_page=100"
    out = []
    while url:
        req = urllib.request.Request(url, headers={"Accept": "application/vnd.github+json", "User-Agent": "golden-advisories"})
        if os.environ.get("GITHUB_TOKEN"):
            req.add_header("Authorization", "Bearer " + os.environ["GITHUB_TOKEN"])
        with urllib.request.urlopen(req, timeout=30) as r:
            out += json.load(r)
            m = re.search(r'<([^>]+)>;\s*rel="next"', r.headers.get("Link", ""))
            url = m.group(1) if m else None
    return out

def affected(rng, version):
    try:
        return Version(version) in SpecifierSet(",".join(p.strip().replace(" ", "") for p in rng.split(",")))
    except (InvalidVersion, ValueError):
        return None

bad = 0
for eco, pkg, ver, what in CHECKS:
    hits = []
    for a in advisories(eco, pkg):
        if a.get("withdrawn_at"):
            continue
        for v in a.get("vulnerabilities", []):
            if v["package"]["name"].lower() != pkg.lower() or not v.get("vulnerable_version_range"):
                continue
            if affected(v["vulnerable_version_range"], ver):
                hits.append((a["ghsa_id"], a["severity"], v.get("first_patched_version") or "no fix yet", a["summary"]))
    if not hits:
        print(f"ok    {what} {ver}: no known advisories")
    for ghsa, sev, fix, summary in hits:
        tag = "ACCEPTED" if ghsa in accepted else "FAIL"
        bad |= tag == "FAIL"
        print(f"{tag:5} {what} {ver}: {ghsa} [{sev}] fixed in {fix}: {summary}")
sys.exit(1 if bad else 0)
