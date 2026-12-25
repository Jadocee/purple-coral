"""nginx configuration without its IPv6 listens, for a machine whose kernel
has no IPv6, where nginx stops at the first of them:

  no-ipv6.py TREE CA_BUNDLE OUT

Reads what each nginx image of the apps VM holds under /etc/nginx from its
registry, by the digest the tree pins, writes each file that listens on
[::] to OUT without that line, and prints "<service> <path> <file>" for it.
Docker Hub's images are read from Google's mirror. Standard library only.
"""
import gzip
import io
import json
import os
import re
import ssl
import sys
import tarfile
import urllib.error
import urllib.request

tree, cas, out = sys.argv[1:4]
TLS = ssl.create_default_context(cafile=cas)
TYPES = ", ".join(["application/vnd.oci.image.index.v1+json", "application/vnd.docker.distribution.manifest.list.v2+json",
                   "application/vnd.oci.image.manifest.v1+json", "application/vnd.docker.distribution.manifest.v2+json"])
PIN = r"((?:docker\.io|ghcr\.io)/[^\s@:]+:[^\s@]+@sha256:[0-9a-f]{64})"
LISTEN = re.compile(r"^\s*listen\s+[^;]*\[::\][^;]*;[^\n]*\n", re.M)


def read(path):
    with open(os.path.join(tree, path), encoding="utf-8") as f:
        return f.read()


def images():
    for name in ("bentopdf", "it-tools"):
        yield name, re.search("^FROM " + PIN, read("apps/images/%s/Dockerfile" % name), re.M)[1]
    yield "privatebin", re.search(r"image:\s*(docker\.io/privatebin/[^\s@]+@sha256:[0-9a-f]{64})", read("apps/stacks/extras.yaml"))[1]


class Registry:
    def __init__(self, image):
        where, self.digest = image.split("@")
        host, rest = where.split("/", 1)
        self.repo = rest.rsplit(":", 1)[0]
        self.host = "mirror.gcr.io" if host == "docker.io" else host
        self.token = None

    def get(self, what, accept="*/*"):
        head = {"Accept": accept}
        if self.token:
            head["Authorization"] = "Bearer " + self.token
        try:
            return urllib.request.urlopen(urllib.request.Request("https://%s/v2/%s/%s" % (self.host, self.repo, what), headers=head), timeout=120, context=TLS)
        except urllib.error.HTTPError as exc:
            if exc.code != 401 or self.token:
                raise
            ask = dict(re.findall(r'(\w+)="([^"]*)"', exc.headers["WWW-Authenticate"]))
            with urllib.request.urlopen("%s?service=%s&scope=repository:%s:pull" % (ask["realm"], ask.get("service", ""), self.repo), timeout=60, context=TLS) as r:
                said = json.load(r)
            self.token = said.get("token") or said["access_token"]
            return self.get(what, accept)

    def layers(self):
        m = json.load(self.get("manifests/" + self.digest, TYPES))
        if "manifests" in m:
            amd = next(x["digest"] for x in m["manifests"] if x.get("platform", {}).get("architecture") == "amd64" and x["platform"]["os"] == "linux")
            m = json.load(self.get("manifests/" + amd, TYPES))
        return [layer["digest"] for layer in m["layers"]]


for name, image in images():
    registry, seen, count = Registry(image), set(), 0
    for digest in reversed(registry.layers()):
        with registry.get("blobs/" + digest) as blob, tarfile.open(fileobj=gzip.GzipFile(fileobj=blob), mode="r|") as tar:
            for member in tar:
                path = member.name.removeprefix("./")
                if not path.startswith("etc/nginx/") or path in seen:
                    continue
                seen.add(path)
                if not member.isfile():
                    continue
                text = tar.extractfile(member).read().decode(errors="replace")
                if LISTEN.search(text):
                    count += 1
                    to = "nginx-%s-%d.conf" % (name, count)
                    with open(os.path.join(out, to), "w", encoding="utf-8") as f:
                        f.write(LISTEN.sub("", text))
                    print(name, "/" + path, to, flush=True)
    if not count:
        print("note: no nginx file of %s listens on IPv6" % name, file=sys.stderr)
