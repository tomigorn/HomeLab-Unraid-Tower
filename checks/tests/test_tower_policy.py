"""Tests for checks/scripts/tower_policy.py (container rules on tower's running containers) and the parity of the shared files with fastpi. Run: python3 checks/tests/test_tower_policy.py"""
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPTS = os.path.normpath(os.path.join(HERE, "..", "scripts"))
sys.path.insert(0, SCRIPTS)
import tower_policy  # noqa: E402

FASTPI = os.environ.get("FASTPI_GLOBAL", os.path.expanduser("~/Projects/Docker/_global"))


def container(name, image="alpine:3.24", user="65100:65100", ip="172.20.0.2", ro=True, mem=67108864,
              cap_drop=("ALL",), sec=("no-new-privileges:true",), hc=("CMD", "true"), env=(), mounts=(), net="nextcloud"):
    return {
        "Name": "/" + name,
        "Image": "sha256:" + name,
        "Config": {"Image": image, "User": user, "Env": list(env) + ["PATH=/usr/bin"],
                   "Healthcheck": {"Test": list(hc)} if hc else None},
        "HostConfig": {"NetworkMode": net, "ReadonlyRootfs": ro, "Memory": mem, "CapDrop": list(cap_drop) or None,
                       "SecurityOpt": list(sec) or None},
        "NetworkSettings": {"Networks": {net: {"IPAMConfig": {"IPv4Address": ip} if ip else None}}},
        "Mounts": [{"Type": "bind", "Source": m, "Destination": m} for m in mounts],
    }


class Fixture:
    def __init__(self, containers, exceptions="", stacks=None):
        self.dir = tempfile.mkdtemp()
        self.inspect = os.path.join(self.dir, "inspect.json")
        self.images = os.path.join(self.dir, "images.json")
        json.dump(containers, open(self.inspect, "w"))
        json.dump([{"Id": c["Image"], "Config": {"Env": ["PATH=/usr/bin"]}} for c in containers], open(self.images, "w"))
        self.exc = os.path.join(self.dir, "exceptions.toml")
        open(self.exc, "w").write(exceptions)
        self.stacks = os.path.join(self.dir, "stacks")
        for stack, names in (stacks or {"nextcloud": [c["Name"][1:] for c in containers]}).items():
            os.makedirs(os.path.join(self.stacks, stack))
            open(os.path.join(self.stacks, stack, "up.sh"), "w").write("".join(f"docker run -d \\\n  --name {n} \\\n" for n in names))

    def run(self, *extra):
        out = io.StringIO()
        with redirect_stdout(out):
            rc = tower_policy.main(["--input", self.inspect, "--images", self.images, "--exceptions", self.exc,
                                    "--stacks", self.stacks, *extra])
        return rc, out.getvalue()


class Rules(unittest.TestCase):
    def test_clean_container_passes(self):
        rc, out = Fixture([container("good")]).run()
        self.assertEqual(rc, 0, out)
        self.assertIn("policy: 0 violations, 0 excepted, 0 stale exceptions", out)

    def test_each_rule_reported(self):
        bad = container("bad", image="alpine/socat:latest", user="", ip=None, ro=False, mem=0, cap_drop=(), sec=(), hc=None,
                        env=["POSTGRES_PASSWORD=hunter2"], mounts=["/var/run/docker.sock"]) # leak-check: ok
        rc, out = Fixture([bad]).run()
        self.assertEqual(rc, 1)
        for line in ("nextcloud/bad: ipv4_address (nextcloud)", "nextcloud/bad: user (not set)", "nextcloud/bad: cap_drop",
                     "nextcloud/bad: no_new_privileges", "nextcloud/bad: healthcheck", "nextcloud/bad: image_pinned (latest)",
                     "nextcloud/bad: env_secret (POSTGRES_PASSWORD)", "nextcloud/bad: read_only", "nextcloud/bad: memory_limit",
                     "nextcloud/bad: docker_sock"):
            self.assertIn(line, out)

    def test_image_env_is_not_the_containers(self):
        c = container("img", env=["GPG_KEYS=abc", "MY_TOKEN=xyz"])
        f = Fixture([c])
        json.dump([{"Id": c["Image"], "Config": {"Env": ["PATH=/usr/bin", "MY_TOKEN=xyz"]}}], open(f.images, "w"))
        rc, out = f.run()
        self.assertEqual(rc, 0, out)

    def test_secret_file_reference_is_fine(self):
        rc, out = Fixture([container("f", env=["POSTGRES_PASSWORD_FILE=/run/secrets/pg"])]).run() # leak-check: ok
        self.assertEqual(rc, 0, out)

    def test_default_bridge_has_no_fixed_ip(self):
        rc, out = Fixture([container("b", ip=None, net="bridge")]).run()
        self.assertIn("nextcloud/b: ipv4_address (bridge)", out)

    def test_user_unique_across_stacks(self):
        f = Fixture([container("a"), container("b", ip="172.20.0.3")], stacks={"one": ["a"], "two": ["b"]})
        rc, out = f.run()
        self.assertIn("one/a: user_unique (65100 also in two)", out)

    def test_unmanaged_container_is_a_violation(self):
        f = Fixture([container("stray")], stacks={"nextcloud": []})
        rc, out = f.run()
        self.assertEqual(rc, 1)
        self.assertIn("stray: not started by any stacks/*/up.sh", out)


class Exceptions(unittest.TestCase):
    def test_tower_rule_exception_accepted_and_counted(self):
        exc = '[[exception]]\nproject = "nextcloud"\nservice = "w"\nrule = "read_only"\nreason = "writes its code volume"\n'
        rc, out = Fixture([container("w", ro=False)], exceptions=exc).run()
        self.assertEqual(rc, 0, out)
        self.assertIn("1 excepted", out)

    def test_stale_exception_fails(self):
        exc = '[[exception]]\nproject = "nextcloud"\nservice = "good"\nrule = "memory_limit"\nreason = "x"\n'
        rc, out = Fixture([container("good")], exceptions=exc).run()
        self.assertEqual(rc, 1)
        self.assertIn("stale exception: nextcloud/good: memory_limit (not violated)", out)

    def test_exception_without_reason_is_an_error(self):
        exc = '[[exception]]\nproject = "nextcloud"\nservice = "good"\nrule = "memory_limit"\n'
        rc, _ = Fixture([container("good")], exceptions=exc).run()
        self.assertEqual(rc, 2)

    def test_unknown_rule_is_an_error(self):
        exc = '[[exception]]\nproject = "nextcloud"\nservice = "good"\nrule = "bogus"\nreason = "x"\n'
        rc, _ = Fixture([container("good")], exceptions=exc).run()
        self.assertEqual(rc, 2)


class Parity(unittest.TestCase):
    """The shared files are byte-identical copies of fastpi's: only the input adapter differs."""

    def same(self, mine, theirs):
        a, b = os.path.join(SCRIPTS, mine), os.path.join(FASTPI, "scripts", theirs)
        self.assertTrue(os.path.exists(b), f"fastpi copy missing: {b}")
        self.assertEqual(open(a, "rb").read(), open(b, "rb").read(), f"{mine} differs from {b}: copy it again (cp {b} {a})")

    def test_policy_check_identical(self):
        self.same("policy_check.py", "policy_check.py")

    def test_post_update_check_identical(self):
        self.same("post-update-check.sh", "post-update-check.sh")

    def test_adapter_uses_the_shared_rules(self):
        import policy_check
        self.assertIs(tower_policy.pc, policy_check)
        for r in ("ipv4_address", "user", "user_unique", "cap_drop", "no_new_privileges", "healthcheck", "image_pinned", "env_secret"):
            self.assertIn(r, policy_check.RULES)

    def test_help(self):
        p = subprocess.run([sys.executable, os.path.join(SCRIPTS, "tower_policy.py"), "--help"], capture_output=True, text=True)
        self.assertEqual(p.returncode, 0)
        self.assertIn("read_only", p.stdout)


if __name__ == "__main__":
    unittest.main()
