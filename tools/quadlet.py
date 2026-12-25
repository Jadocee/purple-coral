#!/usr/bin/env python3
"""The estate's stacks as Quadlet units, with no Compose on any host.

Each directory's compose.yaml and stacks/ stay the description of what it
runs. This reads them as Docker Compose 5.8.1 does, for the keys the estate
uses, and either prints the model `docker compose config` printed, which the
checks read, or writes the Quadlet units Podman's generator turns into
systemd services.

    tools/quadlet.py config DIR [-f FILE]... [--profile NAME]...
                     [--format json|yaml] [-q] [--images] [--profiles]
        the model, from DIR/.env, COMPOSE_FILE and COMPOSE_PROFILES, the
        process's environment over the file's as Compose has it
    tools/quadlet.py units DIR OUT [--profile NAME]... [--env-dir PATH]
                     [--target NAME] [--rootless] [--egress FILE]
        OUT/<container>.container for each service, named for its
        container as the hosts' names stay unique, OUT/env/<container>.env
        with its environment, and OUT/<target>.target that groups them.
        --rootless renders a service account's units, keep-id where a
        service runs as a numeric user:group, so that what it writes is
        the account's on the host, and --egress the nftables file each
        unit applies inside the account's network namespace
    tools/quadlet.py env DIR SERVICE
        the service's environment file, every profile on
    tools/quadlet.py run-args DIR SERVICE [--env-file PATH] [--rootless] [--name NAME] [--no-command]
        podman run's arguments for one run of it, NUL-separated, as
        docker compose run --rm ran it, under NAME where one is given, and
        with --no-command without the service's command, for one given in
        its place. A run of a namespace member joins no network
"""
import json
import os
import re
import secrets
import shlex
import sys
from pathlib import Path

import yaml


class ModelError(Exception):
    """A stack Compose would refuse, or one this renderer cannot express."""


def dotenv(path):
    """KEY=value lines, as the estate writes .env: no quotes, no comments after a value."""
    values = {}
    if not path.is_file():
        return values
    for n, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("export "):
            line = line[len("export "):].lstrip()
        key, sep, value = line.partition("=")
        key = key.strip()
        if not sep or not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_.-]*", key):
            raise ModelError("%s:%d: not a KEY=value line" % (path, n))
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in "'\"":
            value = value[1:-1]
        else:
            value = value.split(" #", 1)[0].rstrip()
        values[key] = value
    return values


VAR = re.compile(r"\$(?:(\$)|\{([^}]*)\}|([A-Za-z_][A-Za-z0-9_]*))")


# The variables a stack names and nothing sets, each a blank string, which
# Compose warns of once and main() does the same.
UNSET = set()


def interpolate(text, env, where):
    """Compose's substitution: $$, $NAME, ${NAME}, and :- - :? ? :+ + with nested values."""
    out, i = [], 0
    while True:
        j = text.find("$", i)
        if j < 0:
            out.append(text[i:])
            return "".join(out)
        out.append(text[i:j])
        if text.startswith("$$", j):
            out.append("$")
            i = j + 2
            continue
        if text.startswith("${", j):
            depth, k = 0, j + 1
            while k < len(text):
                if text[k] == "{":
                    depth += 1
                elif text[k] == "}":
                    depth -= 1
                    if depth == 0:
                        break
                k += 1
            if k >= len(text):
                raise ModelError("%s: invalid interpolation format for %r" % (where, text))
            out.append(expand(text[j + 2:k], env, where))
            i = k + 1
            continue
        m = re.match(r"\$([A-Za-z_][A-Za-z0-9_]*)", text[j:])
        if m:
            if m.group(1) not in env:
                UNSET.add(m.group(1))
            out.append(env.get(m.group(1), ""))
            i = j + m.end()
            continue
        out.append("$")
        i = j + 1


def expand(body, env, where):
    m = re.match(r"([A-Za-z_][A-Za-z0-9_]*)(?:(:?[-?+])(.*))?$", body, re.S)
    if not m:
        raise ModelError("%s: invalid interpolation format for ${%s}" % (where, body))
    name, op, arg = m.group(1), m.group(2), m.group(3) or ""
    value = env.get(name)
    unset = value is None
    empty = unset or value == ""
    if op is None:
        if unset:
            UNSET.add(name)
        return value or ""
    if op in (":-", "-"):
        return interpolate(arg, env, where) if (empty if op == ":-" else unset) else value
    if op in (":?", "?"):
        if empty if op == ":?" else unset:
            raise ModelError("%s: required variable %s is missing a value: %s" % (where, name, interpolate(arg, env, where)))
        return value
    if op in (":+", "+"):
        return interpolate(arg, env, where) if not (empty if op == ":+" else unset) else ""
    raise ModelError("%s: invalid interpolation format for ${%s}" % (where, body))


def interpolate_tree(node, env, where):
    if isinstance(node, str):
        return interpolate(node, env, where)
    if isinstance(node, list):
        return [interpolate_tree(v, env, "%s[%d]" % (where, i)) for i, v in enumerate(node)]
    if isinstance(node, dict):
        return {k: interpolate_tree(v, env, "%s.%s" % (where, k)) for k, v in node.items()}
    return node


class Yaml12Loader(yaml.SafeLoader):
    """YAML 1.2's core schema, as Compose's Go parser reads it: yes, on and 0777 are not what YAML 1.1 makes them. A key
    given twice is refused, as there."""


    def construct_mapping(self, node, deep=False):
        seen = set()
        for key, _ in node.value:
            if key.id == "scalar" and key.value in seen:
                raise yaml.constructor.ConstructorError(None, None, "the key %r is there twice" % key.value, key.start_mark)
            seen.add(key.value if key.id == "scalar" else None)
        return super().construct_mapping(node, deep)


Yaml12Loader.yaml_implicit_resolvers = {
    first: [(tag, rx) for tag, rx in resolvers if tag not in ("tag:yaml.org,2002:bool", "tag:yaml.org,2002:int", "tag:yaml.org,2002:float")]
    for first, resolvers in yaml.SafeLoader.yaml_implicit_resolvers.items()
}
Yaml12Loader.add_implicit_resolver("tag:yaml.org,2002:bool", re.compile(r"^(?:true|True|TRUE|false|False|FALSE)$"), list("tTfF"))
Yaml12Loader.add_implicit_resolver("tag:yaml.org,2002:int", re.compile(r"^(?:[-+]?[0-9]+|0o[0-7]+|0x[0-9a-fA-F]+)$"), list("-+0123456789"))
Yaml12Loader.add_implicit_resolver("tag:yaml.org,2002:float", re.compile(r"^(?:[-+]?(?:\.[0-9]+|[0-9]+(?:\.[0-9]*)?)(?:[eE][-+]?[0-9]+)?|[-+]?\.(?:inf|Inf|INF)|\.(?:nan|NaN|NAN))$"), list("-+0123456789."))


def yaml12_int(loader, node):
    text = loader.construct_scalar(node)
    if text.startswith("0o"):
        return int(text[2:], 8)
    if text.startswith("0x"):
        return int(text[2:], 16)
    return int(text)


Yaml12Loader.add_constructor("tag:yaml.org,2002:int", yaml12_int)


def load_yaml(path):
    try:
        doc = yaml.load(path.read_text(encoding="utf-8"), Loader=Yaml12Loader)
    except (OSError, yaml.YAMLError) as e:
        raise ModelError("%s: %s" % (path, e)) from None
    if doc is None:
        return {}
    if not isinstance(doc, dict):
        raise ModelError("%s: a Compose file is a mapping" % path)
    return doc


def merge(base, over, key=""):
    """An override file over its base, as Compose merges the keys the estate overrides."""
    if isinstance(base, dict) and isinstance(over, dict):
        out = dict(base)
        for k, v in over.items():
            out[k] = merge(base[k], v, k) if k in base else v
        return out
    if isinstance(base, list) and isinstance(over, list):
        if key in ("devices", "volumes"):
            target = lambda v: (v.split(":")[1] if isinstance(v, str) and ":" in v else v.get("target") if isinstance(v, dict) else v)
            keep = [v for v in base if target(v) not in {target(o) for o in over}]
            return keep + over
        return base + [v for v in over if v not in base]
    return over


def section(doc, name, where):
    value = doc.get(name) or {}
    if not isinstance(value, dict):
        raise ModelError("%s: %s is a mapping" % (where, name))
    return value


def absolute(spec, workdir):
    """A file's relative paths made absolute where the file is, as Compose does before it merges."""
    def resolve(path):
        path = str(path)
        if path.startswith("~"):
            path = os.path.expanduser(path)
        return path if path.startswith("/") else os.path.normpath(os.path.join(workdir, path))
    if isinstance(spec.get("build"), str):
        spec["build"] = {"context": resolve(spec["build"])}
    elif isinstance(spec.get("build"), dict) and "context" in spec["build"]:
        spec["build"] = dict(spec["build"], context=resolve(spec["build"]["context"]))
    if isinstance(spec.get("volumes"), list):
        vols = []
        for v in spec["volumes"]:
            if isinstance(v, str) and v.split(":")[0].startswith((".", "/", "~")):
                head, sep, tail = v.partition(":")
                v = resolve(head) + sep + tail
            elif isinstance(v, dict) and v.get("type") == "bind" and "source" in v:
                v = dict(v, source=resolve(v["source"]))
            vols.append(v)
        spec["volumes"] = vols
    return spec


def gather(path, env, workdir, model, seen):
    """One file's services, networks and volumes, its includes first, relative paths at workdir."""
    if path in seen:
        raise ModelError("%s is included twice" % path)
    seen.add(path)
    raw = load_yaml(path)
    for entry in raw.get("include") or []:
        spec = {"path": entry} if isinstance(entry, str) else dict(entry)
        paths = spec.get("path")
        for sub in paths if isinstance(paths, list) else [paths]:
            sub_path = (path.parent / interpolate(sub, env, "include")).resolve()
            sub_env = dict(env)
            for ef in (spec.get("env_file") or []) if isinstance(spec.get("env_file"), list) else [spec["env_file"]] if spec.get("env_file") else []:
                sub_env = {**dotenv((path.parent / ef).resolve()), **{k: v for k, v in os.environ.items()}} if ef else sub_env
            sub_dir = (path.parent / spec["project_directory"]).resolve() if spec.get("project_directory") else sub_path.parent
            outer = model.get("_included")
            model["_included"] = True
            gather(sub_path, sub_env, sub_dir, model, seen)
            model["_included"] = outer
    doc = {k: interpolate_tree(v, env, k) for k, v in raw.items() if k in ("name", "services", "networks", "volumes")}
    if doc.get("name") and not model.get("name"):
        model["name"] = doc["name"]
    for kind in ("services", "networks", "volumes"):
        for name, spec in section(doc, kind, str(path)).items():
            if name in model[kind] and kind == "services" and not model.get("_override"):
                raise ModelError("%s: service %s is defined twice" % (path, name))
            spec = spec or {}
            if kind == "services":
                spec = absolute(dict(spec), workdir)
            model[kind][name] = merge(model[kind][name], spec) if name in model[kind] else spec
    if not model.get("_included"):
        for key, value in raw.items():
            if key.startswith("x-"):
                model.setdefault("extensions", {})[key] = value


DURATION = re.compile(r"(\d+(?:\.\d+)?)(ns|us|µs|ms|s|m|h)")


def go_duration(value, where):
    """A Compose duration as Go's time.Duration prints it: 90s is 1m30s."""
    if isinstance(value, (int, float)):
        nanos = int(value * 1e9)
    else:
        text = str(value).strip()
        if not text or DURATION.sub("", text):
            raise ModelError("%s: %r is not a duration" % (where, value))
        scale = {"ns": 1, "us": 1e3, "µs": 1e3, "ms": 1e6, "s": 1e9, "m": 60e9, "h": 3600e9}
        nanos = int(round(sum(float(n) * scale[u] for n, u in DURATION.findall(text))))
    if nanos == 0:
        return "0s"
    if nanos < 1_000_000_000:
        for unit, size in (("ms", 1_000_000), ("µs", 1_000), ("ns", 1)):
            if nanos >= size:
                return ("%f" % (nanos / size)).rstrip("0").rstrip(".") + unit
    h, rest = divmod(nanos, 3600 * 10**9)
    m, rest = divmod(rest, 60 * 10**9)
    s = ("%f" % (rest / 1e9)).rstrip("0").rstrip(".")
    return ("%dh%dm%ss" % (h, m, s)) if h else ("%dm%ss" % (m, s)) if m else "%ss" % s


def byte_size(value, where):
    if isinstance(value, int):
        return str(value)
    m = re.fullmatch(r"\s*(\d+(?:\.\d+)?)\s*([bkmgt]?)b?\s*", str(value).lower())
    if not m:
        raise ModelError("%s: %r is not a size" % (where, value))
    return str(int(float(m.group(1)) * 1024 ** "bkmgt".index(m.group(2) or "b")))


def as_dict(value, where, env=None, sep="="):
    """A list or mapping of strings. A bare KEY takes its value from the environment, as Compose's does."""
    if value is None:
        return {}
    if isinstance(value, dict):
        items = list(value.items())
    elif isinstance(value, list):
        items = []
        for item in value:
            k, s, v = str(item).partition(sep)
            items.append((k, v if s else None))
    else:
        raise ModelError("%s: neither a list nor a mapping" % where)
    out = {}
    for k, v in items:
        if v is None:
            if env is not None and k in env:
                out[k] = env[k]
            elif env is None:
                out[k] = ""
            continue
        out[k] = str(v).lower() if isinstance(v, bool) else str(v)
    return out


def split_command(value):
    if value is None:
        return None
    return value if isinstance(value, list) else shlex.split(str(value))


# The keys read below a service's own, by where they stand. One this passes
# over would leave a stack saying what no unit does.
NESTED = {
    "healthcheck": {"test", "interval", "timeout", "retries", "start_period", "start_interval", "disable"},
    "networks": {"ipv4_address", "aliases"},
    "depends_on": {"condition", "required", "restart"},
    "ports": {"target", "published", "host_ip", "protocol", "mode"},
    "volumes": {"type", "source", "target", "read_only", "bind", "volume", "tmpfs"},
    "bind": {"create_host_path"},
    "volume": {"nocopy"},
    "tmpfs": {"size", "mode"},
    "devices": {"source", "target", "permissions"},
}
VOLUME_FLAGS = {"ro", "rw", "nocopy"}
CONDITIONS = {"service_started", "service_healthy", "service_completed_successfully"}


def only(spec, kind, where):
    if not isinstance(spec, dict):
        raise ModelError("%s: %r is no mapping" % (where, spec))
    unread = sorted(str(k) for k in set(spec) - NESTED[kind])
    if unread:
        raise ModelError("%s: %s, which tools/quadlet.py does not read" % (where, ", ".join(unread)))
    return spec


def port_number(value, where):
    if not re.fullmatch(r"[0-9]+", str(value)) or not 0 < int(value) < 65536:
        raise ModelError("%s: %r is no port" % (where, value))
    return int(value)


def port(spec, where):
    if isinstance(spec, dict):
        only(spec, "ports", where)
        out = {"mode": spec.get("mode", "ingress")}
        if spec.get("host_ip"):
            out["host_ip"] = spec["host_ip"]
        out["target"] = port_number(spec.get("target"), where)
        if spec.get("published") is not None:
            out["published"] = str(spec["published"])
        out["protocol"] = spec.get("protocol", "tcp")
        return [out]
    text, _, proto = str(spec).partition("/")
    parts = text.rsplit(":", 2) if text.count(":") <= 2 else None
    if parts is None:
        raise ModelError("%s: %r is not a port" % (where, spec))
    host_ip = parts[0] if len(parts) == 3 else ""
    published = parts[-2] if len(parts) >= 2 else ""
    target = parts[-1]
    out = {"mode": "ingress"}
    if host_ip:
        out["host_ip"] = host_ip
    out["target"] = port_number(target, where)
    if published:
        out["published"] = published
    out["protocol"] = proto or "tcp"
    return [out]


def volume(spec, named, where):
    if isinstance(spec, dict):
        out = dict(only(spec, "volumes", where))
        for kind in ("bind", "volume", "tmpfs"):
            if out.get(kind) is not None:
                only(out[kind], kind, "%s.%s" % (where, kind))
        if out.get("type") == "bind":
            out.setdefault("bind", {})
            if "create_host_path" in out["bind"] and out["bind"]["create_host_path"] is True:
                out["bind"] = {k: v for k, v in out["bind"].items() if k != "create_host_path"}
        elif out.get("type") == "volume":
            out.setdefault("volume", {})
        elif out.get("type") == "tmpfs" and isinstance(out.get("tmpfs"), dict):
            tmpfs = dict(out["tmpfs"])
            if "size" in tmpfs:
                tmpfs["size"] = byte_size(tmpfs["size"], where)
            if isinstance(tmpfs.get("mode"), str):
                tmpfs["mode"] = int(tmpfs["mode"].replace("0o", ""), 8)
            out["tmpfs"] = tmpfs
        return out
    parts = str(spec).split(":")
    if len(parts) == 1:
        return {"type": "volume", "target": parts[0], "volume": {}}
    source, target, mode = parts[0], parts[1], (parts[2] if len(parts) > 2 else "")
    flags = mode.split(",") if mode else []
    if len(parts) > 3 or set(flags) - VOLUME_FLAGS:
        raise ModelError("%s: %r holds a flag other than %s" % (where, spec, ", ".join(sorted(VOLUME_FLAGS))))
    if source.startswith("/"):
        out = {"type": "bind", "source": source, "target": target}
        if "ro" in flags:
            out["read_only"] = True
        out["bind"] = {}
        return out
    if source not in named:
        raise ModelError("%s: service refers to undefined volume %s" % (where, source))
    out = {"type": "volume", "source": source, "target": target}
    if "ro" in flags:
        out["read_only"] = True
    out["volume"] = {"nocopy": True} if "nocopy" in flags else {}
    return out


def device(spec):
    if isinstance(spec, dict):
        return only(spec, "devices", "devices")
    parts = str(spec).split(":")
    return {"source": parts[0], "target": parts[1] if len(parts) > 1 else parts[0], "permissions": parts[2] if len(parts) > 2 else "rwm"}


def healthcheck(spec, where):
    out = {}
    test = only(spec, "healthcheck", where).get("test")
    if isinstance(test, str):
        test = ["CMD-SHELL", test]
    if test is not None:
        out["test"] = test
    for key in ("timeout", "interval", "start_period", "start_interval"):
        if key in spec:
            out[key] = go_duration(spec[key], "%s.%s" % (where, key))
    if "retries" in spec:
        out["retries"] = int(spec["retries"])
    if spec.get("disable"):
        out["disable"] = True
    return out


def depends(spec):
    if isinstance(spec, list):
        return {name: {"condition": "service_started", "required": True} for name in spec}
    out = {}
    for name, cond in (spec or {}).items():
        cond = only(cond or {}, "depends_on", "depends_on.%s" % name)
        if cond.get("condition", "service_started") not in CONDITIONS:
            raise ModelError("depends_on.%s: no condition %s" % (name, cond["condition"]))
        entry = {"condition": cond.get("condition", "service_started")}
        if "restart" in cond:
            entry["restart"] = bool(cond["restart"])
        entry["required"] = cond.get("required", True)
        out[name] = entry
    return out


def deploy(spec):
    """deploy as Compose prints it: a placement, and a GPU count of all as -1."""
    out = dict(spec)
    out.setdefault("placement", {})
    res = out.get("resources")
    if isinstance(res, dict) and isinstance(res.get("reservations"), dict):
        devices = []
        for d in res["reservations"].get("devices") or []:
            d = dict(d)
            if d.get("count") == "all":
                d["count"] = -1
            devices.append(d)
        out["resources"] = dict(res, reservations=dict(res["reservations"], devices=devices))
    return out


# Keys that take a list or a mapping, which Compose's schema refuses empty.
COLLECTIONS = {"environment", "labels", "ports", "volumes", "tmpfs", "depends_on", "networks", "extra_hosts",
               "devices", "cap_add", "cap_drop", "security_opt", "profiles"}


def normalise(spec, model, env, where):
    out = {}
    for key, value in spec.items():
        if key.startswith("x-"):
            continue
        w = "%s.%s" % (where, key)
        if value is None and key in COLLECTIONS:
            raise ModelError("%s has no value: give it a list or a mapping, or leave the key out, as Compose required"
                             % w)
        if key == "environment":
            out[key] = as_dict(value, w, env)
        elif key == "labels":
            out[key] = as_dict(value, w)
        elif key == "ports":
            ports = []
            for p in (p for item in value for p in port(item, w)):
                if p not in ports:
                    ports.append(p)
            out[key] = ports
        elif key == "volumes":
            out[key] = [volume(item, model["volumes"], w) for item in value]
        elif key == "tmpfs":
            out[key] = value if isinstance(value, list) else [value]
        elif key == "healthcheck":
            out[key] = healthcheck(value, w)
        elif key in ("command", "entrypoint"):
            out[key] = split_command(value)
        elif key == "depends_on":
            out[key] = depends(value)
        elif key == "networks":
            out[key] = {n: v and only(v, "networks", "%s.%s" % (w, n)) for n, v in (value.items() if isinstance(value, dict) else ((n, None) for n in value))}
        elif key == "extra_hosts":
            items = value.items() if isinstance(value, dict) else (re.split(r"[=:]", str(v), maxsplit=1) for v in value)
            out[key] = ["%s=%s" % (h, ip) for h, ip in items]
        elif key == "devices":
            out[key] = [device(item) for item in value]
        elif key == "build":
            build = {"context": value} if isinstance(value, str) else dict(value)
            build.setdefault("dockerfile", "Dockerfile")
            if "args" in build:
                build["args"] = as_dict(build["args"], w + ".args")
            out[key] = build
        elif key in ("mem_limit", "memswap_limit", "shm_size"):
            out[key] = byte_size(value, w)
        elif key == "stop_grace_period":
            out[key] = go_duration(value, w)
        elif key == "pids_limit":
            out[key] = int(value)
        elif key == "deploy":
            out[key] = deploy(value)
        else:
            out[key] = value
    out.setdefault("command", None)
    out.setdefault("entrypoint", None)
    if "networks" not in out and "network_mode" not in out:
        out["networks"] = {"default": None}
    return out


def build_model(directory, files=(), profiles=()):
    directory = Path(directory).resolve()
    env = {**dotenv(directory / ".env"), **os.environ}
    if not files:
        files = [f for f in env.get("COMPOSE_FILE", "compose.yaml").split(os.pathsep) if f]
    model = {"name": "", "services": {}, "networks": {}, "volumes": {}}
    for i, f in enumerate(files):
        model["_override"] = i > 0
        gather((directory / f).resolve(), env, directory, model, set())
    model.pop("_override", None)
    model.pop("_included", None)
    project = model["name"] or re.sub(r"[^a-z0-9_-]", "", directory.name.lower())
    active = set(profiles) or {p.strip() for p in env.get("COMPOSE_PROFILES", "").split(",") if p.strip()}
    services = {}
    for name, spec in model["services"].items():
        names = spec.get("profiles") or []
        if names and "*" not in active and not active & set(names):
            continue
        services[name] = normalise(dict(spec), model, env, "services.%s" % name)
    used_networks = {n for s in services.values() for n in (s.get("networks") or {})}
    networks = {}
    for name in sorted(used_networks):
        spec = dict(model["networks"].get(name) or {})
        if name not in model["networks"] and name != "default":
            raise ModelError("service refers to undefined network %s" % name)
        entry = {"name": spec.get("name") or "%s_%s" % (project, name)}
        entry["ipam"] = spec.get("ipam") or {}
        if spec.get("external"):
            entry["external"] = True
        for k, v in spec.items():
            if k not in ("name", "ipam", "external"):
                entry[k] = v
        networks[name] = entry
    volumes = {}
    for name, spec in model["volumes"].items():
        if not any(v.get("type") == "volume" and v.get("source") == name for s in services.values() for v in s.get("volumes") or []):
            continue
        spec = dict(spec or {})
        entry = {"name": spec.get("name") or "%s_%s" % (project, name)}
        if spec.get("external"):
            entry["external"] = True
        volumes[name] = entry
    for name, svc in services.items():
        for dep, cond in (svc.get("depends_on") or {}).items():
            if dep not in services and cond.get("required", True) and dep in model["services"]:
                raise ModelError("service %s depends on %s, whose profile is off" % (name, dep))
            if dep not in model["services"]:
                raise ModelError("service %s depends on undefined service %s" % (name, dep))
    out = {"name": project, "services": services}
    if networks:
        out["networks"] = networks
    if volumes:
        out["volumes"] = volumes
    out.update(model.get("extensions") or {})
    return out


UNIT_KEYS = {"image", "container_name", "restart", "environment", "labels", "ports", "volumes", "tmpfs",
             "healthcheck", "command", "entrypoint", "depends_on", "networks", "network_mode", "extra_hosts",
             "devices", "build", "pull_policy", "cap_add", "cap_drop", "security_opt", "pids_limit", "read_only",
             "user", "init", "stop_grace_period", "mem_limit", "memswap_limit", "deploy", "profiles"}


def literal(value):
    """A value Quadlet copies into ExecStart, where systemd expands $NAME and %n: both doubled."""
    return str(value).replace("%", "%%").replace("$", "$$")


def word(value):
    """One word of a key Quadlet splits as systemd does: quoted where it must be, then literal()."""
    text = literal(value)
    if text and not re.search(r"[\s\"'\\]", text):
        return text
    return '"%s"' % text.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")


def seconds(duration):
    nanos = 0
    for n, u in DURATION.findall(duration):
        nanos += float(n) * {"ns": 1, "us": 1e3, "µs": 1e3, "ms": 1e6, "s": 1e9, "m": 60e9, "h": 3600e9}[u]
    return max(0, int(round(nanos / 1e9)))


# Docker's tmpfs starts empty. Podman's copies up what the image holds at that
# path unless told notmpcopyup, and a file it copies keeps the image's owner:
# OpenGym's nginx, as PUID, could not write over the default.conf copied into
# its conf.d, and stopped at start (observed on Podman 5.4.2). Every tmpfs the
# stacks declare was written for Docker's, so each is made empty.
TMPFS_EMPTY = "notmpcopyup"


def tmpfs_option(entry, user, where):
    """A Compose tmpfs line as Podman's: uid= and gid= become U, which Podman takes as the container's user,
    and the tmpfs starts empty, as Docker's did."""
    path, _, opts = entry.partition(":")
    kept, owner = [], {}
    for opt in [o for o in opts.split(",") if o]:
        k, _, v = opt.partition("=")
        if k in ("uid", "gid"):
            owner[k] = v
        else:
            kept.append(opt)
    if owner:
        uid, _, gid = (user or "").partition(":")
        if owner.get("uid") != uid or owner.get("gid", gid) != (gid or uid):
            raise ModelError("%s: %s belongs to %s:%s, not the service's user %r, and Podman's tmpfs takes no uid=" % (
                where, path, owner.get("uid"), owner.get("gid"), user or "the image's"))
        kept.append("U")
    kept.append(TMPFS_EMPTY)
    return "%s:%s" % (path, ",".join(kept))


# Podman 5.4.2 ends no check that hangs. It holds a check to its HealthTimeout
# once the command has ended, and starts no other until then, so a container
# whose server takes a connection and never answers keeps the health it had
# for as long as the client waits: curl for good, GNU's wget 15 minutes a try,
# 20 tries. So the two clients the stacks' checks use are given the check's
# timeout themselves, ahead of the options the stack gives them, whose last
# word counts. tools/estate.py check refuses any other that nothing ends.
HEALTH_CLIENTS = {"curl": "--max-time %d", "wget": "-t 1 -T %d"}


def health_cmd(test, timeout="30s"):
    if not test or test[0] == "NONE":
        return "none"
    limit = {client: options % max(1, seconds(timeout)) for client, options in HEALTH_CLIENTS.items()}
    if test[0] == "CMD":
        return json.dumps([test[1], *limit.get(test[1], "").split(), *test[2:]])
    if test[0] == "CMD-SHELL":
        return json.dumps(["CMD-SHELL", re.sub(r"(?<![\w./-])(%s)(?=\s)" % "|".join(limit), lambda m: "%s %s" % (m[1], limit[m[1]]),
                                               " ".join(test[1:]))])
    return json.dumps(test)


def gated(model):
    """Each service another waits for until healthy, and each one another waits for to finish."""
    healthy, oneshot = set(), set()
    for svc in model["services"].values():
        for dep, cond in (svc.get("depends_on") or {}).items():
            if cond.get("condition") == "service_healthy":
                healthy.add(dep)
            elif cond.get("condition") == "service_completed_successfully":
                oneshot.add(dep)
    return healthy, oneshot


def unit_of(name, model):
    """A service's unit, named for its container: gw-traefik.service, never a
    bare traefik.service that a package of the host's could also install."""
    svc = model["services"][name]
    return svc.get("container_name", "%s-%s" % (model["name"], name))


def container_unit(name, svc, model, opts, healthy, oneshot):
    where = "services.%s" % name
    unknown = sorted(set(svc) - UNIT_KEYS)
    if unknown:
        raise ModelError("%s: %s, which tools/quadlet.py does not render" % (where, ", ".join(unknown)))
    unit, ctr, service, needs = [], [], [], []
    target = opts["target"]
    unit.append("Description=%s %s" % (model["name"], name))
    unit.append("PartOf=%s.target" % target)
    # A dependency is pulled in and waited for, as Compose started and waited
    # for it, and its restarts are its own: Requires= would restart the
    # dependent with every restart of what it depends on, which Compose never
    # did, and leave it down for good when that failed to start at boot, where
    # Restart= brings a dependent that started without it back once it is up.
    # restart: true asks for the first of those, and gets it.
    for dep, cond in (svc.get("depends_on") or {}).items():
        if dep not in model["services"]:
            continue
        kind = "Requires" if cond.get("restart") else "Wants"
        unit.append("%s=%s.service" % (kind, unit_of(dep, model)))
        unit.append("After=%s.service" % unit_of(dep, model))
        if cond.get("restart"):
            unit.append("PartOf=%s.service" % unit_of(dep, model))
    image = svc.get("image")
    if not image:
        raise ModelError("%s: no image" % where)
    built = {s.get("image") for s in model["services"].values() if s.get("build")}
    if svc.get("build") or image in built:
        ctr.append("Image=localhost/%s" % image)
    else:
        if not re.match(r"[a-z0-9.-]+\.[a-z]{2,}(?::\d+)?/", image):
            raise ModelError("%s: %s names no registry, and Podman resolves a short name by asking" % (where, image))
        ctr.append("Image=%s" % image)
    if svc.get("pull_policy") == "never" or svc.get("build") or image in built:
        ctr.append("Pull=never")
    ctr.append("ContainerName=%s" % unit_of(name, model))
    if svc.get("environment"):
        ctr.append("EnvironmentFile=%s/%s.env" % (opts["env_dir"], unit_of(name, model)))
    user = svc.get("user")
    if user:
        uid, _, gid = str(user).partition(":")
        ctr.append("User=%s" % uid)
        if gid:
            ctr.append("Group=%s" % gid)
        if opts["rootless"] and uid.isdigit() and gid.isdigit():
            ctr.append("UserNS=keep-id:uid=%s,gid=%s" % (uid, gid))
    mode = svc.get("network_mode")
    if mode:
        if mode.startswith("service:"):
            ctr.append("Network=%s.container" % unit_of(mode.split(":", 1)[1], model))
        elif mode in ("none", "host"):
            ctr.append("Network=%s" % mode)
        elif mode == "bridge":
            ctr.append("Network=%s" % ("pasta" if opts["rootless"] else "podman"))
        elif mode == "pasta" and opts["rootless"]:
            ctr.append("Network=pasta")
        else:
            raise ModelError("%s: network_mode %s" % (where, mode))
    for net, spec in (svc.get("networks") or {}).items():
        real = model["networks"][net]["name"]
        extra = []
        if spec and spec.get("ipv4_address"):
            extra.append("ip=%s" % spec["ipv4_address"])
        for alias in (spec or {}).get("aliases") or []:
            extra.append("alias=%s" % alias)
        ctr.append("Network=%s%s" % (real, (":" + ",".join(extra)) if extra else ""))
    for p in svc.get("ports") or []:
        ctr.append("PublishPort=%s%s%d/%s" % ((p["host_ip"] + ":") if p.get("host_ip") else "",
                                               (p["published"] + ":") if p.get("published") else "", p["target"], p["protocol"]))
    for v in svc.get("volumes") or []:
        flags = []
        if v.get("read_only"):
            flags.append("ro")
        if v["type"] == "bind":
            ctr.append("Volume=%s:%s%s" % (literal(v["source"]), v["target"], (":" + ",".join(flags)) if flags else ""))
        elif v["type"] == "volume":
            if (v.get("volume") or {}).get("nocopy"):
                flags.append("nocopy")
            real = model["volumes"][v["source"]]["name"]
            if model["volumes"][v["source"]].get("external"):
                needs.append(real)
            ctr.append("Volume=%s:%s%s" % (real, v["target"], (":" + ",".join(flags)) if flags else ""))
        elif v["type"] == "tmpfs":
            t = v.get("tmpfs") or {}
            parts = (["size=%s" % t["size"]] if "size" in t else []) + (["mode=%o" % t["mode"]] if "mode" in t else [])
            ctr.append("Tmpfs=%s:%s" % (v["target"], ",".join(parts + [TMPFS_EMPTY])))
        else:
            raise ModelError("%s: a %s volume" % (where, v["type"]))
    for entry in svc.get("tmpfs") or []:
        ctr.append("Tmpfs=%s" % tmpfs_option(entry, user, where))
    if svc.get("read_only"):
        ctr.append("ReadOnly=true")
        ctr.append("ReadOnlyTmpfs=false")
    for cap in svc.get("cap_drop") or []:
        ctr.append("DropCapability=%s" % cap.lower())
    for cap in svc.get("cap_add") or []:
        ctr.append("AddCapability=%s" % cap)
    for opt in svc.get("security_opt") or []:
        if opt.replace("=", ":") in ("no-new-privileges:true", "no-new-privileges"):
            ctr.append("NoNewPrivileges=true")
        else:
            raise ModelError("%s: security_opt %s" % (where, opt))
    if "pids_limit" in svc:
        ctr.append("PidsLimit=%d" % svc["pids_limit"])
    if svc.get("init"):
        ctr.append("RunInit=true")
    for d in svc.get("devices") or []:
        ctr.append("AddDevice=%s:%s%s" % (d["source"], d["target"], (":" + d["permissions"]) if d.get("permissions") and d["permissions"] != "rwm" else ""))
    for h in svc.get("extra_hosts") or []:
        host, _, ip = h.partition("=")
        ctr.append("AddHost=%s:%s" % (host, ip))
    for k, v in sorted((svc.get("labels") or {}).items()):
        ctr.append("Label=%s" % word("%s=%s" % (k, v)))
    hc = svc.get("healthcheck")
    if hc and hc.get("disable"):
        ctr.append("HealthCmd=none")
    elif hc:
        cmd = literal(health_cmd(hc.get("test"), hc.get("timeout", "30s")))
        ctr.append("HealthCmd=%s" % cmd)
        for key, unit_key in (("interval", "HealthInterval"), ("timeout", "HealthTimeout"), ("start_period", "HealthStartPeriod")):
            if hc.get(key):
                ctr.append("%s=%s" % (unit_key, hc[key]))
        if "retries" in hc:
            ctr.append("HealthRetries=%d" % hc["retries"])
        # Podman's first check waits a whole interval (observed on 5.4.2).
        # start_interval becomes Podman's startup check, the same command run
        # at that pace until it first passes, which marks the container
        # healthy and hands over to the check above.
        if hc.get("start_interval"):
            ctr.append("HealthStartupCmd=%s" % cmd)
            ctr.append("HealthStartupInterval=%s" % hc["start_interval"])
            if hc.get("timeout"):
                ctr.append("HealthStartupTimeout=%s" % hc["timeout"])
    args = []
    if svc.get("mem_limit"):
        args.append("--memory=%s" % svc["mem_limit"])
    if svc.get("memswap_limit"):
        args.append("--memory-swap=%s" % svc["memswap_limit"])
    # A reserved GPU is all of deploy a unit carries. Its limits, passed over
    # in silence, would leave a service with none while its stack names one.
    rest = {k: v for k, v in (svc.get("deploy") or {}).items() if v}
    resources = dict(rest.pop("resources", {}))
    reserved = dict(resources.pop("reservations", None) or {})
    devices = reserved.pop("devices", None) or []
    lost = [*rest, *("resources.%s" % k for k in resources), *("resources.reservations.%s" % k for k in reserved)]
    if lost:
        raise ModelError("%s: no unit carries deploy's %s. A memory limit is mem_limit" % (where, ", ".join(lost)))
    for dev in devices:
        if dev.get("driver") != "nvidia" or "gpu" not in (dev.get("capabilities") or []):
            raise ModelError("%s: a reserved device other than NVIDIA's GPUs" % where)
        ctr.append("AddDevice=nvidia.com/gpu=all")
        # The toolkit's nvidia-cdi-refresh writes that device's spec as each
        # boot loads the driver, and the unit fails to start without it.
        if "After=nvidia-cdi-refresh.service" not in unit:
            unit.append("After=nvidia-cdi-refresh.service")
    if args:
        ctr.append("PodmanArgs=%s" % " ".join(word(a) for a in args))
    if svc.get("entrypoint"):
        ctr.append("Entrypoint=%s" % literal(json.dumps(svc["entrypoint"])))
    if svc.get("command"):
        ctr.append("Exec=%s" % " ".join(word(a) for a in svc["command"]))
    if svc.get("stop_grace_period"):
        ctr.append("StopTimeout=%d" % seconds(svc["stop_grace_period"]))
    # A volume the stacks declare external is made by the host step, and
    # Compose refused to start without it. Podman makes a missing one, empty,
    # as it starts the container (observed), so a lost volume would come back
    # blank under a service that sets itself up afresh on it: the unit
    # refuses to start instead, naming the volume.
    for real in dict.fromkeys(needs):
        service.append("ExecStartPre=/usr/bin/podman volume inspect --format {{.Name}} %s" % real)
    if name in oneshot:
        service.append("Type=oneshot")
        service.append("RemainAfterExit=yes")
    restart = {"unless-stopped": "always", "always": "always", "on-failure": "on-failure", "no": "no"}.get(svc.get("restart", "no"))
    if not restart:
        raise ModelError("%s: restart %s" % (where, svc["restart"]))
    service.append("Restart=%s" % restart)
    if name in healthy:
        if not hc or hc.get("disable"):
            raise ModelError("%s: another service waits for it to be healthy, and it has no healthcheck" % where)
        service.append("ExecStartPost=/usr/bin/podman wait --condition=healthy %s" % unit_of(name, model))
        every = hc.get("start_interval") or hc.get("interval", "30s")
        budget = seconds(hc.get("start_period", "0s")) + (seconds(every) + seconds(hc.get("timeout", "30s"))) * (hc.get("retries", 3) + 1)
        service.append("TimeoutStartSec=%d" % max(300, budget + 60))
    else:
        service.append("TimeoutStartSec=300")
    if opts["rootless"] and opts.get("egress") and any(model["networks"].get(n) for n in (svc.get("networks") or {})):
        service.append("ExecStartPost=/usr/bin/podman unshare --rootless-netns /usr/sbin/nft -f %s" % opts["egress"])
    lines = ["# Rendered by tools/quadlet.py from %s's stacks. Edit the stack, not this file." % model["name"], "",
             "[Unit]"] + unit + ["", "[Container]"] + ctr + ["", "[Service]"] + service + ["", "[Install]",
             "WantedBy=%s.target" % target, ""]
    return "\n".join(lines)


def env_file(svc, where):
    lines = []
    for k, v in (svc.get("environment") or {}).items():
        if "\n" in v:
            raise ModelError("%s: %s holds a newline, which an env file cannot" % (where, k))
        lines.append("%s=%s" % (k, v))
    return "\n".join(lines) + "\n"


def render_units(directory, out, profiles=(), files=(), rootless=False, env_dir=None, target=None, egress=None):
    model = build_model(directory, files, profiles)
    target = target or model["name"]
    opts = {"rootless": rootless, "env_dir": env_dir or "/etc/selfhost-%s/env" % model["name"], "target": target,
            "egress": egress}
    healthy, oneshot = gated(model)
    out = Path(out)
    (out / "env").mkdir(parents=True, exist_ok=True)
    written = []
    for name, svc in model["services"].items():
        unit = unit_of(name, model)
        if "%s.container" % unit in written:
            raise ModelError("services.%s: another service is %s too" % (name, unit))
        (out / ("%s.container" % unit)).write_text(container_unit(name, svc, model, opts, healthy, oneshot), encoding="utf-8")
        written.append("%s.container" % unit)
        if svc.get("environment"):
            path = out / "env" / ("%s.env" % unit)
            path.write_text(env_file(svc, "services.%s" % name), encoding="utf-8")
            os.chmod(path, 0o600)
    wanted = "default.target" if rootless else "multi-user.target"
    (out / ("%s.target" % target)).write_text("\n".join([
        "# Rendered by tools/quadlet.py: every unit of %s's stacks." % model["name"], "",
        "[Unit]", "Description=%s's stacks" % model["name"], "", "[Install]", "WantedBy=%s" % wanted, ""]), encoding="utf-8")
    return written


def run_args(name, svc, model, env_path, rootless=False, run_name=None, command=True):
    """podman run's arguments for one run of a service, as docker compose run --rm ran it."""
    where = "services.%s" % name
    unknown = sorted(set(svc) - UNIT_KEYS)
    if unknown:
        raise ModelError("%s: %s, which tools/quadlet.py does not render" % (where, ", ".join(unknown)))
    # Named as docker compose run named a one-off, so that two runs, or a
    # run beside the service's own container, never meet on one name.
    args = ["--name", run_name or "%s-run-%s" % (unit_of(name, model), secrets.token_hex(6))]
    built = {s.get("image") for s in model["services"].values() if s.get("build")}
    if svc.get("environment") and env_path:
        args += ["--env-file", env_path]
    user = svc.get("user")
    if user:
        args += ["--user", str(user)]
        uid, _, gid = str(user).partition(":")
        if rootless and uid.isdigit() and gid.isdigit():
            args += ["--userns", "keep-id:uid=%s,gid=%s" % (uid, gid)]
    mode = svc.get("network_mode")
    if mode == "bridge":
        args += ["--network", "pasta" if rootless else "podman"]
    elif mode in ("none", "host") or (mode == "pasta" and rootless):
        args += ["--network", mode]
    elif mode and mode.startswith("service:"):
        # A namespace member's run joins no network. Its peer's namespace
        # would need the peer running, and would put the run on the tunnel,
        # for a run that only writes the member's own files: autobrr's
        # account, before autobrr first serves (media/scripts/autobrr-account.sh).
        args += ["--network", "none"]
    elif mode:
        raise ModelError("%s: network_mode %s in a run" % (where, mode))
    for net, spec in (svc.get("networks") or {}).items():
        extra = ["ip=%s" % spec["ipv4_address"]] if spec and spec.get("ipv4_address") else []
        args += ["--network", model["networks"][net]["name"] + ((":" + ",".join(extra)) if extra else "")]
    for v in svc.get("volumes") or []:
        flags = ["ro"] if v.get("read_only") else []
        if v["type"] == "bind":
            args += ["--volume", "%s:%s%s" % (v["source"], v["target"], (":" + ",".join(flags)) if flags else "")]
        elif v["type"] == "volume":
            if (v.get("volume") or {}).get("nocopy"):
                flags.append("nocopy")
            args += ["--volume", "%s:%s%s" % (model["volumes"][v["source"]]["name"], v["target"], (":" + ",".join(flags)) if flags else "")]
        elif v["type"] == "tmpfs":
            t = v.get("tmpfs") or {}
            parts = (["size=%s" % t["size"]] if "size" in t else []) + (["mode=%o" % t["mode"]] if "mode" in t else [])
            args += ["--tmpfs", v["target"] + ((":" + ",".join(parts)) if parts else "")]
    for entry in svc.get("tmpfs") or []:
        args += ["--tmpfs", tmpfs_option(entry, user, where)]
    if svc.get("read_only"):
        args += ["--read-only", "--read-only-tmpfs=false"]
    for cap in svc.get("cap_drop") or []:
        args += ["--cap-drop", cap]
    for cap in svc.get("cap_add") or []:
        args += ["--cap-add", cap]
    for opt in svc.get("security_opt") or []:
        args += ["--security-opt", "no-new-privileges" if opt.startswith("no-new-privileges") else opt]
    if "pids_limit" in svc:
        args += ["--pids-limit", str(svc["pids_limit"])]
    if svc.get("init"):
        args.append("--init")
    for h in svc.get("extra_hosts") or []:
        host, _, ip = h.partition("=")
        args += ["--add-host", "%s:%s" % (host, ip)]
    if svc.get("mem_limit"):
        args.append("--memory=%s" % svc["mem_limit"])
    if svc.get("entrypoint"):
        args += ["--entrypoint", json.dumps(svc["entrypoint"])]
    image = svc.get("image")
    if svc.get("build") or image in built:
        args += ["--pull", "never", "localhost/%s" % image]
    else:
        args.append(image)
    return args + ((svc.get("command") or []) if command else [])


def escaped(node):
    """The model as Compose prints it: a literal $ written $$, so the output reads back the same."""
    if isinstance(node, str):
        return node.replace("$", "$$")
    if isinstance(node, list):
        return [escaped(v) for v in node]
    if isinstance(node, dict):
        return {k: escaped(v) for k, v in node.items()}
    return node


def main(argv):
    if not argv or argv[0] not in ("config", "units", "env", "run-args"):
        print(__doc__.strip(), file=sys.stderr)
        return 2
    cmd, args = argv[0], argv[1:]
    files, profiles, flags, rest = [], [], set(), []
    fmt = "yaml"
    i = 0
    while i < len(args):
        a = args[i]
        if a in ("-f", "--file"):
            files.append(args[i + 1]); i += 2; continue
        if a == "--profile":
            profiles.append(args[i + 1]); i += 2; continue
        if a == "--format":
            fmt = args[i + 1]; i += 2; continue
        if a in ("--env-dir", "--target", "--egress", "--env-file", "--name"):
            i += 2; continue
        if a.startswith("-"):
            flags.add(a); i += 1; continue
        rest.append(a); i += 1
    try:
        if cmd == "config":
            directory = rest[0] if rest else "."
            model = build_model(directory, files, profiles)
            if "-q" in flags or "--quiet" in flags:
                return 0
            if "--profiles" in flags:
                raw = build_model(directory, files, ["*"])
                names = sorted({p for s in raw["services"].values() for p in s.get("profiles") or []})
                print("\n".join(names))
                return 0
            if "--images" in flags:
                built = {s.get("image") for s in model["services"].values() if s.get("build")}
                images = {s["image"] for s in model["services"].values() if s.get("image")}
                if "--pulled" in flags:
                    images -= built
                print("\n".join(sorted(images)))
                return 0
            shown = escaped(model)
            print(json.dumps(shown, indent=2) if fmt == "json" else yaml.safe_dump(shown, sort_keys=False, default_flow_style=False), end="" if fmt != "json" else "\n")
            return 0
        if cmd in ("env", "run-args"):
            if len(rest) != 2:
                print(__doc__.strip(), file=sys.stderr)
                return 2
            model = build_model(rest[0], files, profiles or ["*"])
            svc = model["services"].get(rest[1])
            if svc is None:
                raise ModelError("no service %s" % rest[1])
            if cmd == "env":
                sys.stdout.write(env_file(svc, "services.%s" % rest[1]))
                return 0
            given = lambda flag: next((args[k + 1] for k, a in enumerate(args[:-1]) if a == flag), None)
            out = run_args(rest[1], svc, model, given("--env-file"), "--rootless" in flags, given("--name"),
                           "--no-command" not in flags)
            sys.stdout.write("\0".join(out) + "\0")
            return 0
        if cmd == "units":
            if len(rest) != 2:
                print(__doc__.strip(), file=sys.stderr)
                return 2
            def value(flag):
                return next((args[k + 1] for k, a in enumerate(args[:-1]) if a == flag), None)
            written = render_units(rest[0], rest[1], profiles, files, "--rootless" in flags,
                                   value("--env-dir"), value("--target"), value("--egress"))
            print("wrote %d units to %s" % (len(written), rest[1]))
            return 0
    except ModelError as e:
        print("error: %s" % e, file=sys.stderr)
        return 1
    return 2


def warned(argv):
    """main(), with each variable nothing set named once on stderr, as Compose names it."""
    rc = main(argv)
    for name in sorted(UNSET):
        print('warning: The "%s" variable is not set. Defaulting to a blank string.' % name, file=sys.stderr)
    return rc


if __name__ == "__main__":
    sys.exit(warned(sys.argv[1:]))
