"""The OpenID clients the gateway gives its apps, for the stand-in of it
(lan.py), as JSON: each one's secret from the Pi's .env, its application's
slug, and the addresses it may send a browser back to.

  clients.py ACCESS_YAML ENV DOMAIN

Standard library only, so the blueprint is read as the text it is.
"""
import json
import re
import sys

blueprint, env, domain = open(sys.argv[1], encoding="utf-8").read(), {}, sys.argv[3]
for line in open(sys.argv[2], encoding="utf-8"):
    key, eq, value = line.rstrip("\n").partition("=")
    if eq and not key.startswith("#"):
        env[key] = value
entries = re.split(r"^    - (?=model: )", blueprint, flags=re.M)
slugs = {}
for entry in entries:
    slug, provider = re.search(r"identifiers: \{slug: ([\w-]+)\}", entry), re.search(r"provider: !KeyOf ([\w-]+)", entry)
    if slug and provider:
        slugs[provider[1]] = slug[1]
clients = {}
for entry in entries:
    if not entry.startswith("model: authentik_providers_oauth2.oauth2provider"):
        continue
    name, client, secret = (re.search(pattern, entry, re.M) for pattern in (r"^      id: ([\w-]+)$", r"client_id: (\w+)$", r"client_secret: !Env (\w+)$"))
    if name and client and secret and env.get(secret[1]):
        clients[client[1]] = {"slug": slugs[name[1]], "secret": env[secret[1]],
                              "redirects": [url % domain for url in re.findall(r"url: !Format \[(https://[\w.]+%s[^,]*), !Context domain\]", entry)]}
json.dump(clients, sys.stdout, indent=1)
