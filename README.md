# bazzite-vibepollo

Automated builds of [Vibepollo](https://github.com/Nonary/Vibepollo) (a Moonlight
game-stream host) baked into [Bazzite](https://bazzite.gg) bootc images.

Upstream ships Vibepollo for Arch only (`.pkg.tar.zst` + `linux_install.sh`). Those
binaries can't run on Bazzite: they need OpenSSL 4.1, Qt 6.12 and `libjpeg.so.8`, and
they build kernel modules with DKMS at install time, which is impossible on a
read-only `/usr`. This repo **rebuilds Vibepollo from source inside the Bazzite
image itself** and ships the result as a derived image. The images also include the
[NetBird](https://netbird.io) CLI/daemon and desktop UI.

| Image | Base |
|---|---|
| `ghcr.io/juggymcnutty/bazzite-vibepollo:stable` | `ghcr.io/ublue-os/bazzite:stable` |
| `ghcr.io/juggymcnutty/bazzite-deck-vibepollo:stable` | `ghcr.io/ublue-os/bazzite-deck:stable` |

Tags: `stable`, `stable-<vibepollo>`, `stable-<vibepollo>-<bazzite version>`. `stable` here
means the Bazzite base (`:stable`); Vibepollo itself follows the upstream **nightly** channel.

## How it works

```text
cron every 2h / push / manual
  └─ resolve   newest upstream nightly (channel: nightly|stable), latest NetBird,
  │            bazzite:stable + bazzite-deck:stable digests; skip unless one of
  │            those or this repo changed (compared with our image's labels)
  └─ build     (matrix: bazzite, bazzite-deck)
       stage rpmbuild  FROM the base image
         upstream packaging/linux/copr/Sunshine.spec + rpm/overlay-spec.py
         installer patch rpm/patches/packaged-modules.py (no DKMS)
         rpmbuild vibepollo  (CUDA off)  +  vibepollo-kmod (signed with your MOK)
       stage final     FROM the same base digest
         dnf install RPMs, depmod, enable vibepollo-firstboot
         NetBird + UI from pkgs.netbird.io (signed), vendor netbird.service
         scripts/verify-image.sh gates, bootc container lint
       push to GHCR, cosign sign, attach RPMs to a GitHub release
```

The kernel modules (`vibeshine_drm` virtual display, `vibeshine_ds5` DualSense) are
compiled against **the exact kernel in the image they ship in**, and the KWin GPU
bridge is checked against **the exact KWin**: it hooks one KWin function by symbol
name, so the build compares that function's declaration with the image's KWin
headers, the package requires that KWin build, and `verify-image.sh` refuses any
other pairing. A Bazzite update can never leave them mismatched. A new base digest
triggers a rebuild on the next scheduled run.

### Repository layout

| Path | Purpose |
|---|---|
| `Containerfile` | multi-stage image build |
| `rpm/overlay-spec.py` | anchored transforms on upstream's Fedora spec (version, CUDA off, gcc, scriptlet guards for image builds, sysusers, extra files) |
| `rpm/patches/packaged-modules.py` | adds a packaged-module mode to `vibeshine-drm-install` / `vibeshine-ds5-install` |
| `rpm/patches/static-ids.py` | pins `vibepollo` (880), `vibepollo-uinput` (881), `vibeshine-vkms` (882) so image `/usr` ownership matches the host's persistent `/etc` |
| `rpm/patches/source-fixes.py` | self-checking upstream source fixes (CUDA-off build, desktop tray on Fedora Atomic, native routing in the KWin GPU bridge) |
| `rpm/vibepollo-kmod.spec` | prebuilt, MOK-signed modules for one kernel |
| `rpm/extra/` | firstboot unit, `vibepollo-bazzite-setup`, `ujust` recipe, systemd preset, Gaming Mode host + identity sync |
| `gamescope/` | HDR10 capture + PipeWire race fix for the base image's gamescope (Terra / OGC fork) |
| `scripts/build-gamescope.sh` | rebuilds the base image's exact `terra-gamescope` SRPM with that patch |
| `scripts/build-rpms.sh` | runs inside the rpmbuild stage; checks the KWin bridge's hook against the image's KWin headers |
| `scripts/verify-image.sh` | in-image gates (ldd, module vermagic and signer, caps, KWin bridge routing, no keys) |
| `scripts/resolve-versions.sh` | what-to-build decision |
| `scripts/gen-mok.sh` | one-time key generation |
| `netbird/` | NetBird repo file, version lookup, vendor systemd unit, install script |
| `scripts/ci/*.sh` | workflow steps |

The overlays fail loudly when an upstream anchor disappears, so upstream packaging
changes break CI instead of shipping a wrong package. `pr.yml` also checks that the
overlays apply to the latest upstream release.

## One-time repository setup

1. Push this directory to a new **public** GitHub repo. Public repos get free
   runners and public GHCR packages.
2. Generate keys **outside the repo**, then upload them:
   ```bash
   scripts/gen-mok.sh                       # -> ~/.local/share/vibepollo-mok/
   gh secret set MOK_KEY < ~/.local/share/vibepollo-mok/mok.pem
   base64 -w0 ~/.local/share/vibepollo-mok/mok.der | gh secret set MOK_DER
   # optional image signing (needs cosign installed before gen-mok.sh):
   gh secret set COSIGN_PRIVATE_KEY < ~/.local/share/vibepollo-mok/cosign.key
   gh secret set COSIGN_PASSWORD --body ""
   git add cosign.pub && git commit -m "add cosign.pub" && git push
   ```
   **Back up `~/.local/share/vibepollo-mok/`.** If you lose the MOK key, every machine
   has to enroll a new one.
3. Actions → *build* → *Run workflow* (leave `version` blank for the newest nightly;
   pick `channel: stable` for upstream's latest stable release).
4. After the first push, make the GHCR packages public:
   Packages → `bazzite-vibepollo` → Settings → Change visibility.

## Install on a Bazzite machine

```bash
# KDE desktop image (use bazzite-deck-vibepollo for the Deck image)
sudo bootc switch ghcr.io/juggymcnutty/bazzite-vibepollo:stable
systemctl reboot

# after reboot, as your desktop user:
ujust vibepollo-setup
```

`ujust vibepollo-setup` does the following:

- checks the requirements: kernel ≥ 6.16, KDE, and that the kmod is present;
- **with Secure Boot on:** shows the key fingerprint and runs `mokutil --import` for
  the image's public module key (you choose a one-time password);
- runs `vibepollo configure <you>` and enables
  `vibepollo-session-controller.service`.

Then reboot once more. When the blue **MOK manager** appears, choose *Enroll MOK* →
*Continue* → *Yes*, enter the password, then *Reboot*. After that:

```bash
ujust vibepollo-setup status
mokutil --test-key /usr/share/vibepollo/mok/vibepollo-mok.der   # "already enrolled"
```

Open <https://localhost:47990>, create the Web UI login, and pair Moonlight.

`vibepollo-firstboot.service` runs automatically after every image update. It
re-creates the service accounts, reloads the uinput/uhid udev rules, opens the
`vibepollo` firewalld service, and reports the module-trust status.

### Gaming Mode (gamescope)

The machine host (`vibepollo.service`) only binds to a Plasma desktop session,
so it is off while Bazzite is in Gaming Mode. Opt in to a second host that runs
inside the gamescope session, once, from Desktop Mode:

```bash
ujust vibepollo-setup gamemode        # undo: ujust vibepollo-setup gamemode-off
```

- `vibepollo-gamemode.service` (user unit) starts with `gamescope-session-plus`
  and captures gamescope's own PipeWire stream.
- Moonlight sees **one host** in both modes: `vibepollo-gamemode-sync.path`
  mirrors the certificate, pairings, apps and covers from `/var/lib/vibepollo`
  into `~/.config/vibepollo-gamemode`. Pair clients and edit apps in Desktop Mode.
- **HDR:** the image ships the base image's own gamescope rebuilt with
  [`gamescope/0001-vibeshine-hdr10-pipewire-capture-ogc.patch`](gamescope/) as
  `/usr/libexec/vibepollo/gamescope`, selected through
  `/etc/gamescope-session-plus/sessions.d/`. It adds Vibepollo's HDR10 (BT.2020/PQ)
  stream capture and fixes an upstream PipeWire buffer race that crashes gamescope
  when a capture client reconnects. Stock `/usr/bin/gamescope` remains the
  fallback; `touch ~/.config/vibepollo-gamemode/stock-gamescope` selects it.
- Limits: the stream is capped at gamescope's output mode (no virtual display in
  Gaming Mode yet), and DualSense emulation is not available to the user host.

### NetBird

The NetBird daemon (`netbird.service`) is enabled and starts at boot. Join a network
once with either:

- the CLI: `netbird up` (add `--management-url https://…` for a self-hosted server);
- the UI: launch **NetBird** from the app menu. A tray icon appears; click *Connect*
  and log in.

State lives in `/var/lib/netbird` and survives image updates. NetBird updates come
with image rebuilds: the scheduled job rebuilds once NetBird's RPM repo has both the
daemon and the UI of a new version, which can be later than the GitHub release. If the
repo has only one of them, the build keeps the previous version and the workflow run
shows a warning.
`netbird-ui` doesn't start automatically; add it to Plasma's autostart if you want
the tray icon at login.

### Updates and rollback

- Updates arrive through normal Bazzite updates (`ujust update` / `bootc upgrade`),
  because your machine now tracks this image.
- Roll back one deployment with `sudo bootc rollback`.
- Return to stock Bazzite with `sudo bootc switch ghcr.io/ublue-os/bazzite:stable`.

### Signature verification (optional)

If `COSIGN_PRIVATE_KEY` is set, images are signed. To enforce the signature, add a
`sigstoreSigned` policy for `ghcr.io/juggymcnutty` with `cosign.pub` in
`/etc/containers/policy.json` (same pattern as the existing `ghcr.io/ublue-os`
entry), then switch with
`sudo bootc switch --enforce-container-sigpolicy ghcr.io/juggymcnutty/bazzite-vibepollo:stable`.

## Local build

```bash
podman build \
  --secret id=mok_key,src=$HOME/.local/share/vibepollo-mok/mok.pem \
  --secret id=mok_der,src=$HOME/.local/share/vibepollo-mok/mok.der \
  --build-arg BASE_IMAGE=ghcr.io/ublue-os/bazzite:stable \
  --build-arg VIBEPOLLO_VERSION=2.18.9 \
  -t localhost/bazzite-vibepollo .
```

## Notes and limitations

- **Nightly channel.** The workflow builds upstream's newest published release
  (nightlies are GitHub prereleases, published ~07:50 UTC). Nightly fixes the Linux
  virtual-display HDR oversaturation in 2.18.x (KWin PQ without wide color gamut,
  upstream #707). To pin a build, run the workflow with `version=<tag>`; the next
  scheduled run moves back to the newest nightly.
- **HDR on the virtual display (Desktop Mode).** Upstream builds the KWin GPU bridge
  with native routing only in its Arch package. Without it KWin scans a virtual
  display out of 8-bit buffers, and Vibepollo 2.24.12+ then refuses every HDR launch
  on it ("Failed to activate the Linux private streaming display"). The overlay turns
  native routing on for releases that have the checked hook; older ones (2.18.x) keep
  upstream's legacy routing. A release that refuses HDR there but has no checked hook
  stops the build for review instead of falling back.
- **Desktop tray.** `vibepollo-tray` starts at Plasma login. Upstream's Fedora spec
  doesn't declare its PySide6 dependency, so the overlay adds `python3-pyside6`. Bazzite's
  versionlock makes dnf pick the build that matches the image's Qt (about 90 MiB with
  the Qt modules it links). The tray also rejected Fedora Atomic's `/home → var/home`
  symlink and showed a "Not a directory: 'home'" dialog at login;
  `rpm/patches/source-fixes.py` fixes that. To turn the tray off, use System Settings →
  Autostart.
- **No NVIDIA CUDA / NVENC / TrueHDR.** The build targets AMD/Intel VAAPI.
- **Toolchain:** Fedora 45 has no `gcc14`, so the system gcc is used and `-Werror` is
  turned off.
- **SELinux** is enforcing and upstream ships no policy. If something fails, check
  `sudo ausearch -m avc -ts recent`.
- **Hardening idea:** the workflows use version tags for third-party actions; pin
  them to commit SHAs if you want supply-chain pinning.
- **NetBird** is installed from its signed repo with package scriptlets disabled.
  Upstream's scriptlet would write `netbird.service` into `/etc`; the image ships an
  equivalent unit in `/usr/lib/systemd/system` that logs to the journal.
- `/usr/src/vibeshine-*` (upstream's DKMS sources) is still shipped, for reference
  only. `vibeshine-drm-setup.service` is disabled by preset and by firstboot.
