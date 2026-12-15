# Vibepollo 2.24.35 → RPMs for Bazzite (rpm-ostree)

> Scope update: this is no longer a one-off conversion. It is a fully automated GitHub Actions pipeline. The pipeline
> tracks the **latest stable** upstream Vibepollo release, builds RPMs from source, and bakes them into a
> **custom bootc image** derived from Bazzite (`stable` and `stable` deck). (The title is kept for history; at the
> time of writing the newest stable release is **2.18.9**, and 2.24.x are nightly prereleases.)

## Context
- Inputs: the Arch package `vibepollo-<ver>-1-x86_64.pkg.tar.zst` and `scripts/linux_install.sh`, which is Arch-only
  (pacman repo, kernel headers, firewall, next steps).
- Target host: Bazzite 45 Kinoite, kernel `7.3.6-ogc4.1.fc45.x86_64`, KWin 6.8.4, Qt 6.11.2, Secure Boot **on**,
  AMD/Intel only (no CUDA).

### Why the Arch binaries can't be repacked (verified on this host)
| Arch binary needs | Bazzite has | Result |
|---|---|---|
| `OPENSSL_4.1.0` | OpenSSL 4.0.3 | load failure |
| `libjpeg.so.8` | `libjpeg.so.62` | missing |
| `Qt_6.12` (`kwin-output-identity.so`) | Qt 6.11.2 | load failure |
| DKMS build at install, `/lib/modules` writes | read-only `/usr`, no dkms | impossible |
| alpm hooks, `/usr/lib/libkwin.so` bridge rebuild | `/usr/lib64`, no alpm | Arch-only |

Upstream ships a Fedora spec at every tag, `packaging/linux/copr/Sunshine.spec`. It is identical in structure for
2.18.9 and 2.24.35. It has `%caps` on the broker and host, a setuid KWin bridge in `%{_libdir}`, and strips the alpm files.
It also **already skips live setup when `rpm-ostree` is present**. That spec is our base.

## Decisions
- Build from source with upstream's Fedora spec plus a small overlay patch. `-DSUNSHINE_ENABLE_CUDA=OFF`.
- Delivery is a **custom bootc image**: `ghcr.io/<owner>/bazzite-vibepollo:stable` and `ghcr.io/<owner>/bazzite-deck-vibepollo:stable`.
  The kmod and the KWin bridge are built **inside the same image they ship in**, so kernel and KWin can never drift.
  This makes the earlier "soft pin / mismatch warning" idea unnecessary.
- Upstream channel: **stable releases only**, from GitHub `releases/latest`.
- CI: **GitHub Actions** in a new public repo. The MOK private key is an Actions secret.
- Secure Boot: modules are signed with our own MOK. The user enrolls it once; the image ships the public cert plus a helper.
- Image signing: cosign, following the ublue image-template convention, so `bootc switch` can use signature verification.

## Architecture
```
schedule (daily) / workflow_dispatch / push
        │
 ┌──────┴────────── job: resolve ─────────────────────────────┐
 │ upstream = GH API releases/latest  → e.g. 2.18.9           │
 │ base digests = ghcr.io/ublue-os/{bazzite,bazzite-deck}:stable│
 │ skip if (upstream, base digest, repo sha) already built    │
 │   (stored as OCI labels on our published image)            │
 └──────┬─────────────────────────────────────────────────────┘
        │ matrix: base ∈ {bazzite, bazzite-deck}
 ┌──────┴────────── job: build ───────────────────────────────┐
 │ buildah/podman multi-stage Containerfile:                  │
 │  stage "rpmbuild"  FROM base image                         │
 │    dnf5 install BuildRequires (+ kwin-devel, qt6, kernel-devel│
 │    for the image's own kernel if not already present)     │
 │    fetch source tarball at tag (git clone --recurse-submodules)│
 │    apply rpm/vibepollo.spec.patch, rpmbuild -bb           │
 │    rpmbuild vibepollo-kmod.spec (kver = image kernel),     │
 │    sign .ko with MOK secret (--mount=type=secret)         │
 │  stage "final"  FROM base image                            │
 │    dnf5 install /tmp/rpms/*.rpm ; depmod -a <kver>         │
 │    systemctl enable vibepollo-firstboot.service            │
 │    ostree container commit / bootc container lint          │
 │ push :stable, :stable-<upstreamver>-<basever>; cosign sign │
 │ upload RPMs as workflow artifacts + GitHub release assets  │
 └────────────────────────────────────────────────────────────┘
```

## Files to create (new repo, in this directory)
- `.github/workflows/build.yml` contains the resolve, build (matrix) and push/sign jobs. It is triggered by `schedule: '0 6 * * *'`,
  `workflow_dispatch` (with optional `version` and `force` inputs), and pushes to `main`. A disk-space cleanup step is included
  because the Bazzite base images are large.
- `.github/workflows/pr.yml` builds the images without pushing, for PRs.
- `Containerfile` is the multi-stage build described above, with `ARG BASE_IMAGE`, `ARG VIBEPOLLO_VERSION`, and labels
  `io.github.vibepollo.version`, `io.github.vibepollo.base-digest`, `io.github.vibepollo.repo-sha`.
- `scripts/resolve-versions.sh` covers the upstream latest stable tag, the base image digests (`skopeo inspect`), and the
  skip-if-already-built decision.
- `scripts/build-rpms.sh` runs inside the rpmbuild stage. It fetches the source, patches the spec, builds both RPMs, and signs the modules.
- `rpm/vibepollo.spec.patch` is the overlay on upstream `Sunshine.spec`:
  - It sets `build_version`, `branch` and `commit` from CI, forces CUDA off (no `install_cuda`), and uses the system gcc if `gcc14` is unavailable.
  - `%pre`: `%sysusers_create_compat` for `vibepollo.conf` and `vibeshine-vkms.conf`, so `%attr(…,vibepollo)` and `%caps` resolve.
  - It guards the `%pre/%preun/%postun` systemctl quiesce logic with the same rpm-ostree/container check that `%post` uses.
  - It adds the extra files below, plus a vendor preset that disables `vibeshine-drm-setup.service`.
  - The patch is written with fuzz tolerance. CI fails loudly if it no longer applies, so upstream drift is caught.
- `rpm/patches/0001-drm-ds5-install-packaged-mode.patch` gives `vibeshine-drm-install` and `vibeshine-ds5-install` a
  packaged-module mode. If a signed `.ko` exists under `/usr/lib/modules/$(uname -r)/extra/vibeshine/`, `status` passes
  (verifying the signer against `/usr/share/vibepollo/mok/vibepollo-mok.der`) and `install` is a no-op. They never use DKMS
  and never write to `/lib/modules`.
- `rpm/vibepollo-kmod.spec` builds `vibeshine_drm` and `vibeshine_ds5` from `/usr/src/vibeshine-{drm,ds5}-<ver>` against
  `/usr/src/kernels/<kver>`, signs them with `sign-file sha256`, and installs them to `/usr/lib/modules/<kver>/extra/vibeshine/`.
- `rpm/extra/vibepollo-firstboot.service` and `vibepollo-firstboot` set up a oneshot that is enabled in the image and
  runs once per machine (with a marker in `/var/lib/vibepollo`). It runs `systemd-sysusers`, does a udev reload, and adds
  firewalld `--add-service=vibepollo`. It prints a MOK status hint.
- `rpm/extra/vibepollo-bazzite-setup` is the interactive user step that replaces `linux_install.sh`. It enrolls the MOK
  (`mokutil --import` the shipped cert, only if it isn't enrolled), runs `vibepollo configure $SUDO_USER`, and enables
  `vibepollo-session-controller.service` with `--now`. It is also exposed as a `ujust vibepollo-setup` recipe in
  `/usr/share/ublue-os/just/60-vibepollo.just`.
- `scripts/gen-mok.sh` is a local, one-time script. It generates the MOK key/cert (`openssl req -x509 … -addext extendedKeyUsage=codeSigning`)
  and prints the `gh secret set MOK_KEY/MOK_DER` commands. The private key never enters the repo.
- `cosign.pub` (committed) and `COSIGN_PRIVATE_KEY` (secret), for image signing.
- `README.md` covers repo setup (secrets), `bootc switch ghcr.io/<owner>/bazzite-vibepollo:stable`, MOK enrollment,
  first run, how updates flow, and how to roll back to stock Bazzite.

## Steps
- [x] Clone upstream at `2.18.9` and diff the spec's `%install/%files` against the Arch package `.MTREE` to confirm coverage. Note any 2.18.9 vs 2.24.x spec differences the patch must tolerate.
- [x] Check that the Bazzite image includes `/usr/src/kernels/<kver>`. The host does (`7.3.6-ogc4.1.fc45`), but this must be confirmed in the container. If it is missing, install the matching `kernel-devel` from the Bazzite kernel repo in the rpmbuild stage.
- [x] Write `rpm/vibepollo.spec.patch`, then the packaged-mode patch for the install scripts. Review `installed_module_matches_signing_certificate`, `module_signing_trust_is_usable` and `report_enrollment_needed`.
- [x] Write `rpm/vibepollo-kmod.spec` and `scripts/build-rpms.sh`.
- [x] Write the `Containerfile` (multi-stage, secret mount for the MOK, `bootc container lint` at the end).
- [x] Write `scripts/resolve-versions.sh` and the workflows (resolve → matrix build → push + cosign + release assets).
- [x] Write the firstboot unit, the setup helper and the ujust recipe.
- [x] Write `scripts/gen-mok.sh` and `README.md`.
- [x] Do a local dry run of the `Containerfile` with podman on the host (with the user's go-ahead) before relying on CI.
- [x] The user creates the GitHub repo, sets the secrets (`MOK_KEY`, `MOK_DER`, `COSIGN_PRIVATE_KEY`), and triggers `workflow_dispatch`.

## Verification
- **CI gates (every build):** the spec patch applies; `rpmbuild` succeeds; `rpm -qp --filecaps` shows the caps on the broker and host; setuid is set on `libvibeshine-kwin-gpu.so`; there are no alpm/preflight files; in the final stage, every ELF under `/usr/bin/vibepollo*`, `/usr/libexec/vibeshine` and `/usr/lib64/libvibeshine*` passes `ldd` with no "not found"; `modinfo` on both `.ko` shows vermagic equal to the image kernel and the signer equal to the Vibepollo MOK; `bootc container lint` passes.
- **Idempotence:** a second scheduled run with unchanged inputs skips the build. A new Bazzite base digest or a new upstream stable tag triggers a rebuild.
- **On the host (by the user):** `sudo bootc switch --enforce-container-sigpolicy ghcr.io/<owner>/bazzite-vibepollo:stable` → reboot → `ujust vibepollo-setup` (MOK import) → reboot and approve the MOK → `mokutil --test-key`, `vibeshine-drm-install status` returns rc 0, and `systemctl status vibepollo-session-controller vibepollo vibeshine-vkms` is healthy → open https://localhost:47990, pair Moonlight, and stream. Watch `ausearch -m avc` for SELinux denials.
- **Rollback:** `bootc rollback`, or `bootc switch ghcr.io/ublue-os/bazzite:stable`.

## Risks / notes
- Upstream spec drift could break the overlay patch. CI fails visibly, and a manual `workflow_dispatch` with `version=` can pin a known-good tag.
- Upstream fetches npm dependencies during the build, so runners need network access (GitHub-hosted runners have it).
- The Bazzite images are several GB, so the cleanup step on the runner frees disk space before pulling them.
- SELinux is enforcing, and upstream ships no policy. A custom module may be needed if denials appear.
- Secrets hygiene: the MOK key is only exposed through a BuildKit/buildah `--secret` mount and never lands in a layer. CI checks the final image for `*.key`.
