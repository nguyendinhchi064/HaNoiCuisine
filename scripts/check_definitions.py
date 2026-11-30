#!/usr/bin/env python3
"""Policy-as-code for the HaNoiCuisine delivery definitions (TD6).

Checks the RESOLVED Compose model (`docker compose config --format json`),
the Dockerfile and the .dockerignore. Every rule exists because the original
project broke it:

  publication  only `proxy` publishes, only on 127.0.0.1
               (db 5432, redis 6379 and api 8000 were on 0.0.0.0)
  isolation    no privileged / host namespaces / Docker socket; `data` is
               internal; db and redis only on `data`; proxy not on `data`
  mounts       every bind mount is read-only (the old `./:/app` was not)
  identity     every literal image is digest-pinned
  limits       mem_limit, cpus, pids_limit everywhere
  hardening    proxy, api, redis: non-root, read_only, cap_drop ALL,
               no-new-privileges, no cap_add; db: only the 5 documented caps
  secrets      no secret VALUE variables (DATABASE_URL, JWT_SECRET, ...);
               each secret volume only in the services that need it
  dev mode     no `--reload`
  Dockerfile   digest-pinned base, non-root USER, HEALTHCHECK, exec-form
               CMD without --reload, no remote ADD, no `COPY . .`
  context      .dockerignore is an allowlist (`*`) and never re-includes .env

Usage:
  python3 scripts/check_definitions.py MODEL.json Dockerfile .dockerignore
  python3 scripts/check_definitions.py --self-test MODEL.json Dockerfile .dockerignore
"""
import copy
import json
import re
import sys
from pathlib import Path

HARDENED = ("proxy", "api", "redis")
DB_ALLOWED_CAPS = {"CHOWN", "DAC_OVERRIDE", "FOWNER", "SETGID", "SETUID"}
FORBIDDEN_ENV = {
    "POSTGRES_PASSWORD", "DATABASE_URL", "DB_PASSWORD", "JWT_SECRET",
    "ADMIN_SECRET", "REDIS_PASSWORD", "OPENWEATHER_API_KEY",
}
SECRET_VOLUMES = {           # volume key -> services allowed to mount it
    "db-secret": {"db", "api"},
    "app-secret": {"api"},
    "redis-secret": {"redis"},
}


def _command(s):
    c = s.get("command") or []
    return " ".join(c) if isinstance(c, list) else str(c)


def check_model(m):
    errors = []
    services = m.get("services", {})
    networks = m.get("networks", {})
    for required in ("proxy", "api", "db", "redis"):
        if required not in services:
            errors.append(f"missing service {required}")
    for name, s in services.items():
        ports = s.get("ports") or []
        if ports and name != "proxy":
            errors.append(f"{name}: publishes host ports")
        for p in ports:
            if p.get("host_ip") != "127.0.0.1":
                errors.append(f"{name}: port {p.get('published')} bound to {p.get('host_ip') or '0.0.0.0'}, not 127.0.0.1")
        if s.get("privileged"):
            errors.append(f"{name}: privileged")
        for key in ("network_mode", "pid", "ipc"):
            if s.get(key) == "host":
                errors.append(f"{name}: {key}: host")
        for v in s.get("volumes") or []:
            src, tgt = str(v.get("source", "")), str(v.get("target", ""))
            if "docker.sock" in src or "docker.sock" in tgt:
                errors.append(f"{name}: mounts the Docker socket")
            if v.get("type") == "bind" and not v.get("read_only"):
                errors.append(f"{name}: writable bind mount {src} -> {tgt}")
            if v.get("type") == "volume" and src in SECRET_VOLUMES:
                if name not in SECRET_VOLUMES[src]:
                    errors.append(f"{name}: mounts secret volume {src} it does not need")
                if not v.get("read_only"):
                    errors.append(f"{name}: secret volume {src} not read-only")
        image = str(s.get("image", ""))
        if "@sha256:" not in image:
            errors.append(f"{name}: image not digest-pinned ({image})")
        for key in ("mem_limit", "cpus", "pids_limit"):
            if not s.get(key):
                errors.append(f"{name}: missing {key}")
        for var in (s.get("environment") or {}):
            if var in FORBIDDEN_ENV:
                errors.append(f"{name}: secret value variable {var} (use {var}_FILE)")
        if "--reload" in _command(s):
            errors.append(f"{name}: development --reload in command")
        nnp = any("no-new-privileges" in o for o in (s.get("security_opt") or []))
        if name in HARDENED:
            user = str(s.get("user", ""))
            if user.split(":")[0] in ("", "0", "root"):
                errors.append(f"{name}: user is root or unset ({user!r})")
            if s.get("read_only") is not True:
                errors.append(f"{name}: read_only is not true")
            if "ALL" not in (s.get("cap_drop") or []):
                errors.append(f"{name}: cap_drop does not contain ALL")
            if s.get("cap_add"):
                errors.append(f"{name}: cap_add {s.get('cap_add')}")
            if not nnp:
                errors.append(f"{name}: missing no-new-privileges")
        if name == "db":
            if "ALL" not in (s.get("cap_drop") or []):
                errors.append("db: cap_drop does not contain ALL")
            extra = set(s.get("cap_add") or []) - DB_ALLOWED_CAPS
            if extra:
                errors.append(f"db: undocumented capabilities {sorted(extra)}")
            if not nnp:
                errors.append("db: missing no-new-privileges")
    if networks.get("data", {}).get("internal") is not True:
        errors.append("network data: not internal")
    nets = lambda n: set((services.get(n, {}).get("networks") or {}).keys())
    if "data" in nets("proxy"):
        errors.append("proxy is attached to the data network")
    for n in ("db", "redis"):
        if nets(n) - {"data"}:
            errors.append(f"{n}: attached to {sorted(nets(n) - {'data'})} (must be data only)")
    return errors


def check_dockerfile(text):
    errors = []
    lines = [l.strip() for l in text.splitlines() if l.strip() and not l.strip().startswith("#")]
    base = [l for l in lines if l.upper().startswith("ARG PYTHON_IMAGE")]
    if not base or "@sha256:" not in base[0]:
        errors.append("Dockerfile: base image ARG not digest-pinned")
    for f in (l for l in lines if l.upper().startswith("FROM ")):
        ref = f.split()[1]
        if not ref.startswith("${") and "@sha256:" not in ref:
            errors.append(f"Dockerfile: unpinned FROM {ref}")
    users = [l.split(None, 1)[1] for l in lines if l.upper().startswith("USER ")]
    if not users or users[-1].split(":")[0] in ("0", "root"):
        errors.append("Dockerfile: final USER missing or root")
    if not any(l.upper().startswith("HEALTHCHECK ") for l in lines):
        errors.append("Dockerfile: no HEALTHCHECK")
    cmds = [l for l in lines if l.upper().startswith("CMD ")]
    if not cmds or not cmds[-1][4:].lstrip().startswith("["):
        errors.append("Dockerfile: final CMD is not exec form")
    elif "--reload" in cmds[-1]:
        errors.append("Dockerfile: CMD uses the development --reload")
    if any(re.match(r"(?i)ADD\s+https?://", l) for l in lines):
        errors.append("Dockerfile: ADD from a remote URL")
    if any(re.match(r"(?i)COPY\s+\.\s+\.?/?\s*$", l) or re.match(r"(?i)COPY\s+\.\s+\S+$", l) for l in lines):
        errors.append("Dockerfile: COPY . (whole build context)")
    return errors


def check_dockerignore(text):
    errors = []
    lines = [l.strip() for l in text.splitlines() if l.strip() and not l.strip().startswith("#")]
    if "*" not in lines:
        errors.append(".dockerignore: not an allowlist (no `*` line)")
    if any(l.startswith("!") and (".env" in l or "secret" in l) for l in lines):
        errors.append(".dockerignore: re-includes .env or secrets")
    return errors


def check_all(model, dockerfile, dockerignore):
    return check_model(model) + check_dockerfile(dockerfile) + check_dockerignore(dockerignore)


def self_test(model, dockerfile, dockerignore):
    base_errors = check_all(model, dockerfile, dockerignore)
    if base_errors:
        print("SELF-TEST FAIL: the committed definitions are not clean:", *base_errors, sep="\n  ")
        return 1

    def mut(fn):
        m = copy.deepcopy(model)
        fn(m)
        return m

    s = lambda m, n: m["services"][n]
    port = lambda ip, p: {"mode": "ingress", "host_ip": ip, "target": int(p), "published": str(p), "protocol": "tcp"}
    # The ORIGINAL project's problems, re-introduced one at a time.
    model_cases = {
        "db published on 0.0.0.0:5432 (original)": mut(lambda m: s(m, "db").__setitem__("ports", [port("0.0.0.0", 5432)])),
        "redis published on 0.0.0.0:6379 (original)": mut(lambda m: s(m, "redis").__setitem__("ports", [port("0.0.0.0", 6379)])),
        "api published on 0.0.0.0:8000 (original)": mut(lambda m: s(m, "api").__setitem__("ports", [port("0.0.0.0", 8000)])),
        "source bind-mounted read-write ./:/app (original)": mut(lambda m: s(m, "api").setdefault("volumes", []).append(
            {"type": "bind", "source": "/home/me/HaNoiCuisine", "target": "/app"})),
        "uvicorn --reload (original)": mut(lambda m: s(m, "api").__setitem__(
            "command", ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--reload"])),
        "POSTGRES_PASSWORD in clear (original)": mut(lambda m: s(m, "db")["environment"].__setitem__("POSTGRES_PASSWORD", "secret")),
        "DATABASE_URL with password (original .env)": mut(lambda m: s(m, "api")["environment"].__setitem__(
            "DATABASE_URL", "postgresql+psycopg://app:secret@db:5432/foodmap")),
        "JWT_SECRET as variable (original .env)": mut(lambda m: s(m, "api")["environment"].__setitem__("JWT_SECRET", "eng")),
        "mutable tag postgis:16-3.4 (original)": mut(lambda m: s(m, "db").__setitem__("image", "postgis/postgis:16-3.4")),
        "proxy bound to all interfaces": mut(lambda m: s(m, "proxy")["ports"][0].__setitem__("host_ip", "0.0.0.0")),
        "privileged db": mut(lambda m: s(m, "db").__setitem__("privileged", True)),
        "api network_mode host": mut(lambda m: s(m, "api").__setitem__("network_mode", "host")),
        "Docker socket mounted": mut(lambda m: s(m, "proxy").setdefault("volumes", []).append(
            {"type": "bind", "source": "/var/run/docker.sock", "target": "/var/run/docker.sock", "read_only": True})),
        "api runs as root": mut(lambda m: s(m, "api").__setitem__("user", "0:0")),
        "redis writable root": mut(lambda m: s(m, "redis").__setitem__("read_only", False)),
        "proxy keeps capabilities": mut(lambda m: s(m, "proxy").__setitem__("cap_drop", [])),
        "api adds NET_ADMIN": mut(lambda m: s(m, "api").__setitem__("cap_add", ["NET_ADMIN"])),
        "db adds SYS_ADMIN": mut(lambda m: s(m, "db")["cap_add"].append("SYS_ADMIN")),
        "redis without no-new-privileges": mut(lambda m: s(m, "redis").__setitem__("security_opt", [])),
        "db without memory limit": mut(lambda m: s(m, "db").pop("mem_limit", None)),
        "data network not internal": mut(lambda m: m["networks"]["data"].__setitem__("internal", False)),
        "proxy joins data network": mut(lambda m: s(m, "proxy")["networks"].__setitem__("data", None)),
        "redis joins edge network": mut(lambda m: s(m, "redis")["networks"].__setitem__("edge", None)),
        "redis mounts the app secrets": mut(lambda m: s(m, "redis")["volumes"].append(
            {"type": "volume", "source": "app-secret", "target": "/run/secrets/app", "read_only": True})),
    }
    df_cases = {
        "Dockerfile USER root": re.sub(r"(?m)^USER .*$", "USER root", dockerfile),
        "Dockerfile without HEALTHCHECK": re.sub(r"(?ms)^HEALTHCHECK .*?\n(?=\S)", "", dockerfile),
        "Dockerfile shell-form CMD": re.sub(r"(?m)^CMD .*$", "CMD uvicorn app.main:app --host 0.0.0.0", dockerfile),
        "Dockerfile CMD --reload (original)": re.sub(r"(?m)^CMD \[(.*)\]$", r'CMD [\1, "--reload"]', dockerfile),
        "Dockerfile unpinned base python:3.11-slim (original)": re.sub(
            r"(?m)^ARG PYTHON_IMAGE=.*$", "ARG PYTHON_IMAGE=python:3.11-slim", dockerfile),
        "Dockerfile COPY . . (original)": dockerfile.replace("COPY app/ ./app/", "COPY . ."),
    }
    di_cases = {
        "no .dockerignore (original)": "",
        ".dockerignore re-includes .env": dockerignore + "\n!.env\n",
    }
    failures = total = 0
    for group, checker, cases in (
        ("compose", check_model, model_cases),
        ("dockerfile", check_dockerfile, df_cases),
        ("dockerignore", check_dockerignore, di_cases),
    ):
        for label, case in cases.items():
            total += 1
            errs = checker(case)
            print(f"{'REJECTED' if errs else 'MISSED  '}  [{group}] {label}: {errs[0] if errs else 'no error raised'}")
            failures += not errs
    if failures:
        print(f"SELF-TEST FAIL: {failures} of {total} deliberate violations were not rejected")
        return 1
    print(f"SELF-TEST PASS: all {total} deliberate violations were rejected; committed definitions are clean")
    return 0


def main(argv):
    selftest = "--self-test" in argv
    args = [a for a in argv if a != "--self-test"]
    if len(args) != 3:
        print(__doc__)
        return 2
    model = json.loads(Path(args[0]).read_text())
    dockerfile = Path(args[1]).read_text()
    dockerignore = Path(args[2]).read_text()
    if selftest:
        return self_test(model, dockerfile, dockerignore)
    errors = check_all(model, dockerfile, dockerignore)
    for e in errors:
        print(f"REJECT: {e}")
    if errors:
        print(f"FAIL: {len(errors)} definition requirement(s) violated")
        return 1
    print("PASS: Compose model, Dockerfile and .dockerignore meet the delivery policy")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
