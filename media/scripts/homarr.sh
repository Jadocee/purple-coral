#!/usr/bin/env bash
# Homarr, the household's dashboard, as config/static/homarr/dashboard.yaml
# declares it, through Homarr's API:
#   the account      - homarr-converge, the only local one, made with its API
#                      key on a one-off that publishes nothing, before Homarr
#                      first serves anyone. Its password is never kept
#   settings         - the server's, its custom CSS from its own file, its
#                      background jobs, its search engine, its assistant off,
#                      and no invite or other key
#   header           - the banner image atop the boards, uploaded as a media
#                      named for its content, and the rule naming it that
#                      ends the custom CSS
#   apps             - the links on the boards, and what Homarr pings for
#                      each. One with vm: is the apps or personal VM's,
#                      linked while LINK_APPS or LINK_PERSONAL names it, and
#                      never pinged
#   integrations     - the services the boards read, each with its key from
#                      .env. One whose key is made in its own app waits for it
#   groups           - Authentik's, one of them acting through every integration
#   boards           - private, their items, who may view them, home boards,
#                      and the other VMs' links below every widget
#   costs            - the cost summary a board's notebook shows, worked out
#                      here from the declared figures
#   sign-in          - Authentik alone, and its discovery document as Homarr
#                      reaches it
#
#   ./scripts/homarr.sh               converge. Makes the account first if Homarr's database needs it
#   ./scripts/homarr.sh --bootstrap   only make the account and its key, if Homarr's database needs it
#   ./scripts/homarr.sh --check       report drift, change nothing
#   ./scripts/homarr.sh --expected    print the declaration as it resolves, as JSON, without Podman
#
# With the homarr profile off it does nothing and says so, but for
# --expected, which validate.sh runs whatever the profiles. Root, but for
# --expected: the stack is root's Podman. Exits 0 when Homarr is as
# declared, 1 on drift or a failure, 2 when it cannot run.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

mode=converge
case "${1:-}" in
  --check) mode=check ;;
  --bootstrap) mode=bootstrap ;;
  --expected) mode=expected ;;
  '') ;;
  *) echo "usage: $0 [--check|--bootstrap|--expected]" >&2; exit 2 ;;
esac
[[ "${mode}" == expected ]] || require_root
load_env "${ROOT}/.env"

if [[ "${mode}" != expected ]] && ! profile_on homarr; then
  [[ "${mode}" == bootstrap ]] || echo "skip  Homarr is not configured (the homarr profile is off)"
  exit 0
fi
if [[ "${mode}" != bootstrap ]] && ! python3 -c 'import yaml' 2>/dev/null; then
  echo "PyYAML is missing, and config/static/homarr/dashboard.yaml is YAML: sudo apt install python3-yaml" >&2
  exit 2
fi

# The published port from this host, which never crosses the forward chain,
# and the one-off's address, which nothing publishes.
API="http://${VM_MEDIA_HOST}:7575"
BOOT="http://172.30.2.75:7575"
endpoint="https://auth.${DOMAIN}/application/o/homarr/"

# The API work for one mode. Every .env value reaches it in the environment,
# where load_env put it, never as an argument.
api() {
  MODE="$1" API="${API}" BOOT="${BOOT}" KEY="${HOMARR_API_KEY:-}" PROFILES="${COMPOSE_PROFILES:-}" \
  KNOWN="${KNOWN_PROFILES}" DECLARATION="${ROOT}/config/static/homarr/dashboard.yaml" ENV_FILE="${ROOT}/.env" \
    python3 - <<'PY'
import hashlib, http.cookiejar, json, os, re, secrets, string, subprocess, sys, time, urllib.error, urllib.parse, urllib.request

env = os.environ
mode = env["MODE"]
failed = False

def say(tag, text):
    print("%-5s %s" % (tag, text), flush=True)

def fail(text):
    global failed
    failed = True
    say("FAIL", text)

def drift(text):
    global failed
    if mode == "check":
        failed = True
        say("FAIL", "%s: make dashboard" % text)
        return False
    return True

def listed(names):
    names = sorted(str(n) for n in names)
    return ", ".join(names) if names else "none"

def changed(noun, done, gone):
    parts = ["the %s%s %s" % (noun, "s" if len(done) > 1 else "", listed(done))] if done else []
    parts += ["removed the %s%s %s" % (noun, "s" if len(gone) > 1 else "", listed(gone))] if gone else []
    return "; ".join(parts)

# What this script can converge, from Homarr's own definitions at v2.17.1: the
# integration kinds whose one secret is an API key (packages/definitions/src/
# integration.ts, secretKinds), and the widgets, each with the kinds it takes,
# whether it refuses to save without one, and how many it takes at most
# (widget-integration-map.ts). A notebook takes none, and holds only what this
# script writes from costs. A stats widget shows every figure its
# integrations' providers offer (packages/integrations/src/stats/providers).
KINDS = {"sonarr", "radarr", "lidarr", "readarr", "prowlarr", "qBittorrent", "sabNzbd", "bazarr", "autobrr", "jellyfin",
         "seerr", "jellystat"}
METRICS = {"autobrr": ("approvedPushes", "rejectedPushes", "filters", "indexers"),
           "jellystat": ("songs", "movies", "episodes", "other")}
WIDGETS = {"calendar": ({"sonarr", "radarr", "lidarr", "readarr"}, False, None),
           "downloads": ({"qBittorrent", "sabNzbd"}, True, None),
           "indexerManager": ({"prowlarr"}, True, None),
           "mediaMissing": ({"sonarr", "radarr"}, True, None),
           "mediaServer": ({"jellyfin"}, True, None),
           "mediaReleases": ({"jellyfin"}, True, None),
           "mediaRequests-requestList": ({"seerr"}, True, None),
           "mediaRequests-requestStats": ({"seerr"}, True, None),
           "bazarr": ({"bazarr"}, True, 1),
           "stats": (set(METRICS), True, None),
           "notebook": (set(), False, None)}
SECRETS = {"SONARR_API_KEY", "RADARR_API_KEY", "LIDARR_API_KEY", "BOOKSHELF_API_KEY", "PROWLARR_API_KEY",
           "QBITTORRENT_API_KEY", "SABNZBD_API_KEY", "BAZARR_API_KEY", "AUTOBRR_API_KEY", "JELLYFIN_API_KEY",
           "SEERR_API_KEY", "JELLYSTAT_API_KEY"}
# The keys that exist only in each app, after its first start, and what
# puts each in .env. setup.sh generates the rest. While one is
# empty, its integration waits for it, with every widget it leaves with none,
# and says so rather than fails.
LATER = {"BAZARR_API_KEY": "make firstrun adopts Bazarr's from its settings",
         "AUTOBRR_API_KEY": "make reload makes it as AUTOBRR_USER once autobrr serves",
         "JELLYFIN_API_KEY": "make reload's jellyfin step makes it as JELLYFIN_ADMIN_USER",
         "SEERR_API_KEY": "make firstrun completes Seerr's setup and adopts its key",
         "JELLYSTAT_API_KEY": "make firstrun makes it as JELLYSTAT_USER"}
# Every server setting Homarr defines, with its default (packages/server-
# settings/src/index.ts): the declaration's fields override these, and every
# other field is held to them. The analytics identity is Homarr's own, which
# no call sets, and so is the last release an administrator was shown as new,
# which with NO_EXTERNAL_CONNECTION Homarr never learns of
# (packages/request-handler/src/update-checker.ts at v2.17.1).
DEFAULTS = {"analytics": {"enableGeneral": True},
            "crawlingAndIndexing": {"noIndex": True, "noFollow": True, "noTranslate": True, "noSiteLinksSearchBox": False},
            "board": {"homeBoardId": None, "mobileHomeBoardId": None, "enableStatusByDefault": True, "forceDisableStatus": False},
            "user": {"enableGravatar": True}, "appearance": {"defaultColorScheme": "auto"},
            "branding": {"themeId": "default", "customTheme": None, "appName": "Homarr", "greeting": "",
                         "logoImageUrl": None, "faviconImageUrl": None, "signInBackgroundImageUrl": None,
                         "signInBackgroundOverlay": 0.55, "showSignInMarquee": True,
                         "authBranding": {"showAppName": True, "showLogo": True, "showGreeting": True}},
            "culture": {"defaultLocale": "en"}, "search": {"defaultSearchEngineId": None},
            "whatsNew": {"enabled": True}}
# The custom CSS is a custom theme's from v2.13.0, served while that theme is
# the one chosen: Homarr's own beneath it, as v2.13.0 made of the CSS it found
# (packages/validation/src/theme.ts, apps/nextjs/src/theme/branding.ts).
THEME = lambda css: {"preset": "default", "theme": {}, "customCss": css}
# The background jobs an administrator may switch off or reschedule, with the
# schedules Homarr gives them (packages/cron-jobs/src/jobs, cron-jobs-core/
# src/expressions.ts): ping lights the apps' status on the boards, and the
# icon updater does nothing with NO_EXTERNAL_CONNECTION. analytics, hidden,
# is listed by no call.
JOBS = {"iconsUpdater": "0 0 * * 1", "ping": "* * * * *"}
LAYOUTS = {"base": {"columnCount": 12, "breakpoint": 768}, "mobile": {"columnCount": 3, "breakpoint": 0}}
# A board's settings as createBoard left them up to v2.12.0 (packages/db/
# schema/sqlite.ts, boards, definitions/src/board.ts for the background's).
# From v2.13.0 it leaves the colours and the item radius unset, to follow the
# theme, whose radius is md, and keeps them on the boards it finds
# (migrations/sqlite/0054_board_theme_inheritance.sql): every board is held to
# these, so one made now looks as one made before. The colours are
# purplecoral's violet and coral, the accents custom.css's liquid glass is
# drawn in, from 2026-11-30 (Homarr's red and orange before).
BOARD = {"pageTitle": None, "metaTitle": None, "logoImageUrl": None, "faviconImageUrl": None,
         "backgroundImageUrl": None, "backgroundImageAttachment": "fixed", "backgroundImageRepeat": "no-repeat",
         "backgroundImageSize": "cover", "primaryColor": "#8b5cf6", "secondaryColor": "#ff6b5b", "opacity": 100,
         "customCss": None, "iconColor": None, "itemRadius": "lg", "disableStatus": False}
ADVANCED = {"title": None, "customCssClasses": [], "borderColor": ""}
EVERYONE, ADMINS, ACCOUNT = "everyone", "credentials-admin", "homarr-converge"
# The split: the household views, and the gateway's administrators
# alone act through the integrations and see qBittorrent's, SABnzbd's,
# Prowlarr's, Jellyfin's and Seerr's. Homarr asks the last two with their
# administrators' keys, so either would show every viewer what everyone
# watches or requests. SABnzbd's key runs its whole queue.
OPERATORS, OPERATED = "gateway-admins", {"qBittorrent", "sabNzbd", "prowlarr", "jellyfin", "seerr"}

# The VMs whose services a board may link, each while LINK_<VM> in .env
# names it, as the gateway's make vm-env writes it there.
LINKED = ("apps", "personal")

# A text's length as Homarr limits it: JavaScript's, in UTF-16 code units.
def js_len(s):
    return len(s.encode("utf-16-le")) // 2

# The images Homarr takes as a media, by the type the upload names, and the
# most it takes (packages/validation/src/media.ts). nginx in front allows
# more (client_max_body_size 256M). The type is read from a file's first
# bytes, never its name.
MEDIA_TYPES = {"image/png": "png", "image/jpeg": "jpg", "image/webp": "webp", "image/gif": "gif", "image/svg+xml": "svg"}
MEDIA_MAX = 32 * 1024 * 1024

def image_type(data):
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        return "image/png"
    if data.startswith(b"\xff\xd8\xff"):
        return "image/jpeg"
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "image/webp"
    if data[:6] in (b"GIF87a", b"GIF89a"):
        return "image/gif"
    head = data[:4096]
    head = head[3:] if head.startswith(b"\xef\xbb\xbf") else head
    if re.match(rb"\s*(<\?xml[^>]*\?>\s*)?(<!--.*?-->\s*|<!DOCTYPE[^>\[]*(\[[^\]]*\])?\s*>\s*)*<svg[\s>/]", head, re.S):
        return "image/svg+xml"
    return None

# What Homarr's sanitiser keeps of an SVG as it serves it: DOMPurify's svg and
# svgFilters profiles (apps/nextjs/src/app/api/user-medias/[id]/route.ts at
# v2.17.1, dompurify 3.5.1 as its image ships it, src/tags.ts, which drops
# four attribute names 3.4.17 listed as elements). Every other element goes,
# <use> among them, which Illustrator's symbols, Figma's image fills and
# cairo's glyphs draw through, and a banner drawn so comes out an empty box.
SVG_NS = "{http://www.w3.org/2000/svg}"
SVG_KEPT = {n.lower() for n in (
    "svg a altglyph altglyphdef altglyphitem animatecolor animatemotion animatetransform circle clippath defs desc ellipse"
    " filter font g glyph glyphref hkern image line lineargradient marker mask metadata"
    " mpath path pattern polygon polyline radialgradient rect stop style switch symbol text textpath title tref tspan"
    " view vkern feBlend feColorMatrix feComponentTransfer feComposite feConvolveMatrix feDiffuseLighting"
    " feDisplacementMap feDistantLight feDropShadow feFlood feFuncA feFuncB feFuncG feFuncR feGaussianBlur feImage feMerge"
    " feMergeNode feMorphology feOffset fePointLight feSpecularLighting feSpotLight feTile feTurbulence").split()}

def svg_elements(data):
    """An SVG's elements in the SVG namespace, counted by name as the file spells it, so that a refusal names what a
    search of the file finds, or why no browser draws it. DOMPurify matches the names in lower case, and so do callers."""
    import xml.etree.ElementTree as ElementTree
    try:
        root = ElementTree.fromstring(data)
    except ElementTree.ParseError as exc:
        return None, "does not parse as XML (%s)" % exc
    if root.tag != SVG_NS + "svg":
        return None, 'has no <svg> root in the SVG namespace, xmlns="http://www.w3.org/2000/svg"'
    counted, spelt = {}, {}
    for e in root.iter():
        if isinstance(e.tag, str) and e.tag.startswith(SVG_NS):
            name = spelt.setdefault(e.tag[len(SVG_NS):].lower(), e.tag[len(SVG_NS):])
            counted[name] = counted.get(name, 0) + 1
    return counted, None

# And of their attributes, those the same profiles name, DOMPurify's svg and
# xml lists (src/attrs.ts at 3.5.1), matched by their names in lower case,
# with any data- or aria- attribute (src/regexp.ts). Every other goes: fr,
# a radial gradient's focal radius, among them, and a drawing that rests on
# one comes out otherwise. One in a namespace but xlink's or xml's,
# Inkscape's or Sodipodi's, goes too, and draws nothing in any browser, so
# it is not counted. DOMPurify also removes a link whose value it refuses,
# javascript: say, which only what Homarr serves shows.
SVG_ATTRS = set((
    "accent-height accumulate additive alignment-baseline amplitude ascent attributename attributetype azimuth"
    " basefrequency baseline-shift begin bias by class clip clippathunits clip-path clip-rule color"
    " color-interpolation color-interpolation-filters color-profile color-rendering cx cy d dx dy diffuseconstant"
    " direction display divisor dominant-baseline dur edgemode elevation end exponent fill fill-opacity fill-rule"
    " filter filterunits flood-color flood-opacity font-family font-size font-size-adjust font-stretch font-style"
    " font-variant font-weight fx fy g1 g2 glyph-name glyphref gradientunits gradienttransform height href id"
    " image-rendering in in2 intercept k k1 k2 k3 k4 kerning keypoints keysplines keytimes lang lengthadjust"
    " letter-spacing kernelmatrix kernelunitlength lighting-color local marker-end marker-mid marker-start"
    " markerheight markerunits markerwidth maskcontentunits maskunits max mask mask-type media method mode min name"
    " numoctaves offset operator opacity order orient orientation origin overflow paint-order path pathlength"
    " patterncontentunits patterntransform patternunits pointer-events points preservealpha preserveaspectratio"
    " primitiveunits r rx ry radius refx refy repeatcount repeatdur restart result rotate scale seed shape-rendering"
    " slope specularconstant specularexponent spreadmethod startoffset stddeviation stitchtiles stop-color"
    " stop-opacity stroke-dasharray stroke-dashoffset stroke-linecap stroke-linejoin stroke-miterlimit"
    " stroke-opacity stroke stroke-width style surfacescale systemlanguage tabindex tablevalues targetx targety"
    " transform transform-origin text-anchor text-decoration text-orientation text-rendering textlength type u1 u2"
    " unicode values vector-effect viewbox visibility version vert-adv-y vert-origin-x vert-origin-y width"
    " word-spacing wrap writing-mode xchannelselector ychannelselector x x1 x2 xmlns y y1 y2 z zoomandpan"
    " xlink:href xml:id xlink:title xml:space xmlns:xlink").split())
XLINK_NS, XML_NS = "{http://www.w3.org/1999/xlink}", "{http://www.w3.org/XML/1998/namespace}"

def svg_attributes(data):
    """The attributes of an SVG's elements in the SVG namespace, counted as "<element> attribute" in lower case, as
    DOMPurify matches them: those its lists keep, and those it removes."""
    import xml.etree.ElementTree as ElementTree
    try:
        root = ElementTree.fromstring(data)
    except ElementTree.ParseError:
        return None, None
    kept, removed = {}, {}
    for e in root.iter():
        if not (isinstance(e.tag, str) and e.tag.startswith(SVG_NS)):
            continue
        for name in e.attrib:
            if name.startswith(XLINK_NS):
                name = "xlink:" + name[len(XLINK_NS):]
            elif name.startswith(XML_NS):
                name = "xml:" + name[len(XML_NS):]
            elif name.startswith("{"):
                continue
            name = name.lower()
            key = "<%s> %s" % (e.tag[len(SVG_NS):].lower(), name)
            ok = (name in SVG_ATTRS or re.fullmatch(r"data-[-\w.\u00b7-\uffff]+", name)
                  or re.fullmatch(r"aria-[-\w]+", name))
            into = kept if ok else removed
            into[key] = into.get(key, 0) + 1
    return kept, removed

# The header image is a media of homarr-converge's, named for its content, and
# the custom CSS ends with this rule, naming it by the ID Homarr gives it at
# upload (createId), which custom.css's banner rule draws. Only the account's
# own medias named so are this script's to replace.
HEADER = re.compile(r"header-[0-9a-f]{12}\.(png|jpg|webp|gif|svg)")
HEADER_RULE = ('\n/* header: in dashboard.yaml, uploaded by homarr.sh */\n'
               ':root { --header-image: url("/api/user-medias/%s"); --header-content: ""; }\n')


# --- the declaration -----------------------------------------------------------
def load():
    """The declaration, checked and resolved for COMPOSE_PROFILES, or what is wrong with it."""
    import yaml
    problems = []
    bad = problems.append
    try:
        with open(env["DECLARATION"]) as f:
            doc = yaml.safe_load(f)
    except (OSError, yaml.YAMLError) as exc:
        return None, ["config/static/homarr/dashboard.yaml cannot be read: %s" % exc]
    known = set(env["KNOWN"].split())

    def mapping(where, value, keys, required=()):
        if not isinstance(value, dict):
            bad("%s is not a mapping" % where)
            return {}
        for k in value:
            if k == "public":
                bad("%s sets public: no board is public, which would show it to anyone, signed in or not" % where)
            elif k == "permissions":
                bad("%s sets permissions: no group holds one of its own. What each may see is a board's" % where)
            elif keys is not None and k not in keys:
                bad("%s has %r, which homarr.sh does not know" % (where, k))
        for k in required:
            if k not in value:
                bad("%s lacks %s" % (where, k))
        return value

    # An icon is one images/homarr serves from Homarr's own origin, never a
    # third party's address, which each visitor's browser would fetch.
    ICON = r"/icons/dashboard-icons/(svg/[a-z0-9._-]+\.svg|png/[a-z0-9._-]+\.png)"

    def text(where, value, pattern=r".+"):
        if not isinstance(value, str) or not re.fullmatch(pattern, value):
            bad("%s is %r, not %s" % (where, value, "a string" if pattern == r".+" else "of the form " + pattern))
            return ""
        return value

    def group_list(where, value, groups):
        if not isinstance(value, list) or not all(isinstance(g, str) for g in value):
            bad("%s is not a list of group names" % where)
            return []
        for g in value:
            if g == EVERYONE:
                bad("%s names everyone, every signed-in user: the declaration gives it nothing" % where)
            elif g not in groups:
                bad("%s names the group %s, which groups does not declare" % (where, g))
        return value

    def profile(where, entry):
        p = entry.get("profile")
        if p is not None and p not in known:
            bad("%s has the profile %r, which no service carries (KNOWN_PROFILES in scripts/lib.sh)" % (where, p))
        return p

    def position(where, value, layout):
        if not (isinstance(value, list) and len(value) == 4 and all(isinstance(n, int) and not isinstance(n, bool) for n in value)):
            bad("%s is not [x, y, width, height]" % where)
            return None
        x, y, w, h = value
        if x < 0 or y < 0 or w < 1 or h < 1 or x + w > LAYOUTS[layout]["columnCount"]:
            bad("%s %s does not fit the %s layout's %d columns" % (where, value, layout, LAYOUTS[layout]["columnCount"]))
            return None
        return value

    def strings(node, where):
        if isinstance(node, dict):
            for k, v in node.items():
                yield from strings(v, "%s.%s" % (where, k) if where else str(k))
        elif isinstance(node, list):
            for i, v in enumerate(node):
                yield from strings(v, "%s[%d]" % (where, i))
        elif isinstance(node, str):
            yield where, node

    top = mapping("the declaration", doc, {"settings", "css", "header", "search_engines", "groups", "apps", "integrations",
                                           "boards", "costs"}, ("search_engines", "groups", "apps", "integrations", "boards"))
    for where, s in strings(top, ""):
        rest = s.replace("${DOMAIN}", "")
        if "$" in rest:
            bad("%s uses %s: a string may use ${DOMAIN} and nothing else from .env" % (where, re.search(r"\$\{[^}]*\}?|\$\S*", rest).group(0)))
    sub = lambda s: s.replace("${DOMAIN}", env.get("DOMAIN", ""))

    settings = mapping("settings", top.get("settings") or {}, set(DEFAULTS))
    for key, fields in settings.items():
        if key in DEFAULTS:
            mapping("settings.%s" % key, fields, set(DEFAULTS[key]))

    # The custom CSS lives in its own file beside the declaration, read as it
    # is but for a byte-order mark, which would void its first rule. Homarr
    # keeps 16,384 characters (packages/validation/src/theme.ts at v2.17.1)
    # and puts the text in a <style>.
    css = None
    if "css" in top:
        name = top["css"]
        if not isinstance(name, str) or not re.fullmatch(r"[A-Za-z0-9_-][A-Za-z0-9._-]*\.css", name):
            bad("css is %r, not the name of a .css file beside the declaration" % (name,))
        else:
            try:
                with open(os.path.join(os.path.dirname(env["DECLARATION"]), name), encoding="utf-8-sig") as f:
                    css = f.read()
            except OSError as exc:
                bad("css names %s, which cannot be read: %s" % (name, exc.strerror or exc))
            except UnicodeDecodeError as exc:
                bad("css names %s, which is not UTF-8: %s" % (name, exc))
        if css is not None:
            size = js_len(css)
            if size > 16384:
                bad("css's %s is %s characters, and Homarr keeps 16,384 at most" % (name, format(size, ",")))
            if "</" in css:
                bad("css's %s holds </, which could end Homarr's <style> early" % name)
        branding = settings.get("branding") if isinstance(settings.get("branding"), dict) else {}
        for field in ("themeId", "customTheme"):
            if css is not None and field in branding:
                bad("settings.branding.%s and css both declare the theme: css makes it a custom one, Homarr's own with"
                    " the file's CSS" % field)

    # The header image, a file beside the declaration, which a converge
    # uploads and the custom CSS draws. Its rule, which names it by an ID of
    # at most 32 characters (cuid2's longest), ends the CSS, within Homarr's
    # 16,384.
    header = None
    if "header" in top:
        name = top["header"]
        if not isinstance(name, str) or not re.fullmatch(r"[A-Za-z0-9_-][A-Za-z0-9._-]*\.(png|jpe?g|webp|gif|svg)", name):
            bad("header is %r, not the name of a .png, .jpg, .webp, .gif or .svg file beside the declaration" % (name,))
        else:
            try:
                with open(os.path.join(os.path.dirname(env["DECLARATION"]), name), "rb") as f:
                    data = f.read(MEDIA_MAX + 1)
            except OSError as exc:
                bad("header names %s, which cannot be read: %s" % (name, exc.strerror or exc))
            else:
                kind = image_type(data)
                ext = name.rsplit(".", 1)[1].replace("jpeg", "jpg")
                if len(data) > MEDIA_MAX:
                    bad("header's %s is over 32 MiB, the most Homarr takes" % name)
                elif kind is None:
                    bad("header's %s is, by its first bytes, none of the images Homarr takes: PNG, JPEG, WebP, GIF or SVG" % name)
                elif MEDIA_TYPES[kind] != ext:
                    bad("header's %s is, by its first bytes, %s, which its name does not say" % (name, kind))
                else:
                    elements, why = svg_elements(data) if kind == "image/svg+xml" else (None, None)
                    gone = ["<%s>" % n for n in sorted(elements or (), key=str.lower) if n.lower() not in SVG_KEPT]
                    attributes, dropped = svg_attributes(data) if kind == "image/svg+xml" else (None, None)
                    if why:
                        bad("header's %s %s, so no browser draws it" % (name, why))
                    elif gone:
                        bad("header's %s holds %s, which Homarr's sanitiser removes as it serves an SVG, so the banner would"
                            " not draw what the file does: flatten the drawing in the editor that made it, or name a PNG,"
                            " JPEG or WebP" % (name, " and ".join(filter(None, (", ".join(gone[:-1]), gone[-1])))))
                    elif dropped:
                        bad("header's %s holds attributes Homarr's sanitiser removes as it serves an SVG, %s, so the banner"
                            " would not draw what the file does: take them out in the editor that made it, or name a PNG,"
                            " JPEG or WebP" % (name, listed("%s (%d)" % kc for kc in dropped.items())))
                    else:
                        digest = hashlib.sha256(data).hexdigest()
                        header = {"file": name, "media": "header-%s.%s" % (digest[:12], ext), "type": kind, "bytes": len(data),
                                  "sha256": digest, "rule": HEADER_RULE % "<id>"}
                        if elements is not None:
                            header["elements"] = elements
                            header["attributes"] = attributes
        if css is None or not all(re.search(r"var\(\s*%s\b" % v, css) for v in ("--header-image", "--header-content")):
            bad("header names %r, which no stylesheet draws: css's file must use var(--header-image) and var(--header-content),"
                " as custom.css's banner rule does" % (name,))
        elif js_len(css) + js_len(HEADER_RULE % ("x" * 32)) > 16384:
            bad("css's %s and the rule naming the header image are %s characters together, and Homarr keeps 16,384 at most"
                % (top["css"], format(js_len(css) + js_len(HEADER_RULE % ("x" * 32)), ",")))

    engines = mapping("search_engines", top.get("search_engines") or {}, None)
    if not engines:
        bad("search_engines declares none, and Homarr seeds its own again at every start that finds none")
    for key, e in engines.items():
        where = "search_engines.%s" % key
        e = mapping(where, e, {"name", "short", "url", "icon"}, ("name", "short", "url", "icon"))
        text(where + ".name", e.get("name"), r"\S(.{0,62}\S)?")
        text(where + ".short", e.get("short"), r"[a-z0-9]{1,8}")
        text(where + ".url", e.get("url"), r"https?://\S*%s\S*")
        text(where + ".icon", e.get("icon"), ICON)

    groups = mapping("groups", top.get("groups") or {}, None)
    for name, g in groups.items():
        if name in (EVERYONE, ADMINS):
            bad("groups declares %s, which is Homarr's own: %s" % (name, "every signed-in user" if name == EVERYONE else "homarr-converge's alone"))
        elif not isinstance(name, str) or not re.fullmatch(r"[A-Za-z0-9._-]+", name):
            bad("the group %r is not an Authentik group name of letters, digits, '.', '_' or '-'" % (name,))
        g = mapping("groups.%s" % name, g, {"home", "interact"})
        if not isinstance(g.get("interact", False), bool):
            bad("groups.%s.interact is %r, not true or false" % (name, g["interact"]))
        elif g.get("interact") and name != OPERATORS:
            bad("groups.%s sets interact: only %s, the gateway's administrators, act through the integrations"
                % (name, OPERATORS))

    apps = mapping("apps", top.get("apps") or {}, None)
    for key, a in apps.items():
        where = "apps.%s" % key
        if not isinstance(key, str) or not re.fullmatch(r"[a-z0-9-]+", key):
            bad("the app key %r is not lower-case letters, digits or '-'" % (key,))
        a = mapping(where, a, {"profile", "name", "href", "ping", "icon", "vm"}, ("name", "href", "icon"))
        if "vm" in a:
            if a["vm"] not in LINKED:
                bad("%s.vm is %r, not %s" % (where, a["vm"], " or ".join(LINKED)))
            if "ping" in a:
                bad("%s pings a service of the %s VM, which Homarr reaches by no name on media_apps" % (where, a["vm"]))
            if a.get("profile") is not None:
                text(where + ".profile", a["profile"], r"[a-z0-9-]+")
        else:
            profile(where, a)
        text(where + ".name", a.get("name"), r"\S(.{0,62}\S)?")
        text(where + ".href", a.get("href"), r"https?://\S+")
        text(where + ".icon", a.get("icon"), ICON)
        if "ping" in a:
            text(where + ".ping", a["ping"], r"https?://\S+")

    integrations = mapping("integrations", top.get("integrations") or {}, None)
    names = {}
    for key, i in integrations.items():
        where = "integrations.%s" % key
        i = mapping(where, i, {"profile", "name", "kind", "url", "secret", "app", "interact"}, ("name", "kind", "url", "secret"))
        if "interact" in i:
            bad("%s sets interact: give the group interact: true. homarr.sh grants nothing on an integration, which"
                " up to v2.6.0 Homarr counted for anyone who named it (packages/api/src/middlewares/integration.ts)" % where)
        p = profile(where, i)
        names.setdefault(i.get("name"), []).append(key)
        if i.get("kind") not in KINDS:
            bad("%s has the kind %r. homarr.sh knows %s" % (where, i.get("kind"), listed(KINDS)))
        text(where + ".url", i.get("url"), r"https?://\S+")
        if i.get("secret") not in SECRETS:
            bad("%s takes its key from %r. A secret names one of %s" % (where, i.get("secret"), listed(SECRETS)))
        if "app" in i:
            if i["app"] not in apps:
                bad("%s links the app %r, which apps does not declare" % (where, i["app"]))
            elif (apps[i["app"]] or {}).get("profile") not in (None, p):
                bad("%s links the app %s, whose profile is not its own" % (where, i["app"]))
    for name, keys in names.items():
        if len(keys) > 1:
            bad("the integrations %s share the name %r, by which homarr.sh finds each" % (listed(keys), name))
    for name, keys in {a.get("name"): [k for k in apps if (apps[k] or {}).get("name") == a.get("name")] for a in apps.values() if isinstance(a, dict)}.items():
        if len(keys) > 1:
            bad("the apps %s share the name %r, by which homarr.sh finds each" % (listed(keys), name))

    boards = mapping("boards", top.get("boards") or {}, None)
    item_ids = {}
    for name, b in boards.items():
        where = "boards.%s" % name
        if not isinstance(name, str) or not re.fullmatch(r"[A-Za-z0-9_-]{1,255}", name):
            bad("the board name %r is not letters, digits, '-' or '_', which Homarr refuses (validation/src/board.ts)" % (name,))
        b = mapping(where, b, {"view", "tiles", "apps", "widgets", "links", "link_tiles"}, ("view",))
        viewers = set(group_list(where + ".view", b.get("view", []), groups))
        if not viewers:
            bad("%s is viewed by no group" % where)
        for list_key, tiles_key, other in (("apps", "tiles", False), ("links", "link_tiles", True)):
            if list_key not in b:
                continue
            if not isinstance(b[list_key], list):
                bad("%s.%s is not a list" % (where, list_key))
            for a in b.get(list_key) or []:
                if a not in apps:
                    bad("%s.%s names the app %r, which apps does not declare" % (where, list_key, a))
                elif ("vm" in (apps[a] or {})) != other:
                    bad("%s.%s names the app %s, %s" % (where, list_key, a, "which is this VM's: list it in apps" if other
                                                        else "which is another VM's: list it in links"))
                item_ids.setdefault("%s-app-%s" % (name, a), []).append(where)
            tiles = mapping("%s.%s" % (where, tiles_key), b.get(tiles_key), {"base", "mobile"}, ("base", "mobile"))
            for layout in ("base", "mobile"):
                t = mapping("%s.%s.%s" % (where, tiles_key, layout), tiles.get(layout, {}), {"from", "size", "per_row"}, ("from", "size", "per_row"))
                ok = (isinstance(t.get("from"), list) and len(t["from"]) == 2 and isinstance(t.get("size"), list)
                      and len(t["size"]) == 2 and isinstance(t.get("per_row"), int) and t["per_row"] >= 1
                      and all(isinstance(n, int) for n in t["from"] + t["size"]))
                if not ok:
                    bad("%s.%s.%s is not from: [x, y], size: [width, height], per_row: n" % (where, tiles_key, layout))
        for key, w in (mapping(where + ".widgets", b.get("widgets") or {}, None)).items():
            ww = "%s.widgets.%s" % (where, key)
            w = mapping(ww, w, {"profile", "kind", "integrations", "base", "mobile", "content"}, ("kind", "base", "mobile"))
            p = profile(ww, w)
            item_ids.setdefault(key, []).append(where)
            names = w.get("integrations") or []
            if not isinstance(names, list):
                bad("%s.integrations is not a list" % ww)
                names = []
            if w.get("kind") not in WIDGETS:
                bad("%s has the kind %r. homarr.sh places %s" % (ww, w.get("kind"), listed(WIDGETS)))
            elif w["kind"] == "notebook" and w.get("content") != "costs":
                bad("%s is a notebook, which shows only what homarr.sh works out from costs: give it content: costs" % ww)
            elif w["kind"] == "notebook" and "costs" not in top:
                bad("%s shows costs, which the declaration does not declare" % ww)
            elif w["kind"] != "notebook" and "content" in w:
                bad("%s sets content, which only a notebook takes" % ww)
            elif WIDGETS[w["kind"]][1] and not names:
                bad("%s names no integration, and Homarr refuses a %s widget without one" % (ww, w["kind"]))
            elif WIDGETS[w["kind"]][2] is not None and len(names) > WIDGETS[w["kind"]][2]:
                bad("%s names %d integrations, and a %s widget takes %d at most" % (ww, len(names), w["kind"], WIDGETS[w["kind"]][2]))
            for i in names:
                if i not in integrations:
                    bad("%s names the integration %r, which integrations does not declare" % (ww, i))
                    continue
                entry = integrations[i] if isinstance(integrations[i], dict) else {}
                if w.get("kind") in WIDGETS and entry.get("kind") not in WIDGETS[w["kind"]][0]:
                    bad("%s, of the kind %s, takes no %s integration (%s)" % (ww, w["kind"], entry.get("kind"), i))
                if p is not None and entry.get("profile") not in (None, p):
                    bad("%s has the profile %s and names the integration %s, whose profile is another" % (ww, p, i))
                if entry.get("kind") in OPERATED and viewers - {OPERATORS}:
                    bad("%s shows %s to %s: a widget on qBittorrent, SABnzbd, Prowlarr, Jellyfin or Seerr goes only on a board %s"
                        " alone view" % (ww, i, listed(viewers - {OPERATORS}), OPERATORS))
            for layout in ("base", "mobile"):
                position("%s.%s" % (ww, layout), w.get(layout), layout)
    for item, wheres in item_ids.items():
        if len(wheres) > 1:
            bad("the item %s is declared %d times. Homarr keeps one item per ID" % (item, len(wheres)))
    # An app no board shows and no integration opens would be made in Homarr
    # and seen by no one.
    used = {a for b in boards.values() if isinstance(b, dict) for k in ("apps", "links") for a in b.get(k) or []}
    used |= {i.get("app") for i in integrations.values() if isinstance(i, dict)}
    for key in apps:
        if key not in used:
            bad("apps.%s is on no board, so nobody sees it: add it to a board's %s" % (
                key, "links" if "vm" in (apps[key] or {}) else "apps"))
    for name, g in groups.items():
        home = (g or {}).get("home") if isinstance(g, dict) else None
        if home is not None and home not in boards:
            bad("groups.%s.home is %r, which boards does not declare" % (name, home))
        elif home is not None and name not in ((boards[home] or {}).get("view") or []):
            bad("groups.%s.home is the board %s, which %s cannot view" % (name, home, name))

    # The cost summary, worked out here from the declared figures, so the
    # notebook that shows it holds nothing typed into Homarr. A null figure is
    # one not yet known: its line shows a dash and counts in no total. The HTML
    # is the form Homarr's editor saves itself (TipTap 3.30, with the notebook's
    # extensions), so a save from the UI would change nothing either.
    costs_content, notes = None, []
    if "costs" in top:
        import datetime, html
        from decimal import Decimal, ROUND_HALF_UP
        hours = Decimal(8766)
        unknown = []
        c = mapping("costs", top["costs"], {"as_at", "cents_per_kwh", "electricity", "subscriptions", "hardware"}, ("as_at",))

        def figure(where, value, nullable=True, above_zero=False):
            if value is None and nullable:
                unknown.append(where[len("costs."):])
                return None
            if (isinstance(value, bool) or not isinstance(value, (int, float)) or value != value or abs(value) == float("inf")
                    or value < 0 or (above_zero and value == 0) or value >= 10 ** 7):
                bad("%s is %r, not %s" % (where, value, "a number above 0" if above_zero else
                                          "a number from 0, or null while it is not known" if nullable else "a number from 0"))
                return None
            return Decimal(str(value))

        plain = lambda d: format(d.normalize(), "f")
        dollars = lambda d: "${:,.2f}".format(d.quantize(Decimal("0.01"), rounding=ROUND_HALF_UP))
        price = lambda d: dollars(d)[:-3] if dollars(d).endswith(".00") else dollars(d)
        as_at = c.get("as_at")
        if isinstance(as_at, str):
            try:
                as_at = datetime.date.fromisoformat(as_at)
            except ValueError:
                pass
        if type(as_at) is not datetime.date:
            bad("costs.as_at is %r, not a date such as 2026-10-05" % (as_at,))
        cents = figure("costs.cents_per_kwh", c.get("cents_per_kwh"))
        sections = []
        for key, title, keys in (("electricity", "Electricity", ("name", "watts")),
                                 ("subscriptions", "Subscriptions", ("name", "amount", "per")),
                                 ("hardware", "Hardware, spread over its life", ("name", "price", "years"))):
            entries = c.get(key) or []
            if not isinstance(entries, list):
                bad("costs.%s is not a list" % key)
                continue
            rows, seen = [], set()
            for n, e in enumerate(entries):
                where = "costs.%s[%d]" % (key, n)
                e = mapping(where, e, set(keys), keys)
                name = text(where + ".name", e.get("name"), r"\S(.{0,62}\S)?")
                if name in seen:
                    bad("costs.%s names %r twice" % (key, name))
                seen.add(name)
                if key == "electricity":
                    w = figure(where + ".watts", e.get("watts"))
                    year = None if w is None or cents is None else w * hours / 1000 * cents / 100
                    label = name if w is None else "%s, %s W" % (name, plain(w))
                elif key == "subscriptions":
                    if e.get("per") not in ("month", "year"):
                        bad("%s.per is %r, not month or year" % (where, e.get("per")))
                    a = figure(where + ".amount", e.get("amount"))
                    year = None if a is None else a * 12 if e.get("per") == "month" else a
                    label = name if a is None else "%s, %s a %s" % (name, price(a), e.get("per"))
                else:
                    p = figure(where + ".price", e.get("price"))
                    y = figure(where + ".years", e.get("years"), nullable=False, above_zero=True)
                    year = None if p is None or y is None else p / y
                    label = name if p is None or y is None else "%s, %s over %s year%s" % (name, price(p), plain(y), "" if y == 1 else "s")
                rows.append((label, year))
            if rows:
                sections.append((title if key != "electricity" or cents is None else "%s, at %sc per kWh" % (title, plain(cents)), rows))
        if not sections:
            bad("costs declares no line, so its notebook would show an empty table")
        if not problems:
            cell = lambda tag, t, right=False, bold=False: '<%s colspan="1" rowspan="1"%s><p>%s</p></%s>' % (
                tag, ' style="text-align: right;"' if right else "", "<strong>%s</strong>" % t if bold and t else t, tag)
            money = lambda d: "\u2013" if d is None else dollars(d)
            month = lambda d: None if d is None else d / 12
            body = ["<tr>%s%s%s</tr>" % (cell("th", ""), cell("th", "Per month", True), cell("th", "Per year", True))]
            total = None
            for title, rows in sections:
                counted = [y for _, y in rows if y is not None]
                subtotal = sum(counted, Decimal(0)) if counted else None
                total = subtotal if total is None else total + (subtotal or 0)
                body.append("<tr>%s%s%s</tr>" % (cell("td", html.escape(title, False), bold=True),
                                                 cell("td", money(month(subtotal)), True, True), cell("td", money(subtotal), True, True)))
                body += ["<tr>%s%s%s</tr>" % (cell("td", html.escape(label, False)), cell("td", money(month(y)), True),
                                              cell("td", money(y), True)) for label, y in rows]
            body.append("<tr>%s%s%s</tr>" % (cell("td", "Total", bold=True), cell("td", money(month(total)), True, True),
                                             cell("td", money(total), True, True)))
            months = ("January", "February", "March", "April", "May", "June", "July", "August", "September", "October",
                      "November", "December")
            after = ["As at %d %s %d, in Australian dollars." % (as_at.day, months[as_at.month - 1], as_at.year)]
            if c.get("electricity"):
                after.append("Electricity counts each device running all year, 8,766 hours, at its average draw.")
            if unknown:
                after.append("\u2013 marks a figure not yet known, left out of every total.")
                notes.append("costs has %d figure%s not yet known, each shown as a dash and left out of every total: %s"
                             % (len(unknown), "" if len(unknown) == 1 else "s", ", ".join(unknown)))
            costs_content = ('<h3>What this costs to run</h3><table style="min-width: 75px;"><colgroup>%s</colgroup><tbody>%s'
                             "</tbody></table>%s" % ('<col style="min-width: 25px;">' * 3, "".join(body),
                                                      "".join("<p>%s</p>" % a for a in after)))
    if problems:
        return None, problems

    linked = {vm: {t.strip() for t in env.get("LINK_%s" % vm.upper(), "").split(",") if t.strip()} for vm in LINKED}

    def resolve(on, every_key=False):
        enabled = lambda e: (e or {}).get("profile") is None or e["profile"] in on

        def shown(a):
            vm = (a or {}).get("vm")
            if vm is None:
                return enabled(a)
            return every_key or (vm in linked[vm] and (a.get("profile") is None or a["profile"] in linked[vm]))
        out = {"settings": {k: dict(v, **(settings.get(k) or {})) for k, v in DEFAULTS.items()}, "groups": [{"name": n, "home": (g or {}).get("home"), "interact": (g or {}).get("interact") is True}
                                                for n, g in groups.items()],
               "search_engines": {k: {"name": e["name"], "short": e["short"], "urlTemplate": sub(e["url"]), "iconUrl": sub(e["icon"]),
                                      "description": None} for k, e in engines.items()},
               "apps": {}, "integrations": {}, "boards": {}}
        if css is not None:
            out["settings"]["branding"].update(themeId="custom", customTheme=THEME(css))
        out["header"] = header
        for key, a in apps.items():
            if shown(a):
                out["apps"][key] = {"name": a["name"], "href": sub(a["href"]), "pingUrl": sub(a["ping"]) if a.get("ping") else None,
                                    "iconUrl": sub(a["icon"]), "description": None}
        waiting = {}
        for key, i in integrations.items():
            if not enabled(i):
                continue
            if i["secret"] in LATER and not env.get(i["secret"]) and not every_key:
                waiting[key] = []
                continue
            out["integrations"][key] = {"name": i["name"], "kind": i["kind"], "url": sub(i["url"]), "secret": i["secret"],
                                        "app": i.get("app")}
        for name, b in boards.items():
            items = []
            for list_key, tiles_key in (("apps", "tiles"), ("links", "link_tiles")):
                tiles = [a for a in b.get(list_key) or [] if a in out["apps"]]
                for n, a in enumerate(tiles):
                    place = {}
                    for layout in ("base", "mobile"):
                        t = b[tiles_key][layout]
                        (x, y), (w, h), per = t["from"], t["size"], t["per_row"]
                        place[layout] = [x + n % per * w, y + n // per * h, w, h]
                    # From v2.9.0 an app opens by openIn, and a save rewrites
                    # the openInNewTab before it, which would differ at every
                    # run (packages/validation/src/app-model.ts at v2.17.1).
                    items.append(dict({"id": "%s-app-%s" % (name, a), "kind": "app", "app": a, "integrations": [],
                                       "options": {"openIn": "newTab", "pingEnabled": bool(out["apps"][a]["pingUrl"])}}, **place))
            for key, w in (b.get("widgets") or {}).items():
                if not enabled(w):
                    continue
                ints = [i for i in w.get("integrations") or [] if i in out["integrations"]]
                held = [i for i in w.get("integrations") or [] if i in waiting]
                if not ints and held and WIDGETS[w["kind"]][1]:
                    for i in held:
                        waiting[i].append((name, key))
                    continue
                if not ints and WIDGETS[w["kind"]][1]:
                    problems.append("the widget %s on the board %s is left with no integration with %s on, and Homarr refuses a %s widget"
                                    " without one: give it the profile its integrations need"
                                    % (key, name, "COMPOSE_PROFILES=" + ",".join(sorted(on)) if on else "no profile", w["kind"]))
                # A stats widget's figures name its integrations by Homarr's
                # IDs, which board_items puts in for these keys.
                if w["kind"] == "notebook":
                    options = {"showToolbar": False, "allowReadOnlyCheck": False, "content": costs_content}
                elif w["kind"] == "stats":
                    options = {"entries": [{"id": "%s-%s" % (i, m), "integration": i, "metric": m}
                                           for i in ints for m in METRICS[out["integrations"][i]["kind"]]]}
                else:
                    options = {}
                items.append({"id": key, "kind": w["kind"], "integrations": ints, "options": options, "base": w["base"],
                              "mobile": w["mobile"]})
            out["boards"][name] = {"view": b["view"], "items": items}
        out["notes"] = notes
        out["waiting"] = []
        for key, held in waiting.items() if "homarr" in on else ():
            by_board = {}
            for board, item in held:
                by_board.setdefault(board, []).append(item)
            out["waiting"].append("%s is empty, so Homarr's %s integration waits for it%s: %s, then make dashboard"
                                  % (integrations[key]["secret"], integrations[key]["name"],
                                     ", with " + " and ".join("the %s board's %s" % (b, listed(ks))
                                                              for b, ks in sorted(by_board.items()))
                                     if by_board else "", LATER[integrations[key]["secret"]]))
        return out

    # Positions are judged with every profile on and every key set, where the
    # most items stand.
    for name, b in resolve(known, every_key=True)["boards"].items():
        for layout in ("base", "mobile"):
            for n, one in enumerate(b["items"]):
                x1, y1, w1, h1 = one[layout]
                if x1 + w1 > LAYOUTS[layout]["columnCount"]:
                    problems.append("the board %s's %s layout puts %s beyond its %d columns" % (name, layout, one["id"], LAYOUTS[layout]["columnCount"]))
                for other in b["items"][n + 1:]:
                    x2, y2, w2, h2 = other[layout]
                    if x1 < x2 + w2 and x2 < x1 + w1 and y1 < y2 + h2 and y2 < y1 + h1:
                        problems.append("the board %s's %s layout puts %s and %s on the same cells" % (name, layout, one["id"], other["id"]))
    resolved = resolve({p.strip() for p in env["PROFILES"].split(",") if p.strip()})
    return (None, problems) if problems else (resolved, [])


# --- Homarr's API ----------------------------------------------------------------
class ApiError(Exception):
    def __init__(self, status, what, message):
        super().__init__("%s answered HTTP %d: %s" % (what, status, message))
        self.status = status

class Keep(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None

class Homarr:
    """tRPC throughout: groups, integrations, permissions and layouts have no REST route."""
    def __init__(self, base, key=""):
        self.base, self.key = base, key
        self.jar = http.cookiejar.CookieJar()
        self.opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(self.jar), Keep)
        self.said = False

    # nginx answers 502 until Next.js listens, a little after the healthcheck
    # can first pass, before the request reaches Homarr.
    def request(self, method, path, body=None, form=None, raw=None):
        headers = {"Accept": "application/json"}
        if self.key:
            headers["ApiKey"] = self.key
        data = None
        if body is not None:
            data, headers["Content-Type"] = json.dumps(body).encode(), "application/json"
        elif form is not None:
            data, headers["Content-Type"] = urllib.parse.urlencode(form).encode(), "application/x-www-form-urlencoded"
        elif raw is not None:
            data, headers["Content-Type"] = raw
        deadline = time.monotonic() + 120
        while True:
            try:
                with self.opener.open(urllib.request.Request(self.base + path, data=data, method=method, headers=headers), timeout=60) as r:
                    return r.status, r.read()
            except urllib.error.HTTPError as exc:
                if exc.code not in (502, 503, 504) or time.monotonic() > deadline:
                    return exc.code, exc.read()
            except (urllib.error.URLError, ConnectionError):
                if time.monotonic() > deadline:
                    raise
            if not self.said:
                print("      Homarr is not answering yet. Waiting up to two minutes for its API", file=sys.stderr)
                self.said = True
            time.sleep(5)

    def trpc(self, proc, data, query):
        if query:
            status, raw = self.request("GET", "/api/trpc/%s%s" % (proc, "" if data is None else "?input=" + urllib.parse.quote(json.dumps({"json": data}))))
        else:
            status, raw = self.request("POST", "/api/trpc/" + proc, body={"json": data})
        return self.answer(proc, status, raw)

    @staticmethod
    def answer(proc, status, raw):
        try:
            doc = json.loads(raw)
        except ValueError:
            doc = None
        if status == 200 and isinstance(doc, dict) and "result" in doc:
            return (doc["result"].get("data") or {}).get("json")
        message = ((doc or {}).get("error") or {}).get("json", {}).get("message") if isinstance(doc, dict) else None
        raise ApiError(status, proc, message or raw[:200].decode(errors="replace"))

    q = lambda self, proc, data=None: self.trpc(proc, data, True)
    m = lambda self, proc, data=None: self.trpc(proc, data, False)

    # One file, as Homarr's own upload sends it: tRPC hands multipart form
    # data to the procedure as it is, untransformed, and answers as for any
    # other call (@trpc/server 11.18.0, formDataContentTypeHandler).
    def upload(self, name, kind, content):
        boundary = "homarr-sh-" + secrets.token_hex(16)
        body = b"".join((b"--%s\r\n" % boundary.encode(),
                         b'Content-Disposition: form-data; name="files"; filename="%s"\r\n' % name.encode(),
                         b"Content-Type: %s\r\n\r\n" % kind.encode(), content, b"\r\n--%s--\r\n" % boundary.encode()))
        status, raw = self.request("POST", "/api/trpc/media.uploadMedia", raw=(body, "multipart/form-data; boundary=" + boundary))
        return self.answer("media.uploadMedia", status, raw)

    # What a browser is given at a media's address, with no session: the
    # route asks for none (apps/nextjs/src/app/api/user-medias/[id]/route.ts).
    def media(self, media_id):
        try:
            with self.opener.open(urllib.request.Request(self.base + "/api/user-medias/" + media_id), timeout=60) as r:
                return r.status, r.headers.get("Content-Type"), r.read()
        except urllib.error.HTTPError as exc:
            return exc.code, exc.headers.get("Content-Type"), exc.read()


# --- bootstrap ---------------------------------------------------------------------
# The CLI prints the password and then never exits (an open Valkey handle), so
# it is stopped once the line is read. As PUID, so SQLite's journal stays
# Homarr's account's.
def reset_password():
    cmd = ["timeout", "60", "podman", "exec", "-u", "%s:%s" % (env["PUID"], env["PGID"]),
           "media-homarr-bootstrap", "homarr", "reset-password", "-u", ACCOUNT]
    seen = []
    with subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True) as proc:
        for line in proc.stdout:
            found = re.search(r"New password for user %s: (\S+)" % re.escape(ACCOUNT), line)
            if found:
                proc.terminate()
                return found.group(1)
            seen.append(line.strip())
    if any("not found" in line for line in seen):
        fail("this database was not made by homarr.sh, and has no %s: sudo rm -r %s/homarr, then make dashboard."
             " Everything in it is declared" % (ACCOUNT, env["CONFIG_ROOT"]))
    else:
        fail("Homarr's reset-password gave no password for %s: %s" % (ACCOUNT, " / ".join(seen[-3:]) or "no output"))
    return None

def write_env(key, value):
    # In place, so the file keeps its owner and mode.
    path = env["ENV_FILE"]
    with open(path) as f:
        lines = f.read().splitlines()
    for n, line in enumerate(lines):
        if line.startswith(key + "="):
            lines[n] = "%s=%s" % (key, value)
            break
    else:
        lines.append("%s=%s" % (key, value))
    with open(path, "w") as f:
        f.write("\n".join(lines) + "\n")

def bootstrap():
    api = Homarr(env["BOOT"])
    step = (api.q("onboard.currentStep") or {}).get("current")
    if step == "group":
        fail("Homarr's onboarding is at its group step, which only Homarr's own onboarding page with OpenID reaches:"
             " this database was not made by homarr.sh: sudo rm -r %s/homarr, then make dashboard, as"
             " everything in it is declared" % env["CONFIG_ROOT"])
        return
    if step in ("start", "user"):
        status, raw = api.request("POST", "/api/onboarding/claim")
        if status != 200:
            fail("Homarr refused this script its onboarding (HTTP %d: %s)" % (status, raw[:120].decode(errors="replace")))
            return
        if step == "start":
            api.m("onboard.nextStep")
        alnum = string.ascii_letters + string.digits
        password = "".join(secrets.choice(alnum) for _ in range(40)) + "-Aa1"
        api.m("user.initUser", {"username": ACCOUNT, "password": password, "confirmPassword": password, "email": ""})
        step = (api.q("onboard.currentStep") or {}).get("current")
    elif step in ("setup", "finish"):
        password = reset_password()
        if password is None:
            return
    else:
        fail("Homarr's onboarding is at %r, a step homarr.sh does not know" % step)
        return
    status, raw = api.request("GET", "/api/auth/csrf")
    csrf = json.loads(raw)["csrfToken"]
    api.request("POST", "/api/auth/callback/credentials", form={"csrfToken": csrf, "name": ACCOUNT, "password": password})
    if not any(c.name.endswith("session-token") for c in api.jar):
        fail("%s could not sign in on the one-off: sudo podman logs media-homarr-bootstrap" % ACCOUNT)
        return
    if step == "setup":
        # A name no declaration uses: the converge removes whichever board
        # this names or touches.
        api.m("onboard.completeSetup", {"server": {"defaultLocale": "en-gb", "defaultColorScheme": "auto", "analyticsEnabled": False},
                                         "board": {"name": "onboarding", "primaryColor": BOARD["primaryColor"], "secondaryColor": BOARD["secondaryColor"], "itemRadius": "lg"}})
    for invite in api.q("invite.getAll") or []:
        api.m("invite.deleteInvite", {"id": invite["id"]})
    for key in api.q("apiKeys.getAll") or []:
        api.m("apiKeys.delete", {"apiKeyId": key["id"]})
    # A key that writes, as the converge does. From v2.11 the call takes an
    # object or nothing, and refuses the null a call without one sends
    # (packages/api/src/router/apiKeys.ts at v2.17.1). Before, it took none.
    key = (api.m("apiKeys.create", {"readOnly": False}) or {}).get("apiKey", "")
    if not re.fullmatch(r"[0-9a-f]{8}\.[0-9a-f]{48}", key):
        fail("Homarr made no API key of the form it should")
        return
    write_env("HOMARR_API_KEY", key)
    api.request("POST", "/api/auth/signout", form={"csrfToken": csrf})
    say("SET", "%s, Homarr's only local account, with its API key in .env as HOMARR_API_KEY" % ACCOUNT)


# --- converge and check --------------------------------------------------------------
def settings_part(api, want, unknown=()):
    """Every server setting as declared but those in unknown, (key, field) pairs left as Homarr has them."""
    have = api.q("serverSettings.getAll") or {}
    wrong = lambda: {(k, f): (have.get(k) or {}).get(f) for k, fs in want.items() for f, v in fs.items()
                     if (k, f) not in unknown and (have.get(k) or {}).get(f) != v}
    want = {k: dict(fs, **{f: (have.get(k) or {}).get(f) for kk, f in unknown if kk == k}) for k, fs in want.items()}
    off = wrong()
    if not off:
        say("OK", "the server settings are as declared, and Homarr's defaults where the file says nothing: %s%s"
            % (listed(want), ". Not compared: %s" % listed("%s.%s" % kf for kf in unknown) if unknown else ""))
        return
    # A long text, as the custom CSS is, is shown by its length and digest,
    # within the theme that holds it too.
    def brief(v):
        if isinstance(v, str) and len(v) > 60:
            return "%s characters (sha256 %s)" % (format(js_len(v), ","), hashlib.sha256(v.encode()).hexdigest()[:12])
        if isinstance(v, dict):
            return "{%s}" % ", ".join("%s: %s" % (json.dumps(k), brief(x)) for k, x in v.items())
        return json.dumps(v)
    shown = ", ".join("%s.%s is %s, not %s" % (k, f, brief(v), brief(want[k][f])) for (k, f), v in sorted(off.items()))
    if drift("the server settings differ: %s" % shown):
        for k in sorted({k for k, _ in off}):
            api.m("serverSettings.saveSettings", {"settingsKey": k, "value": want[k]})
        have = api.q("serverSettings.getAll") or {}
        kept = wrong()
        if kept:
            fail("Homarr did not keep the server settings %s" % listed("%s.%s" % kf for kf in kept))
        else:
            say("SET", "the server settings %s" % listed("%s.%s" % kf for kf in off))

# The header image comes before the settings, since the custom CSS names it
# by the ID Homarr gives it at upload. It is judged by what a browser is given
# at that address: the bytes themselves, but for an SVG, which Homarr rewrites
# as it serves it (DOMPurify), every element the file draws with. Those it
# replaces are removed only once the CSS has moved off them, by header_prune.
def stored_css(api):
    """The custom CSS Homarr holds, whichever theme is chosen."""
    branding = (api.q("serverSettings.getAll") or {}).get("branding") or {}
    return (branding.get("customTheme") or {}).get("customCss") or ""

def header_medias(api):
    found, page = [], 1
    while True:
        got = api.q("media.getPaginated", {"page": page, "pageSize": 100, "search": "header-", "includeFromAllUsers": False}) or {}
        found += got.get("items") or []
        if not got.get("items") or len(found) >= (got.get("totalCount") or 0):
            return [m for m in found if HEADER.fullmatch(m.get("name") or "")]
        page += 1

def header_part(api, want):
    """The header image's media ID, or None, and the account's header images to remove once the CSS is set."""
    def wrong(m):
        if (m.get("contentType"), m.get("size")) != (want["type"], want["bytes"]):
            return "it is %s bytes of %s" % (m.get("size"), m.get("contentType"))
        status, kind, body = api.media(m["id"])
        if status != 200:
            return "its address answers HTTP %d" % status
        if (kind or "").split(";")[0].strip() != want["type"]:
            return "its address serves %s" % kind
        if want["type"] != "image/svg+xml":
            return "its address serves other bytes" if hashlib.sha256(body).hexdigest() != want["sha256"] else None
        served, why = svg_elements(body)
        if why:
            return "its address serves an SVG that %s, so no browser draws it" % why
        served = {n.lower(): count for n, count in served.items()}
        lost = [n for n, count in want["elements"].items() if served.get(n.lower(), 0) < count]
        if lost:
            return "its address serves it without %s, which Homarr's sanitiser removed" % listed(
                "<%s> (%d of %d)" % (n, want["elements"][n] - served.get(n.lower(), 0), want["elements"][n]) for n in lost)
        kept = svg_attributes(body)[0] or {}
        lost = [k for k, count in (want.get("attributes") or {}).items() if kept.get(k, 0) < count]
        if lost:
            return "its address serves it without the attributes %s, which Homarr's sanitiser removed" % listed(
                "%s (%d of %d)" % (k, want["attributes"][k] - kept.get(k, 0), want["attributes"][k]) for k in lost)
        return None
    have = header_medias(api)
    css = stored_css(api)
    good, why = None, []
    if want:
        # The one the stored CSS names first, so that a second copy never
        # moves it.
        for m in sorted((m for m in have if m["name"] == want["media"]), key=lambda m: m["id"] not in css):
            what = wrong(m)
            if what is None:
                good = m
                break
            why.append("%s: %s" % (m["id"], what))
    stale = [m for m in have if good is None or m["id"] != good["id"]]
    if good and not stale:
        say("OK", "the header image %s is in Homarr as %s, served at /api/user-medias/%s%s"
            % (want["file"], want["media"], good["id"],
               ", every element and attribute it draws with kept" if want["type"] == "image/svg+xml" else " byte for byte"))
    if want and not good:
        drift("the header image %s is not in Homarr as %s%s%s" % (
            want["file"], want["media"], " (%s)" % "; ".join(why) if why else "",
            ", so the custom CSS, which names it by the ID Homarr gives it, is compared once it is" if mode == "check" else ""))
    if stale:
        # The CSS still names an old one after a save that failed, so it is
        # read, not assumed.
        named = [m for m in ([good] if good else []) + stale if m["id"] in css]
        drift("header images %s: %s, and the custom CSS names %s" % (
            "besides %s (%s), which the declaration names" % (good["name"], good["id"]) if good else "nothing declares",
            listed("%s (%s)" % (m["name"], m["id"]) for m in stale),
            listed("%s (%s)" % (m["name"], m["id"]) for m in named) if named else "none of them"))
    if mode == "check":
        return (good or {}).get("id"), []
    if not want or good:
        return (good or {}).get("id"), stale
    with open(os.path.join(os.path.dirname(env["DECLARATION"]), want["file"]), "rb") as f:
        content = f.read()
    if hashlib.sha256(content).hexdigest() != want["sha256"]:
        fail("config/static/homarr/%s changed while homarr.sh read it: make dashboard again" % want["file"])
        return None, []
    # Each file uploaded, as {id, url} from v2.9.0, its ID alone before
    # (packages/api/src/router/medias/media-router.ts at v2.17.1).
    ids = api.upload(want["media"], want["type"], content) or []
    made = ids[0]["id"] if len(ids) == 1 and isinstance(ids[0], dict) and isinstance(ids[0].get("id"), str) else ""
    # The ID goes into the CSS, so it must be what createId makes.
    if not re.fullmatch(r"[a-z0-9]{1,32}", made):
        fail("Homarr answered the header image's upload with %s, not one media's ID" % json.dumps(ids)[:120])
        return None, []
    what = wrong({"id": made, "contentType": want["type"], "size": want["bytes"]})
    if what:
        # Removed again, and the CSS left naming the image it had.
        fail("Homarr took the header image as %s, and %s" % (made, what))
        return None, [{"id": made, "name": want["media"]}]
    say("SET", "the header image %s, uploaded as %s, at /api/user-medias/%s" % (want["file"], want["media"], made))
    return made, stale

def header_prune(api, stale):
    if not stale:
        return
    # Read back, not taken from the save: one Homarr acknowledged and did not
    # keep leaves the CSS naming the image it replaced.
    css = stored_css(api)
    held = [m for m in stale if m["id"] in css]
    if held:
        fail("Homarr's custom CSS still names the header images %s, so they stay: make dashboard again"
             % listed("%s (%s)" % (m["name"], m["id"]) for m in held))
        stale = [m for m in stale if m not in held]
        if not stale:
            return
    for m in stale:
        api.m("media.deleteMedia", {"id": m["id"]})
    left = {m["id"] for m in header_medias(api)}
    kept = [m for m in stale if m["id"] in left]
    if kept:
        fail("Homarr kept the header images %s" % listed(m["name"] for m in kept))
    else:
        say("SET", "removed the header images %s" % listed("%s (%s)" % (m["name"], m["id"]) for m in stale))

def jobs_part(api):
    def read():
        return {j["name"]: j for j in api.q("cronJobs.getJobs") or []}
    def wrong(have):
        out = {}
        for n, j in have.items():
            what = [] if j.get("isEnabled") else ["is off"]
            if j.get("cron") != JOBS[n]:
                what.append("runs at %s, not %s" % (json.dumps(j.get("cron")), json.dumps(JOBS[n])))
            if what:
                out[n] = what
        return out
    have = read()
    if set(have) != set(JOBS):
        fail("Homarr's background jobs are %s. homarr.sh knows %s" % (listed(have), listed(JOBS)))
        return
    off = wrong(have)
    if not off:
        say("OK", "the background jobs run on Homarr's own schedules: %s" % listed(JOBS))
        return
    if drift("the background jobs differ: %s" % "; ".join("%s %s" % (n, " and ".join(w)) for n, w in sorted(off.items()))):
        for n in sorted(off):
            if have[n].get("cron") != JOBS[n]:
                api.m("cronJobs.updateJobInterval", {"name": n, "cron": JOBS[n]})
            if not have[n].get("isEnabled"):
                api.m("cronJobs.enableJob", n)
        kept = wrong(read())
        if kept:
            fail("Homarr did not keep the background jobs %s" % listed(kept))
        else:
            say("SET", "the background jobs %s, on and at Homarr's own schedules" % listed(off))

# Homarr seeds its assistant at every start that finds none, on and asking
# Homarr's own hosted provider at homarr.dev, whatever NO_EXTERNAL_CONNECTION
# says (packages/db/migrations/seed.ts at v2.17.1), and every signed-in user is
# then offered a chat that would send what they can read there. Nothing here
# declares one. clearCredentials turns it off without asking the provider
# anything, as updateConfiguration would (packages/api/src/router/assistant.ts).
def assistant_part(api):
    have = api.q("assistant.getAdminConfiguration") or {}
    if not have.get("enabled"):
        say("OK", "the assistant is off, so Homarr offers no chat with a model provider")
    elif drift("the assistant is on, asking the provider %s at %s" % (have.get("provider"), have.get("baseUrl"))):
        api.m("assistant.clearCredentials")
        if (api.q("assistant.getAdminConfiguration") or {}).get("enabled"):
            fail("Homarr did not keep its assistant off")
        else:
            say("SET", "the assistant off, which Homarr seeds on")

def widgets_part(api):
    # Homarr seeds its sample custom widgets by id and puts back any that is
    # missing at each start (seedDefaultCustomWidgetsAsync at v2.17.1). A copy
    # stored by upstream's image names jsDelivr, so it is removed, and the
    # next start seeds it again from the image built here, its addresses
    # Homarr's own (images/homarr). One someone made that names jsDelivr is
    # left alone, and named.
    stale, made = [], []
    for w in api.q("customWidget.list") or []:
        try:
            full = api.q("customWidget.get", {"id": w["id"]}) or w
        except ApiError as exc:
            if exc.status != 404:
                raise
            full = w
        if "cdn.jsdelivr.net" in json.dumps(full):
            (stale if str(w["id"]).startswith("seed-") else made).append(w)
    for w in made:
        fail("the custom widget %s names jsDelivr: edit it in Homarr's custom widgets page, or delete it"
             % w.get("name", w["id"]))
    names = listed(w.get("name", w["id"]) for w in stale)
    if not stale:
        if not made:
            say("OK", "no custom widget names jsDelivr")
    elif drift("the sample widget%s %s, stored before Homarr was built here, name%s jsDelivr"
               % ("s" if len(stale) > 1 else "", names, "" if len(stale) > 1 else "s")):
        for w in stale:
            api.m("customWidget.delete", {"id": w["id"]})
        say("SET", "removed the sample widget%s %s, which Homarr's next start seeds again with its own addresses"
            % ("s" if len(stale) > 1 else "", names))

def search_part(api, want):
    fields = ("short", "urlTemplate", "iconUrl", "description")
    def read():
        mine, extra = {}, []
        for e in (api.q("searchEngine.getPaginated", {"page": 1, "pageSize": 100, "search": ""}) or {}).get("items") or []:
            key = next((k for k, w in want.items() if w["name"] == e["name"]), None)
            (extra.append(e) if key is None or key in mine else mine.__setitem__(key, e))
        return mine, extra
    def wrong(mine):
        return {k: [f for f in fields if mine[k].get(f) != w[f]] + ([] if mine[k].get("type") == "generic" else ["type"])
                if k in mine else ["missing"] for k, w in want.items()
                if k not in mine or mine[k].get("type") != "generic" or any(mine[k].get(f) != w[f] for f in fields)}
    mine, extra = read()
    off = wrong(mine)
    if not off and not extra:
        say("OK", "the search engines are as declared: %s" % listed(w["name"] for w in want.values()))
        return
    for k, what in sorted(off.items()):
        drift("the search engine %s %s" % (want[k]["name"], "is missing" if what == ["missing"] else "differs in " + ", ".join(what)))
    if extra:
        drift("search engines nothing declares: %s" % listed(e["name"] for e in extra))
    if mode == "check":
        return
    for k, what in off.items():
        body = {"name": want[k]["name"], "type": "generic", **{f: want[k][f] for f in fields}}
        # Homarr's edit takes no short name, so one that differs is made anew.
        if k in mine and "short" not in what:
            body.pop("short")
            api.m("searchEngine.update", dict(body, id=mine[k]["id"]))
        else:
            if k in mine:
                api.m("searchEngine.delete", {"id": mine[k]["id"]})
            api.m("searchEngine.create", body)
    for e in extra:
        api.m("searchEngine.delete", {"id": e["id"]})
    mine, left = read()
    kept = wrong(mine)
    if kept or left:
        fail("Homarr did not keep the search engines %s" % listed([want[k]["name"] for k in kept] + [e["name"] for e in left]))
    else:
        say("SET", changed("search engine", [want[k]["name"] for k in off], [e["name"] for e in extra]))

# Undeclared apps are removed only after the integrations, as one an
# integration links cannot be: the migration that added the link gave it no
# ON DELETE (packages/db/migrations/sqlite/0034_add_app_reference_to_integration.sql).
def apps_part(api, want):
    fields = ("href", "pingUrl", "iconUrl", "description")
    def read():
        mine, extra = {}, []
        for a in api.q("app.all") or []:
            key = next((k for k, w in want.items() if w["name"] == a["name"]), None)
            (extra.append(a) if key is None or key in mine else mine.__setitem__(key, a))
        return mine, extra
    def wrong(mine):
        return {k: [f for f in fields if (mine[k].get(f) or None) != w[f]] if k in mine else ["missing"] for k, w in want.items()
                if k not in mine or any((mine[k].get(f) or None) != w[f] for f in fields)}
    mine, extra = read()
    off = wrong(mine)
    if not off and not extra:
        say("OK", "the apps are as declared: %s" % listed(w["name"] for w in want.values()))
        return {k: a["id"] for k, a in mine.items()}, []
    for k, what in sorted(off.items()):
        drift("the app %s %s" % (want[k]["name"], "is missing" if what == ["missing"] else "differs in " + ", ".join(what)))
    if extra:
        drift("apps nothing declares: %s" % listed(a["name"] for a in extra))
    if mode == "check" or not off:
        return {k: a["id"] for k, a in mine.items()}, extra if mode != "check" else []
    for k in off:
        body = {"name": want[k]["name"], **{f: want[k][f] for f in fields}}
        if k in mine:
            api.m("app.update", dict(body, id=mine[k]["id"]))
        else:
            api.m("app.create", body)
    mine, extra = read()
    kept = wrong(mine)
    if kept:
        fail("Homarr did not keep the apps %s" % listed(want[k]["name"] for k in kept))
    else:
        say("SET", changed("app", [want[k]["name"] for k in off], []))
    return {k: a["id"] for k, a in mine.items()}, extra

def apps_prune(api, extra):
    for a in extra:
        api.m("app.delete", {"id": a["id"]})
    left = {a["id"] for a in api.q("app.all") or []} & {a["id"] for a in extra}
    if left:
        fail("Homarr kept the apps %s" % listed(a["name"] for a in extra if a["id"] in left))
    elif extra:
        say("SET", changed("app", [], [a["name"] for a in extra]))

def integrations_part(api, want, app_ids):
    def read():
        mine, extra = {}, []
        for i in api.q("integration.all") or []:
            key = next((k for k, w in want.items() if w["name"] == i["name"]), None)
            (extra.append(i) if key is None or key in mine else mine.__setitem__(key, i))
        return mine, extra
    # A test that fails for any reason but a refused or unreadable key says
    # the service is not answering, which no converge changes. Homarr tests
    # Jellyfin with /System/Ping, which Jellyfin answers to anyone
    # (Jellyfin.Api/Controllers/SystemController.cs L102-106 at v12.2), so its
    # stored key is put to /System/Info, which needs one, through Homarr's own
    # request on the integration (integration-request.ts), which only an
    # administrator may make.
    keyed = {"jellyfin": "/System/Info"}
    down = {}
    def judge(key, have):
        w = want[key]
        detail = api.q("integration.byId", {"id": have["id"]}) or {}
        wrong = []
        if detail.get("kind") != w["kind"]:
            wrong.append("its kind is %s, not %s" % (detail.get("kind"), w["kind"]))
        if detail.get("url") != w["url"]:
            wrong.append("its URL is %s, not %s" % (detail.get("url"), w["url"]))
        if ((detail.get("app") or {}).get("id")) != app_ids.get(w["app"]):
            wrong.append("it links %s, not the app %s" % ((detail.get("app") or {}).get("name") or "no app", w["app"]))
        kinds = sorted(s.get("kind") for s in detail.get("secrets") or [])
        if kinds != ["apiKey"]:
            wrong.append("it keeps the secrets %s, not an API key alone" % listed(kinds))
        if not wrong:
            test = api.q("integration.testConnection", {"id": have["id"]}) or {}
            if test.get("error") == "missingSecret":
                wrong.append("Homarr cannot read its stored key (missingSecret): HOMARR_SECRET_ENCRYPTION_KEY is not"
                             " the key it was stored with")
            elif test.get("error") == "authorization":
                wrong.append("%s refuses its stored key (authorization)" % w["name"])
            elif not test.get("success"):
                down[key] = test.get("error") or "no answer"
            elif w["kind"] in keyed:
                try:
                    reply = api.m("integration.request", {"integrationId": have["id"], "method": "GET", "path": keyed[w["kind"]]}) or {}
                except ApiError as exc:
                    reply = {"error": str(exc)}
                if reply.get("status") in (401, 403):
                    wrong.append("%s refuses its stored key (HTTP %d on %s)" % (w["name"], reply["status"], keyed[w["kind"]]))
                elif not reply.get("ok"):
                    down[key] = reply.get("error") or "HTTP %s on %s" % (reply.get("status"), keyed[w["kind"]])
        return wrong
    mine, extra = read()
    off = {k: judge(k, mine[k]) if k in mine else ["missing"] for k in want}
    off = {k: v for k, v in off.items() if v}
    for k, why in sorted(down.items()):
        fail("Homarr's test of %s at %s failed (%s), so whether its stored key works is unknown: %s is down or not"
             " answering, which a converge does not change" % (want[k]["name"], want[k]["url"], why, want[k]["name"]))
    if not off and not extra:
        if not down:
            say("OK", "the integrations are as declared, each linked to its app, and each stored key works: %s"
                % listed(w["name"] for w in want.values()))
        return {k: i["id"] for k, i in mine.items()}
    for k, what in sorted(off.items()):
        drift("the integration %s %s" % (want[k]["name"], "is missing" if what == ["missing"] else "differs: " + "; ".join(what)))
    if extra:
        drift("integrations nothing declares: %s" % listed(i["name"] for i in extra))
    if mode == "check":
        return {k: i["id"] for k, i in mine.items()}
    for i in extra:
        api.m("integration.delete", {"id": i["id"]})
    for k in off:
        w = want[k]
        value = env.get(w["secret"], "")
        if not value:
            fail("%s is empty in .env, so Homarr cannot be given %s's key" % (w["secret"], w["name"]))
            continue
        if k in mine and off[k] != ["missing"] and any(r.startswith("its kind") for r in off[k]):
            api.m("integration.delete", {"id": mine[k]["id"]})
            del mine[k]
        secret = [{"kind": "apiKey", "value": value}]
        if k in mine:
            result = api.m("integration.update", {"id": mine[k]["id"], "name": w["name"], "url": w["url"], "secrets": secret,
                                                  "appId": app_ids.get(w["app"])})
        else:
            result = api.m("integration.create", {"name": w["name"], "url": w["url"], "kind": w["kind"], "secrets": secret,
                                                  "attemptSearchEngineCreation": False, "app": {"id": app_ids.get(w["app"])}})
        if (result or {}).get("error"):
            fail("Homarr could not reach %s at %s with %s (%s), and keeps what it had"
                 % (w["name"], w["url"], w["secret"], (result["error"] or {}).get("type", result["error"])))
    mine, left = read()
    kept = {k: judge(k, mine[k]) if k in mine else ["missing"] for k in off}
    kept = {k: v for k, v in kept.items() if v}
    if left:
        fail("Homarr kept the integrations %s" % listed(i["name"] for i in left))
    for k, what in sorted(kept.items()):
        fail("the integration %s still %s" % (want[k]["name"], "is missing" if what == ["missing"] else "differs: " + "; ".join(what)))
    if not kept and not left:
        say("SET", changed("integration", [want[k]["name"] for k in off], [i["name"] for i in extra]))
    return {k: i["id"] for k, i in mine.items()}

# A group's one permission: integration-interact-all, where interact is true.
INTERACT = "integration-interact-all"

def groups_part(api, want):
    declared = [g["name"] for g in want]
    holds = {g["name"]: [INTERACT] if g["interact"] else [] for g in want}
    def read():
        return {g["name"]: dict(g, **(api.q("group.getById", {"id": g["id"]}) or {})) for g in api.q("group.getAll") or []}
    def wrong(have):
        out = []
        for name in declared:
            if name not in have:
                out.append(("missing", name, "the group %s is missing" % name))
            elif sorted(have[name].get("permissions") or []) != holds[name]:
                out.append(("permissions", name, "the group %s holds %s, not %s"
                            % (name, listed(have[name].get("permissions") or []), listed(holds[name]))))
        if have.get(EVERYONE, {}).get("permissions"):
            out.append(("permissions", EVERYONE, "everyone, every signed-in user, holds %s" % listed(have[EVERYONE]["permissions"])))
        if ADMINS in have and sorted(have[ADMINS].get("permissions") or []) != ["admin"]:
            out.append(("permissions", ADMINS, "credentials-admin holds %s, not admin alone" % listed(have[ADMINS].get("permissions") or [])))
        for name in (EVERYONE, ADMINS):
            if name in have and (have[name].get("homeBoardId") or have[name].get("mobileHomeBoardId")):
                out.append(("home", name, "%s has a home board, which no declaration gives it" % name))
        for name in sorted(set(have) - set(declared) - {EVERYONE, ADMINS}):
            out.append(("extra", name, "the group %s is not declared" % name))
        return out
    have = read()
    if ADMINS not in have:
        fail("Homarr has no credentials-admin group, so %s holds no admin: empty HOMARR_API_KEY, sudo rm -r %s/homarr,"
             " then make dashboard" % (ACCOUNT, env["CONFIG_ROOT"]))
    else:
        members = sorted(m.get("name") or "?" for m in have[ADMINS].get("members") or [])
        if members != [ACCOUNT]:
            fail("credentials-admin, Homarr's administrators, holds %s, not %s alone: delete the others in Homarr"
                 " (Manage, Users), and any Authentik group named credentials-admin" % (listed(members), ACCOUNT))
    off = wrong(have)
    if not off:
        say("OK", "the groups are as declared: %s. credentials-admin holds admin for %s alone"
            % ("; ".join("%s holds %s" % (n, listed(holds[n])) for n in declared), ACCOUNT))
        return {n: g["id"] for n, g in have.items()}
    for _, _, text in off:
        drift(text)
    if mode == "check":
        return {n: g["id"] for n, g in have.items()}
    for kind, name, _ in off:
        if kind == "extra":
            api.m("group.deleteGroup", {"id": have[name]["id"]})
    for kind, name, _ in off:
        if kind == "missing":
            api.m("group.createGroup", {"name": name})
    have = read()
    for kind, name, _ in off:
        if kind in ("missing", "permissions") and name in have:
            api.m("group.savePermissions", {"groupId": have[name]["id"], "permissions": ["admin"] if name == ADMINS else holds.get(name, [])})
        if kind == "home" and name in have:
            api.m("group.savePartialSettings", {"id": have[name]["id"], "settings": {"homeBoardId": None, "mobileHomeBoardId": None}})
    have = read()
    kept = wrong(have)
    if kept:
        for _, _, text in kept:
            fail("Homarr did not keep the groups: %s" % text)
    else:
        say("SET", "the groups as declared. They differed: %s" % "; ".join(text for _, _, text in off))
    return {n: g["id"] for n, g in have.items()}

def board_items(board, want, app_ids, integration_ids):
    layouts = {l["role"]: l["id"] for l in board["layouts"]}
    root = next((s for s in board["sections"] if s.get("kind") == "empty" and s.get("xOffset") == 0 and s.get("yOffset") == 0), None)
    root = root or {"id": "%s-root" % board["name"], "kind": "empty", "xOffset": 0, "yOffset": 0}
    items = []
    for item in want["items"]:
        options = dict(item["options"], appId=app_ids.get(item["app"])) if item["kind"] == "app" else dict(item["options"])
        if item["kind"] == "stats":
            options["entries"] = [{"id": e["id"], "integrationId": integration_ids[e["integration"]], "metric": e["metric"],
                                   "label": "", "hidden": False, "compact": False}
                                  for e in item["options"]["entries"] if e["integration"] in integration_ids]
        items.append({"id": item["id"], "kind": item["kind"], "options": options, "advancedOptions": ADVANCED,
                      "integrationIds": [integration_ids[i] for i in item["integrations"] if i in integration_ids],
                      "layouts": [{"layoutId": layouts[l], "sectionId": root["id"], "xOffset": item[l][0], "yOffset": item[l][1],
                                   "width": item[l][2], "height": item[l][3]} for l in ("base", "mobile") if l in layouts]})
    return root, items

def boards_part(api, want, app_ids, integration_ids, group_ids):
    names = {i["id"]: i["name"] for i in api.q("integration.all") or []}
    def read(name):
        return api.q("board.getBoardByName", {"name": name})
    def wrong(name, board):
        out = []
        if board["isPublic"]:
            out.append("it is public")
        changed = sorted(k for k, v in BOARD.items() if (board.get(k) if board.get(k) != "" else None) != v)
        if changed:
            out.append("its settings %s are not those every board is held to" % listed(changed))
        roles = {}
        for l in board["layouts"]:
            roles.setdefault(l["role"], []).append(l)
        if sorted(roles) != ["base", "mobile"] or any(len(v) != 1 for v in roles.values()):
            out.append("its layouts are %s, not one base and one mobile" % listed(l["role"] for l in board["layouts"]))
        for role, shape in LAYOUTS.items():
            for l in roles.get(role, []):
                if (l["columnCount"], l["breakpoint"], l.get("leftGutterColumnCount", 0), l.get("rightGutterColumnCount", 0)) != (shape["columnCount"], shape["breakpoint"], 0, 0):
                    out.append("its %s layout is %d columns from %d px with gutters %d and %d, not %d from %d with none"
                               % (role, l["columnCount"], l["breakpoint"], l.get("leftGutterColumnCount", 0), l.get("rightGutterColumnCount", 0), shape["columnCount"], shape["breakpoint"]))
        root, items = board_items(board, want[name], app_ids, integration_ids)
        if [s["id"] for s in board["sections"]] != [root["id"]]:
            out.append("it has %d sections, not its root alone" % len(board["sections"]))
        have = {i["id"]: i for i in board["items"]}
        missing = [item["id"] for item in items if item["id"] not in have]
        if missing:
            out.append("the item%s %s %s missing" % ("s" if len(missing) > 1 else "", listed(missing), "are" if len(missing) > 1 else "is"))
        differ = {}
        for item in items:
            h = have.pop(item["id"], None)
            if h is None:
                continue
            why = [what for what, a, b in (("kind", h["kind"], item["kind"]), ("options", h.get("options"), item["options"]),
                                           ("advanced options", h.get("advancedOptions"), item["advancedOptions"]))
                   if a != b]
            if sorted(h.get("integrationIds") or []) != sorted(item["integrationIds"]):
                why.append("integrations (%s)" % listed(names.get(i, i) for i in h.get("integrationIds") or []))
            place = lambda ls: sorted((l["layoutId"], l["sectionId"], l["xOffset"], l["yOffset"], l["width"], l["height"]) for l in ls)
            if place(h.get("layouts") or []) != place(item["layouts"]):
                why.append("position")
            if why:
                differ.setdefault(", ".join(why), []).append(item["id"])
        for why, ids in differ.items():
            out.append("the item%s %s differ%s in %s" % ("s" if len(ids) > 1 else "", listed(ids), "" if len(ids) > 1 else "s", why))
        if have:
            out.append("the item%s %s %s not declared" % ("s" if len(have) > 1 else "", listed("%s (%s)" % (k, v["kind"]) for k, v in have.items()),
                                                         "are" if len(have) > 1 else "is"))
        return out
    boards = {b["name"]: b for b in api.q("board.getAllBoards") or []}
    extra = sorted(set(boards) - set(want))
    if extra and drift("boards nothing declares: %s" % listed(extra)):
        for name in extra:
            api.m("board.deleteBoard", {"id": boards[name]["id"]})
        say("SET", "removed the boards %s" % listed(extra))
    ids = {}
    for name, w in want.items():
        if name not in boards:
            if not drift("the board %s is missing" % name):
                continue
            api.m("board.createBoard", {"name": name, "columnCount": LAYOUTS["base"]["columnCount"], "isPublic": False})
            say("SET", "created the board %s" % name)
        board = read(name)
        ids[name] = board["id"]
        off = wrong(name, board)
        if not off:
            say("OK", "the %s board is private, with the settings every board is held to, %d items as declared" % (name, len(w["items"])))
            continue
        if not drift("the %s board differs: %s" % (name, "; ".join(off))):
            continue
        if board["isPublic"]:
            api.m("board.changeBoardVisibility", {"id": board["id"], "visibility": "private"})
        if any(o.startswith("its settings") for o in off):
            api.m("board.savePartialBoardSettings", dict({k: ("" if k == "customCss" and v is None else v) for k, v in BOARD.items()}, id=board["id"]))
        if any(o.startswith("its layouts") or re.match(r"its (base|mobile) layout", o) for o in off):
            keep = [dict(l, **{"columnCount": LAYOUTS[l["role"]]["columnCount"], "breakpoint": LAYOUTS[l["role"]]["breakpoint"],
                               "leftGutterColumnCount": 0, "rightGutterColumnCount": 0})
                    for l in board["layouts"] if l["role"] in LAYOUTS]
            api.m("board.saveLayouts", {"id": board["id"], "layouts": [{k: l[k] for k in ("id", "name", "columnCount", "leftGutterColumnCount",
                                                                                         "rightGutterColumnCount", "breakpoint", "role")} for l in keep]})
            board = read(name)
        root, items = board_items(board, w, app_ids, integration_ids)
        if wrong(name, board):
            api.m("board.saveBoard", {"id": board["id"], "sections": [root], "items": items})
        kept = wrong(name, read(name))
        if kept:
            fail("Homarr did not keep the %s board: %s" % (name, "; ".join(kept)))
        else:
            say("SET", "the %s board as declared. It differed: %s" % (name, "; ".join(off)))
    return ids

def permissions_part(api, what, entity, want, label):
    """Group permissions exactly as declared, and no user's: a board's or an integration's."""
    read = lambda: api.q("%s.get%sPermissions" % (what, "Board" if what == "board" else "Integration"), {"id": entity})
    shown = lambda p: listed("%s %s" % (g["group"]["name"], g["permission"]) for g in p["groups"])
    have = read()
    pairs = lambda p: sorted((g["group"]["name"], g["permission"]) for g in p["groups"])
    users = lambda p: ["%s %s" % ((u.get("user") or {}).get("name"), u.get("permission")) for u in p.get("users") or []]
    if pairs(have) == sorted(want.items()) and not users(have):
        say("OK", "%s: %s, and no user's own" % (label, shown(have)))
        return
    if pairs(have) != sorted(want.items()):
        drift("%s: %s, not %s" % (label, shown(have), listed("%s %s" % kv for kv in want.items())))
    if users(have):
        drift("%s also: %s, a user's own" % (label, listed(users(have))))
    if mode == "check":
        return
    groups = {g["name"]: g["id"] for g in api.q("group.getAll") or []}
    noun = "Board" if what == "board" else "Integration"
    api.m("%s.saveGroup%sPermissions" % (what, noun), {"entityId": entity, "permissions": [
        {"principalId": groups[g], "permission": p} for g, p in sorted(want.items()) if g in groups]})
    api.m("%s.saveUser%sPermissions" % (what, noun), {"entityId": entity, "permissions": []})
    have = read()
    if pairs(have) != sorted(want.items()) or users(have):
        fail("Homarr did not keep %s: %s" % (label, shown(have)))
    else:
        say("SET", "%s: %s" % (label, shown(have)))

def homes_part(api, want, board_ids):
    declared = [g["name"] for g in want]
    def read():
        return sorted(api.q("group.getAll") or [], key=lambda g: g.get("position", 0))
    def wrong(have):
        by = {g["name"]: g for g in have}
        out = []
        for g in want:
            target = board_ids.get(g["home"]) if g["home"] else None
            h = by.get(g["name"])
            if h and (h.get("homeBoardId"), h.get("mobileHomeBoardId")) != (target, target):
                out.append(("home", g["name"], "the home board of %s is not %s" % (g["name"], g["home"] or "none")))
        order = [g["name"] for g in have if g["name"] != EVERYONE]
        if order[:len(declared)] != declared:
            out.append(("order", None, "the groups stand in the order %s, not with %s first" % (", ".join(order) or "none", ", ".join(declared))))
        return out
    have = read()
    off = wrong(have)
    if not off:
        say("OK", "the home boards are as declared, and %s stand first, in that order" % ", ".join(declared))
        return
    for _, _, text in off:
        drift(text)
    if mode == "check":
        return
    by = {g["name"]: g for g in have}
    for kind, name, _ in off:
        if kind == "home":
            target = board_ids.get(next(g["home"] for g in want if g["name"] == name))
            api.m("group.savePartialSettings", {"id": by[name]["id"], "settings": {"homeBoardId": target, "mobileHomeBoardId": target}})
    if any(kind == "order" for kind, _, _ in off):
        rest = [g["id"] for g in have if g["name"] not in declared and g["name"] != EVERYONE]
        api.m("group.savePositions", {"positions": [by[n]["id"] for n in declared if n in by] + rest})
    kept = wrong(read())
    if kept:
        for _, _, text in kept:
            fail("Homarr did not keep: %s" % text)
    else:
        say("SET", "the home boards and the groups' order as declared. They differed: %s" % "; ".join(text for _, _, text in off))

def keys_part(api):
    mine = env["KEY"].split(".")[0]
    others = [k for k in api.q("apiKeys.getAll") or [] if k["id"] != mine]
    if not others:
        say("OK", "HOMARR_API_KEY's is Homarr's only API key")
    elif drift("API keys besides HOMARR_API_KEY's: %s" % listed("%s (%s)" % (k["id"], (k.get("user") or {}).get("name")) for k in others)):
        for k in others:
            api.m("apiKeys.delete", {"apiKeyId": k["id"]})
        left = [k for k in api.q("apiKeys.getAll") or [] if k["id"] != mine]
        if left:
            fail("Homarr kept the API keys %s" % listed(k["id"] for k in left))
        else:
            say("SET", "removed the API keys %s" % listed(k["id"] for k in others))

# Homarr refuses every invitation call, and registration with one, while
# credentials sign-in is off (router/invite/checks.ts). The one-off, which has
# it on, removes any there are.
def invites_part(api):
    try:
        have = api.q("invite.getAll") or []
    except ApiError as exc:
        if exc.status != 403 or "Credentials provider is disabled" not in str(exc):
            raise
        say("OK", "no invitation can be made or used: Homarr refuses both while it signs in through Authentik alone")
        return
    if not have:
        say("OK", "no invitation: accounts come from Authentik alone")
    elif drift("invitations to make a local account: %d" % len(have)):
        for i in have:
            api.m("invite.deleteInvite", {"id": i["id"]})
        if api.q("invite.getAll"):
            fail("Homarr kept its invitations")
        else:
            say("SET", "removed %d invitation%s" % (len(have), "" if len(have) == 1 else "s"))

def users_part(api):
    others, oidc = [], 0
    for u in api.q("user.getAll") or []:
        provider = (api.q("user.getById", {"userId": u["id"]}) or {}).get("provider")
        if provider == "oidc":
            oidc += 1
        elif not (provider == "credentials" and u.get("name") == ACCOUNT):
            others.append("%s (%s)" % (u.get("name"), provider))
    if others:
        fail("users who sign in around Authentik: %s. Delete them in Homarr (Manage, Users)" % listed(others))
    else:
        say("OK", "no user but %s signs in without Authentik. Users signed in through it so far: %d" % (ACCOUNT, oidc))

def providers_part(api):
    status, raw = api.request("GET", "/api/auth/providers")
    try:
        offered = set(json.loads(raw)) if status == 200 else None
    except ValueError:
        offered = None
    if offered is None:
        fail("Homarr's /api/auth/providers answered HTTP %d" % status)
    elif offered - {"oidc", "empty"} or "oidc" not in offered:
        fail("Homarr offers the sign-ins %s, not Authentik's alone: AUTH_PROVIDERS in stacks/dashboard.yaml must be oidc"
             % listed(offered - {"empty"}))
    else:
        say("OK", "Homarr offers sign-in through Authentik and no other")

def converge(want):
    api = Homarr(env["API"], env["KEY"])
    try:
        keys = api.q("apiKeys.getAll") or []
    except ApiError as exc:
        if exc.status == 401:
            fail("HOMARR_API_KEY is refused: empty it in .env and run make dashboard, which makes a new one")
            return
        if exc.status == 403:
            fail("HOMARR_API_KEY's account is no administrator: empty it in .env and run make dashboard, which makes a new one")
            return
        raise
    # From v2.11 a key may be read-only, and with one no converge writes.
    if any(k["id"] == env["KEY"].split(".")[0] and k.get("readOnly") for k in keys):
        fail("HOMARR_API_KEY's key is read-only, so no converge can write: empty it in .env and run make dashboard,"
             " which makes a new one")
        return
    step = (api.q("onboard.currentStep") or {}).get("current")
    if step != "finish":
        fail("Homarr's onboarding is at %s, not finished: this database was not made by homarr.sh. sudo rm -r %s/homarr,"
             " then make dashboard, as everything in it is declared" % (step, env["CONFIG_ROOT"]))
        return
    say("OK", "Homarr's onboarding is finished")
    media_id, stale = header_part(api, want["header"])
    settings, unknown = want["settings"], ()
    if want["header"] and media_id:
        css = settings["branding"]["customTheme"]["customCss"] + HEADER_RULE % media_id
        settings = dict(settings, branding=dict(settings["branding"], customTheme=THEME(css)))
    elif want["header"]:
        unknown = (("branding", "customTheme"),)
    settings_part(api, settings, unknown)
    header_prune(api, stale)
    jobs_part(api)
    assistant_part(api)
    widgets_part(api)
    search_part(api, want["search_engines"])
    app_ids, extra_apps = apps_part(api, want["apps"])
    for text in want["waiting"]:
        say("skip", text)
    integration_ids = integrations_part(api, want["integrations"], app_ids)
    apps_prune(api, extra_apps)
    group_ids = groups_part(api, want["groups"])
    board_ids = boards_part(api, want["boards"], app_ids, integration_ids, group_ids)
    for name, board in want["boards"].items():
        if name in board_ids:
            permissions_part(api, "board", board_ids[name], {g: "view" for g in board["view"]}, "the %s board's viewers" % name)
    for key, i in want["integrations"].items():
        if key in integration_ids:
            permissions_part(api, "integration", integration_ids[key], {}, "the integration %s's groups" % i["name"])
    homes_part(api, want["groups"], board_ids)
    keys_part(api)
    invites_part(api)
    users_part(api)
    providers_part(api)


if mode == "expected":
    want, problems = load()
    for p in problems:
        say("FAIL", p)
    if want is not None:
        print(json.dumps(want, indent=2, sort_keys=True))
    sys.exit(1 if problems else 0)
try:
    if mode == "bootstrap":
        bootstrap()
    else:
        want, problems = load()
        for p in problems:
            fail("config/static/homarr/dashboard.yaml: %s" % p)
        if want is not None:
            converge(want)
except ApiError as exc:
    fail("Homarr's API refused a call: %s" % exc)
except (urllib.error.URLError, OSError, ValueError, KeyError) as exc:
    fail("Homarr's API could not be used: %s" % exc)
print("RESULT=%s" % ("fail" if failed else "ok"))
sys.exit(1 if failed and mode == "bootstrap" else 0)
PY
}

if [[ "${mode}" == expected ]]; then
  rc=0
  api expected || rc=$?
  exit "${rc}"
fi

# --- the account -------------------------------------------------------------------
# Homarr's onboarding belongs to whoever claims it first, so the account and
# its key are made on a one-off that publishes no port and offers passwords,
# before the service serves anyone from a database without them: a new one, a
# lost one, or one restored from before the profile was on, whatever .env
# holds. Without its key, a converge makes them again: on a database that has
# the account, by resetting its password through Homarr's own CLI.
bootstrap_undo() {
  pm rm -f media-homarr-bootstrap >/dev/null 2>&1 || true
  if [[ "$1" == true ]]; then stack_up homarr >/dev/null 2>&1 || true; fi
}
bootstrap() {
  local was _
  # Started again after a failure only where its account exists.
  was=false
  [[ "${step}" == finish && "$(pm inspect -f '{{.State.Running}}' media-homarr 2>/dev/null)" == true ]] && was=true
  # shellcheck disable=SC2064  # whether it is to run again
  trap "bootstrap_undo ${was}" EXIT
  echo "      making homarr-converge and its key on a one-off Homarr that publishes nothing"
  local out
  if [[ -e "$(stack_unit_dir)/media-homarr.container" ]]; then
    out="$(stack_down homarr 2>&1)" || { printf '%s\n' "${out}" >&2; exit 1; }
  fi
  out="$(STACK_RUN_AS=media-homarr-bootstrap stack_run -d -e AUTH_PROVIDERS=credentials -- homarr 2>&1)" ||
    { printf '%s\n' "${out}" >&2; exit 1; }
  for _ in $(seq 1 60); do
    curl -fsS -m 5 -o /dev/null "${BOOT}/api/health/live" 2>/dev/null && break
    sleep 5
  done
  if ! curl -fsS -m 5 -o /dev/null "${BOOT}/api/health/live" 2>/dev/null; then
    echo "FAIL  the one-off Homarr did not answer ${BOOT}/api/health/live within five minutes. Its last lines:" >&2
    pm logs --tail 20 media-homarr-bootstrap 2>&1 | sed 's/^/      /' >&2
    exit 1
  fi
  out="$(api bootstrap)" || { printf '%s\n' "${out}" | grep -v '^RESULT=' >&2; exit 1; }
  printf '%s\n' "${out}" | grep -v '^RESULT='
  pm stop media-homarr-bootstrap >/dev/null
  for _ in $(seq 1 30); do
    pm container exists media-homarr-bootstrap || break
    sleep 1
  done
  # Started by its unit, which the stack step installs after this on a first
  # install, and waits for its health then.
  if [[ -e "$(stack_unit_dir)/media-homarr.container" ]]; then
    out="$(stack_up homarr 2>&1)" || { printf '%s\n' "${out}" >&2; exit 1; }
  fi
  trap - EXIT
  load_env "${ROOT}/.env"
}

# Where onboarding stands in the database Homarr's unit would start it on,
# read by the image's own node (node:sqlite, Node 24) in a container with no
# network: "absent" without one. Homarr's every write locks the whole file
# (journal mode delete), so the read waits up to five seconds for one, as
# Homarr's own driver does (better-sqlite3 12.11.1, lib/database.js),
# where node:sqlite waits for none unless told (src/node_sqlite.h, timeout_).
onboarding() {
  local image
  image="$(stack_image homarr)" || return 1
  # shellcheck disable=SC2016  # JavaScript, not the shell's
  pm run --rm --quiet --pull never --network none --user "${PUID}:${PGID}" --entrypoint node \
    --mount "type=bind,src=${CONFIG_ROOT},dst=/config,readonly" "${image}" -e '
      const path = "/config/homarr/db/db.sqlite";
      try { require("node:fs").statSync(path); } catch (e) { if (e.code === "ENOENT") { console.log("absent"); process.exit(0); } throw e; }
      const { DatabaseSync } = require("node:sqlite");
      const row = new DatabaseSync(path, { readOnly: true, timeout: 5000 }).prepare("SELECT step FROM onboarding").get();
      console.log(row ? row.step : "none");'
}

if [[ "${mode}" == check ]]; then
  if [[ -z "${HOMARR_API_KEY:-}" ]]; then
    echo "FAIL  HOMARR_API_KEY is empty: make dashboard makes it"
    exit 1
  fi
else
  step="$(onboarding)" || true
  case "${step}" in
    finish) [[ -n "${HOMARR_API_KEY:-}" ]] || bootstrap ;;
    absent|start|user|group|setup) bootstrap ;;
    *) echo "FAIL  where onboarding stands in ${CONFIG_ROOT}/homarr/db/db.sqlite could not be read (${step:-no answer}), so Homarr is left as it is" >&2
       exit 1 ;;
  esac
  [[ "${mode}" == bootstrap ]] && exit 0
fi

# Bash reads a variable's value as an expression in arithmetic, a command
# substituted in a subscript included, and a leading 0 as octal.
SSO_WAIT="${SSO_WAIT:-900}"
if [[ ! "${SSO_WAIT}" =~ ^(0|[1-9][0-9]{0,8})$ ]]; then
  echo "SSO_WAIT must be a whole number of seconds" >&2
  exit 2
fi

if [[ "$(pm inspect -f '{{.State.Running}}' media-homarr 2>/dev/null)" != true ]]; then
  echo "FAIL  media-homarr is not running: make up" >&2
  exit 1
fi

fail=0
api_out="$(api "${mode}")" || { printf '%s\n' "${api_out}"; exit 1; }
printf '%s\n' "${api_out}" | grep -v '^RESULT=' || true
[[ "${api_out}" == *RESULT=ok* ]] || fail=1

# --- Authentik, from where Homarr sits -------------------------------------------------
# The browser carries only the redirect. Homarr exchanges the code with
# Authentik server to server, by the name extra_hosts pins, through the
# firewall's exception for its address and with Node's own trust store: the
# path Auth.js takes. Discovery is what it asks first.
#
# On an install the gateway may still be coming up, or Authentik still running
# its first migrations, and the sso step waits for neither while Jellyfin's
# single sign-on is unset, so a converge waits up to SSO_WAIT seconds, as
# jellyfin-sso.sh does, for what can clear by itself. A check asks once.

# One attempt, as "ok", "wait <cause>" or "stop <cause>".
discovery() {
  local out
  # A timeout rejects with a DOMException, whose code is the number 23 and
  # whose name is TimeoutError. Node's own errors carry a string code.
  # shellcheck disable=SC2016  # JavaScript, not the shell's
  out="$(timeout -k 10 30 podman exec -e ENDPOINT="${endpoint}" media-homarr node -e '
    fetch(process.env.ENDPOINT + ".well-known/openid-configuration", { signal: AbortSignal.timeout(10000), redirect: "manual" })
      .then(async (r) => {
        const body = await r.text();
        let issuer = "-";
        try { issuer = JSON.parse(body).issuer || "-"; } catch {}
        console.log("status " + r.status + " " + (r.status === 404 ? (body.startsWith("404 page not found") ? "traefik" : "authentik") : issuer));
      })
      .catch((e) => console.log("error " + ((e.cause && (e.cause.code || e.cause.name)) || (typeof e.code === "string" ? e.code : e.name))));' 2>&1)" || true
  case "${out}" in
    "status 200 ${endpoint}") echo ok ;;
    "status 200 "*) echo "stop the discovery document names the issuer ${out#status 200 }, not ${endpoint}: DOMAIN differs between this .env and the gateway's" ;;
    "status 404 traefik") echo "wait the gateway has no route for auth.${DOMAIN} yet: Traefik adds it once authentik-server runs" ;;
    "status 404 "*) echo "wait Authentik answers, and has no application homarr: the gateway's authentik step declares it, on install and on make reload" ;;
    "status 403 "*) echo "stop the gateway refused this VM's address with 403: it must be inside the gateway's LAN_SUBNET, and not banned by its CrowdSec" ;;
    "status 50"[234]" "*) echo "wait the gateway answers ${out:7:3}: Authentik is starting, or down" ;;
    "status "*) echo "wait Authentik answered HTTP ${out:7:3}" ;;
    "error ENOTFOUND"|"error EAI_AGAIN") echo "stop auth.${DOMAIN} does not resolve inside Homarr: its extra_hosts pin to PI_LAN_IP is missing" ;;
    "error ECONNREFUSED") echo "wait nothing accepts a connection at auth.${DOMAIN}:443: the gateway is down" ;;
    # This VM's forward chain drops, never rejects, so a missing exception
    # for Homarr shows as a timeout.
    "error TimeoutError"|"error AbortError"|"error UND_ERR_CONNECT_TIMEOUT") echo "wait auth.${DOMAIN} did not answer within 10 seconds: this VM's firewall drops Homarr's request unless its exception for 172.30.2.75 is loaded as .env renders it (make firewall-check), or the gateway is not answering" ;;
    "error "*CERT*|"error "*SIGNATURE*|"error ERR_TLS"*) echo "wait Homarr does not trust the certificate auth.${DOMAIN} presents (${out#error }): the gateway's wildcard may still be being issued" ;;
    "") echo "wait Homarr gave no answer within 30 seconds" ;;
    *) echo "wait Homarr could not ask: ${out}" ;;
  esac
}

began=${SECONDS}
said=$(( SECONDS - 60 ))
last=""
result="$(discovery)"
if [[ "${mode}" != check ]]; then
  while [[ "${result}" == wait* ]] && (( SECONDS - began < SSO_WAIT )); do
    if [[ "${result}" != "${last}" ]] || (( SECONDS - said >= 60 )); then
      echo "      waiting for Authentik ($(( (SECONDS - began) / 60 ))m of $(( (SSO_WAIT + 59) / 60 ))): ${result#wait }"
      last="${result}"
      said=${SECONDS}
    fi
    sleep 10
    result="$(discovery)"
  done
fi
if [[ "${result}" == ok ]]; then
  echo "OK    Homarr reaches Authentik's discovery document at ${endpoint}"
else
  echo "FAIL  Homarr cannot read ${endpoint}.well-known/openid-configuration: ${result#* }"
  if [[ "${result}" == wait* && "${mode}" != check ]]; then
    echo "      still so after $(( (SSO_WAIT + 59) / 60 ))m. make dashboard tries again"
  fi
  fail=1
fi

exit "${fail}"
