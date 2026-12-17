#!/usr/bin/env python3
"""Container rules on tower's running containers, run on fastpi. Rules, rule check and exception parser come from policy_check.py (identical copy of fastpi's); this file only turns `docker inspect` into the compose-shaped service policy_check reads, and adds tower's rules read_only, memory_limit, docker_sock.
Env: TP_SSH (ssh command to tower; default ssh -o BatchMode=yes -o ConnectTimeout=5 tower-direct, never wakes it)."""
import argparse
import json
import os
import re
import shlex
import subprocess
import sys
import tomllib

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import policy_check as pc  # noqa: E402

TOWER_RULES = ("read_only", "memory_limit", "docker_sock")
pc.RULES = pc.RULES + TOWER_RULES
REPO = os.path.normpath(os.path.join(HERE, "..", ".."))
SOCKETS = ("/var/run/docker.sock", "/run/docker.sock")


def read(path):
    with open(path) as f:
        return f.read()


def load(path):
    return json.loads(read(path))


class ContainerImages:
    """A container's Config.Healthcheck already holds the image's HEALTHCHECK: none there means none at all."""

    def healthcheck(self, image):
        return False


def ssh_cmd():
    return shlex.split(os.environ.get("TP_SSH", "ssh -o BatchMode=yes -o ConnectTimeout=5 tower-direct"))


def remote_json(script):
    p = subprocess.run(ssh_cmd() + [script], capture_output=True, text=True, stdin=subprocess.DEVNULL)
    if p.returncode != 0:
        raise RuntimeError(f"ssh tower-direct failed (tower asleep?): {p.stderr.strip()[:200]}")
    return json.loads(p.stdout or "[]")


def stack_of(stacks_dir):
    """{container name: stack} from the --name lines of stacks/*/up.sh."""
    out = {}
    for stack in sorted(os.listdir(stacks_dir)):
        up = os.path.join(stacks_dir, stack, "up.sh")
        if os.path.isfile(up):
            for name in re.findall(r"--name\s+[\"']?([\w.-]+)", read(up)):
                out[name] = stack
    return out


def to_service(c, image_env):
    """docker inspect of one container -> the service dict policy_check.check_service reads."""
    cfg, host = c.get("Config") or {}, c.get("HostConfig") or {}
    s = {"image": cfg.get("Image") or "", "user": cfg.get("User") or None,
         "cap_drop": host.get("CapDrop") or [], "security_opt": host.get("SecurityOpt") or []}
    mode = host.get("NetworkMode") or ""
    if mode in ("host", "none") or mode.startswith("container:"):
        s["network_mode"] = mode
    else:
        s["networks"] = {n: {"ipv4_address": (v.get("IPAMConfig") or {}).get("IPv4Address") or None}
                         for n, v in ((c.get("NetworkSettings") or {}).get("Networks") or {}).items()}
    test = ((cfg.get("Healthcheck") or {}).get("Test")) or []
    if test[:1] == ["NONE"]:
        s["healthcheck"] = {"disable": True}
    elif test:
        s["healthcheck"] = {"test": test}
    own = [e for e in cfg.get("Env") or [] if e not in image_env]
    s["environment"] = dict(e.partition("=")[::2] for e in own)
    return s


def tower_rules(c):
    host = c.get("HostConfig") or {}
    v = []
    if not host.get("ReadonlyRootfs"):
        v.append(("read_only", ""))
    if not host.get("Memory"):
        v.append(("memory_limit", ""))
    if any(m.get("Source") in SOCKETS for m in c.get("Mounts") or []):
        v.append(("docker_sock", ""))
    return v


def main(argv=None):
    ap = argparse.ArgumentParser(
        description="Container rules on tower's running containers (docker inspect over ssh tower-direct, never wakes it). Same rules and exception format as fastpi's policy_check.py.",
        epilog="Rules: " + " ".join(pc.RULES) + ". Exit 0 clean, 1 violations/stale exceptions, 2 error (tower asleep, bad exceptions file). "
               "Add an exception: [[exception]] project (= stack)/service (= container)/rule/reason in checks/policy-exceptions.toml. "
               "Next: checks/scripts/post-update-check.sh all (bin/tower-post-update-check.sh).")
    ap.add_argument("stacks", nargs="*", metavar="STACK", help="stack folder(s) under boot/config/scripts/stacks (default: all)")
    ap.add_argument("--stacks", dest="stacks_dir", default=os.path.join(REPO, "boot", "config", "scripts", "stacks"), help="stacks folder")
    ap.add_argument("--exceptions", default=os.path.join(HERE, "..", "policy-exceptions.toml"), help="exceptions file")
    ap.add_argument("--input", help="docker inspect JSON of the containers (default: live from tower)")
    ap.add_argument("--images", help="docker image inspect JSON of their images (default: live from tower)")
    a = ap.parse_args(argv)

    try:
        exceptions = pc.load_exceptions(a.exceptions)
    except (ValueError, tomllib.TOMLDecodeError) as e:
        print(f"policy: {e}", file=sys.stderr)
        return 2
    try:
        containers = load(a.input) if a.input else remote_json("ids=$(docker ps -q); [ -n \"$ids\" ] && docker inspect $ids || echo []")
        images = load(a.images) if a.images else remote_json(
            "ids=$(docker ps -q | xargs -r docker inspect -f '{{.Image}}' | sort -u); [ -n \"$ids\" ] && docker image inspect $ids || echo []")
    except (RuntimeError, OSError, json.JSONDecodeError) as e:
        print(f"policy: {e}", file=sys.stderr)
        return 2

    stacks = stack_of(a.stacks_dir)
    for want in a.stacks:
        if want not in set(stacks.values()):
            print(f"policy: unknown stack {want} (have: {' '.join(sorted(set(stacks.values())))})", file=sys.stderr)
            return 2
    image_env = {i.get("Id"): set((i.get("Config") or {}).get("Env") or []) for i in images}
    rows, unmanaged = {}, []
    for c in containers:
        name = c["Name"].lstrip("/")
        if name not in stacks:
            unmanaged.append(name)
            continue
        rows[name] = (stacks[name], c, to_service(c, image_env.get(c.get("Image"), set())))

    uids = {}
    for name, (stack, _, s) in rows.items():
        uid = pc.split_user(s.get("user") or "")[0]
        if uid.isdigit() and uid != "0":
            uids.setdefault(uid, set()).add(stack)

    selected = set(a.stacks) or set(stacks.values())
    images_stub = ContainerImages()
    violations = []
    for name, (stack, c, s) in sorted(rows.items()):
        if stack not in selected:
            continue
        v = pc.check_service(s, images_stub) + tower_rules(c)
        uid = pc.split_user(s.get("user") or "")[0]
        others = sorted(uids.get(uid, set()) - {stack})
        if others:
            v.append(("user_unique", f"{uid} also in {', '.join(others)}"))
        violations += [(stack, name, r, d) for r, d in v]

    keys = {(e["project"], e["service"], e["rule"]) for e in exceptions}
    excepted, lines, stale = 0, [], []
    for p, n, r, d in violations:
        if (p, n, r) in keys:
            excepted += 1
        else:
            lines.append(f"{p}/{n}: {r}" + (f" ({d})" if d else ""))
    hit = {(p, n, r) for p, n, r, _ in violations}
    for e in exceptions:
        p, n, r = e["project"], e["service"], e["rule"]
        if p not in selected and p in set(stacks.values()):
            continue
        if p not in set(stacks.values()):
            why = "stack gone"
        elif n not in rows:
            why = "container not running"
        elif (p, n, r) not in hit:
            why = "not violated"
        else:
            continue
        stale.append(f"stale exception: {p}/{n}: {r} ({why})")
    if not a.stacks:
        lines += [f"{n}: not started by any stacks/*/up.sh" for n in unmanaged]

    for line in sorted(lines) + sorted(stale):
        print(line)
    print(f"policy: {len(lines)} violations, {excepted} excepted, {len(stale)} stale exceptions")
    if lines or stale:
        print(f"next: fix the stack's up.sh, or add a reviewed [[exception]] to {os.path.normpath(a.exceptions)}")
    return 1 if lines or stale else 0


if __name__ == "__main__":
    sys.exit(main())
