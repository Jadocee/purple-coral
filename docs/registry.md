# The estate's registry

Sixteen images are made here, each from a Dockerfile in its directory
([facts.md](facts.md)):

- the Pi: Uptime Kuma's and Traefik's
- the media VM: Homarr's, Tdarr's, Bazarr's, FlareSolverr's, Aurral's and
  Audiobookshelf's
- the apps VM: BentoPDF's, SearXNG's, changedetection.io's and IT-Tools'
- the personal VM: Wallos's, Inbox Zero's, the household job's and its Up
  fetch's

CI builds each once, into this repository's packages on GHCR, private as the
repository is. A host pulls the image built from exactly its own files, and
builds any other itself.

Why each image is made, and what would retire it, is in
[upstream.md](upstream.md). Why CI publishes them rather than each host
building them, and why the registry is private, is in
[decisions.md](decisions.md): "The images made here are published, not built on
each host" and "A private registry".

## How a host knows it has the right one

An image's reference is `ghcr.io/jadocee/purple-coral/<name>:<tag>-<inputs>`:

- `<tag>` is the local tag, the upstream release.
- `<inputs>` is the first twelve hex digits of a SHA-256 over the
  Dockerfile's directory, file by file, its build arguments as the stacks
  resolve them from `.env`, and the platform it runs on.

`tools/images.sh` works the reference out the same way in CI and on the host.
So a host pulls only an image built from exactly its files, for its own
domain. For any other, it builds the image and tags it with that reference,
so the next run finds it. CI publishes a reference once and never replaces
it.

```bash
../tools/images.sh .          # in a directory: pull each image made here, or build it
../tools/images.sh . --list   # each one's name and the reference its inputs give
```

`make build`, `make update` and setup's stack step call it. Where `tools/` is
not checked out, they build as before.

## What each side needs

- **CI** ([.github/workflows/images.yml](../.github/workflows/images.yml))
  publishes on a push to `main` alone, with the workflow's own token and no
  stored secret. A pull request into `main` builds the same images with a
  token that writes no package, so it checks the patches without publishing.
  The hosts deploy `dev`, so between releases a host builds any image whose
  inputs `main` has not published.
- **The household's domain.** Homarr's, BentoPDF's and Inbox Zero's images
  carry the household's origin. CI builds them for the repository variable
  `ESTATE_DOMAIN`, which must hold `DOMAIN` as the hosts' `.env` files have
  it. Until it does, the hosts build those images themselves.
- **Each host** pulls with `GHCR_USER` and `GHCR_TOKEN` in its `.env`: a
  classic personal access token with `read:packages` and no other scope.
  `tools/images.sh` hands it to `podman login` on standard input. Podman keeps
  it in an auth file under `/run`, which a reboot empties, so each run logs in
  again. With no token set, the host builds every image itself.
- **The registry's name** follows the repository's, since CI publishes to
  `ghcr.io/` and the repository's name in lower case. Each `.env.example`
  leaves `IMAGE_REGISTRY` empty, which `tools/images.sh` reads as that name.
  A `.env` that still gives `ghcr.io/jadocee/estate`, the name before the
  repository was renamed, is read as the new one, with a note to empty it.

## What it does not do

It signs nothing. A keyless signature would publish this repository's
identity to a public transparency log, and a key would be one more secret
that nothing on the hosts verifies.

What binds an image to its source is the reference: only CI on `main` writes
to the packages, and a reference names its inputs. A token that can write
packages could still replace an image under its reference. A branch whose own
copy of the workflow asked for `packages: write` would get it, since a push
runs the workflow file it carries. What guards that is who may push a change
to a workflow, and the packages' access, which is the repository's.
