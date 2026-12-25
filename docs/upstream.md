# Upstream: what each image made here changes, and what would retire it

Sixteen images are made here ([registry.md](registry.md)). The personal
VM's household job and its Up fetch are this tree's own. The other fourteen
are upstream's image with a change over it:

- **Nine serve a file from the household's own origin**, or ask the file's
  publisher for it. A page or job that asked a third party for the file told
  it the household's address and when it was in use.
- **Traefik's** holds the CrowdSec bouncer plugin, so a start asks no
  registry for it.
- **Homarr's** runs Valkey in Redis's place.
- **FlareSolverr's** runs Debian's current packages, Chromium among them, and
  its browser checks certificates.
- **Inbox Zero's** writes its settings in at build, so it runs on a read-only
  root, with two helpers of the estate's own beside it.
- **Aurral's** has no cloudflared, so no share link opens a tunnel to it
  from the internet past the gateway, and its Subsonic API stops answering
  an address after ten wrong passwords.
- **Audiobookshelf's** has its web client rewritten for the root of its
  host at build, so a start writes nothing and it runs on a read-only root.

**How a release is checked.** Each Dockerfile asserts the exact shape it
changes, such as a line, a URL or a count, and its build fails when
upstream's moves. The Images workflow
([.github/workflows/images.yml](../.github/workflows/images.yml)) builds every
image whose inputs change on a pull request into `main`, so a release that
moves what a patch expects fails there. Renovate's pull requests into `dev`
start no workflow, so such a release shows when a host builds it, which stops
before anything is replaced. [renovate.json5](../renovate.json5) names what
to read on each request.

**What would retire each.** Each row ends with a draft of the request that
would let the patch go. None has been filed: filing one is the operator's
([operator-checklist.md](operator-checklist.md)).

| Image | What it changes | What would retire it | The request, in one line |
|---|---|---|---|
| gateway/images/traefik | the CrowdSec bouncer plugin's source, from the catalogue's archive pinned by sha256, as a local plugin, so a start asks plugins.traefik.io nothing | Traefik starting a plugin pinned by `hash:` from the archive it holds, without asking the registry first, or the plugin in upstream's image | "Start a plugin pinned by hash from its cached archive when the registry cannot be reached: the hash already proves it is the one asked for." |
| gateway/images/uptime-kuma | the country-flag font its page loads, served by Kuma from its own copy rather than fetched from jsDelivr | Kuma passing its bundled font's URL to country-flag-emoji-polyfill, which takes one | "Serve the flag font from Kuma's own assets: the polyfill already takes a URL, and the image already carries the font." |
| media/images/homarr | every icon address its code gives jsDelivr, moved to `/icons/` on Homarr's origin, and the boards' icons served from there. Valkey's server and client in Redis's place, started by `run.sh` on a dump of their own | a setting for the icons' base address | "Make the dashboard-icons base URL configurable, so a self-hosted Homarr can serve its icons." |
| media/images/tdarr | Monaco, its plugin and flow editor, served from Tdarr's public folder rather than jsDelivr | Monaco in Tdarr's own build, or a setting for the loader's path | "Bundle Monaco with the web UI, or let @monaco-editor/loader's path be set." |
| media/images/bazarr | its announcements asked of GitHub first, where it already falls back | the order reversed upstream, or a setting for the address | "Fetch the announcements from GitHub first, the copy jsDelivr mirrors." |
| media/images/aurral | the cloudflared program removed, so Aurral marks its share tunnel unavailable rather than open a Cloudflare quick tunnel to its own port. Its Subsonic API's check of a password sent through a limit on failures | a setting that turns the tunnel off, or a build without cloudflared, and a limit on wrong passwords at `/rest` | "Add a setting that turns the share-link tunnel off, for installs behind their own reverse proxy." "Count wrong passwords, tokens and API keys at the Subsonic API in the sign-in limit." |
| media/images/audiobookshelf | its web client's base path written in once at build, for the root of its host, by the client's own `scripts/rewriteBuildBasePath.mjs`, which upstream's image runs in place at every start, so it runs on a read-only root | the rewrite made in a directory a start may write, or the path taken at build | "Rewrite the client for ROUTER_BASE_PATH into a writable directory, or take it as a build argument, so the image runs on a read-only root." |
| media/images/flaresolverr | Debian's current packages over upstream's, Chromium among them and no older than the Dockerfile's `CHROMIUM_FLOOR`. The two switches by which its browser takes any certificate removed | a release at each Debian Chromium update, and certificate checks on by default | "Rebuild on each Debian Chromium security update, and make --ignore-certificate-errors a setting, off by default." |
| apps/images/bentopdf | every engine, worker and font its tools fetch from jsDelivr, githack and Google Fonts, served from the image | a self-hosted build with its assets local | "Offer a build of the self-hosted image whose engines and fonts ship inside it." |
| apps/images/changedetection | html2canvas and piexifjs (its diff page's two scripts) served from its own static files, certificates checked on every fetch, no default watches on a fresh datastore and a stop that waits for no check longer than five seconds | the two scripts bundled, certificate checks on by default or as a setting, a setting for the default watches and a stop that leaves a fetch in flight behind | "Verify TLS certificates in the requests fetcher, or make it a setting. Let a fresh install start without the example watches. On SIGTERM, leave fetches in flight behind rather than joining them." |
| apps/images/it-tools | My IP's country data served beside the page rather than from jsDelivr | a setting for the lookup data's base address | "Let the iplookup data's URL be configured, or ship the data with the build." |
| apps/images/searxng | ClearURLs' rules asked of GitHub first, where ClearURLs publishes them | the publisher's address first upstream | "Ask ClearURLs' own publication before the jsDelivr mirror in CLEAR_LIST_URL." |
| personal/tools/inbox-zero | its eleven public settings written in once at build, by upstream's own rewrite, so it runs on a read-only root. The estate's own helpers, `kv.mjs` and `relay.mjs`, stay | the settings read at run time, with no files rewritten at start | "Read the NEXT_PUBLIC settings at run time, so the image runs on a read-only root." |
| personal/tools/wallos | its logo search asking GitHub's raw host, not jsDelivr, for the two icon collections | a setting for the collections' address | "Let the icon search's sources be configured, or ask each collection's own host." |

When a request lands upstream, remove the patch in the same commit as the pin
that brings the release, and its row here with it.
