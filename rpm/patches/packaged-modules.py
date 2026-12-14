#!/usr/bin/python3 -I
"""Teach vibeshine-drm-install / vibeshine-ds5-install a packaged-module mode.

Bazzite is an image-based system: /usr is read-only and DKMS cannot run.
The vibepollo-kmod RPM ships signed modules under
    /usr/lib/modules/<kver>/extra/vibeshine/<module>.ko[.xz]
and the public MOK certificate at
    /usr/share/vibepollo/mok/vibepollo-mok.der

When a packaged module exists for the running kernel the installers:
  * `install`/`install-package`: verify, load, never build, never write /lib/modules
  * `status`: verify signer against the packaged certificate, report trust
  * `remove`: unload only
  * `enroll-key` / `signing-status`: operate on the packaged certificate

The transform anchors on stable function names (main, configure_install_paths)
rather than on line context, and fails loudly when an anchor disappears so
that upstream drift breaks CI instead of silently shipping DKMS behaviour.

Usage: packaged-modules.py <drm-install.in> <ds5-install.in>
"""

import re
import sys
from pathlib import Path
from typing import NoReturn

PACKAGED_DIR = "/usr/lib/modules"
PACKAGED_SUBDIR = "extra/vibeshine"
PACKAGED_CERT = "/usr/share/vibepollo/mok/vibepollo-mok.der"
MARKER = "# vibepollo-bazzite: packaged-module mode"


def die(msg) -> NoReturn:
    sys.stderr.write(f"packaged-modules.py: {msg}\n")
    sys.exit(1)


def replace_once(text, pattern, repl, what, flags=re.M | re.S):
    new, n = re.subn(pattern, repl, text, count=1, flags=flags)
    if n != 1:
        die(f"anchor not found: {what}")
    return new


DRM_BLOCK = r'''
{marker}
PACKAGED_CERTIFICATE="{cert}"

packaged_module_path() {{
  local kernel_release=$1 candidate
  for candidate in \
    "{pdir}/$kernel_release/{psub}/$MODULE_NAME.ko" \
    "{pdir}/$kernel_release/{psub}/$MODULE_NAME.ko.xz" \
    "{pdir}/$kernel_release/{psub}/$MODULE_NAME.ko.zst"; do
    if [[ -f "$candidate" && ! -L "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}}

packaged_mode_active() {{
  [[ -f "$PACKAGED_CERTIFICATE" && ! -L "$PACKAGED_CERTIFICATE" ]] || return 1
  packaged_module_path "$(current_kernel_release)" >/dev/null
}}

packaged_use_certificate() {{
  # Point every signature/MOK helper at the image-shipped public certificate.
  # No private key exists on the machine; signing paths are never reached.
  MOK_CERTIFICATE=$PACKAGED_CERTIFICATE
}}

packaged_verify() {{
  local kernel_release module_file
  kernel_release=$(current_kernel_release) || return 1
  validate_kernel_release "$kernel_release" || return 1
  require_supported_kernel "$kernel_release" || return 1
  module_file=$(packaged_module_path "$kernel_release") || {{
    error "no packaged ${{MODULE_NAME}} for ${{kernel_release}}; the vibepollo image does not match the booted kernel"
    error "update to the latest vibepollo image (bootc upgrade) and reboot"
    return 3
  }}
  verify_module_signature_matches_certificate "$module_file" || return 3
  log "packaged ${{MODULE_NAME}} for ${{kernel_release}}: ${{module_file}}"
}}

packaged_status() {{
  packaged_verify || return $?
  if [[ -d "$SYS_MODULE_ROOT/$MODULE_NAME" ]]; then
    log "${{MODULE_NAME}} is loaded"
  fi
  report_enrollment_needed
  module_signing_trust_is_usable || return 3
  report_loaded_module_freshness
}}

packaged_install() {{
  packaged_verify || return 1
  if ! module_signing_trust_is_available; then
    report_enrollment_needed
    log "run 'ujust vibepollo-setup' (or '{libexec}/${{PROGRAM_NAME}} enroll-key'), reboot, and approve the MOK request"
    return "$ENROLLMENT_PENDING_EXIT"
  fi
  report_loaded_module_freshness
}}

packaged_main() {{
  local action=${{1:-}}
  packaged_use_certificate
  case "$action" in
    install | install-package)
      require_root || return 1
      packaged_install
      ;;
    status)
      packaged_status
      ;;
    remove)
      require_root || return 1
      unload_module
      ;;
    enroll-key)
      packaged_enroll_signing_key
      ;;
    signing-status)
      signing_status
      ;;
    *)
      usage
      return 2
      ;;
  esac
}}

packaged_enroll_signing_key() {{
  # Upstream enroll_signing_key() calls prepare_signing_key(), which would try
  # to generate a private key. Packaged mode only enrolls the public cert.
  local enrollment_requested=0
  require_root || return 1
  require_command mokutil || return 1
  [[ -d "$EFI_FIRMWARE_ROOT" && ! -L "$EFI_FIRMWARE_ROOT" ]] || {{
    error "MOK enrollment requires a UEFI boot"
    return 1
  }}
  if ! mok_certificate_is_enrolled && ! mok_certificate_is_enrollment_pending; then
    log "requesting one-time MOK enrollment for the Vibepollo image module-signing key"
    log "Choose a temporary password. After reboot, pick 'Enroll MOK' in the blue MOK manager and enter it."
    mokutil --import "$MOK_CERTIFICATE" || return 1
    enrollment_requested=1
  elif ! mok_certificate_is_enrolled; then
    log "the Vibepollo module-signing key is already pending enrollment"
    enrollment_requested=1
  fi
  if ((enrollment_requested)); then
    log "reboot and complete the pending request in the firmware MOK manager"
  else
    log "the Vibepollo module-signing key is enrolled"
  fi
}}
'''

DS5_BLOCK = r'''
{marker}
PACKAGED_CERTIFICATE="{cert}"

packaged_module_path() {{
  local kernel_release=$1 candidate
  for candidate in \
    "{pdir}/$kernel_release/{psub}/$MODULE_NAME.ko" \
    "{pdir}/$kernel_release/{psub}/$MODULE_NAME.ko.xz" \
    "{pdir}/$kernel_release/{psub}/$MODULE_NAME.ko.zst"; do
    if [[ -f "$candidate" && ! -L "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}}

packaged_mode_active() {{
  [[ -f "$PACKAGED_CERTIFICATE" && ! -L "$PACKAGED_CERTIFICATE" ]] || return 1
  packaged_module_path "$(current_kernel_release)" >/dev/null
}}

packaged_main() {{
  local kernel_release
  kernel_release=$(current_kernel_release) || return 1
  case "${{1:-}}" in
    status)
      module_status
      ;;
    install)
      require_root || return 1
      packaged_module_path "$kernel_release" >/dev/null || {{
        error "no packaged ${{MODULE_NAME}} for ${{kernel_release}}"
        return 1
      }}
      load_module
      ;;
    remove)
      require_root || return 1
      if [[ -d "$SYS_MODULE_ROOT/$MODULE_NAME" ]]; then
        modprobe -r "$MODULE_NAME" || return 1
      fi
      ;;
    *)
      usage
      return 2
      ;;
  esac
}}
'''

DISPATCH = '''
  if packaged_mode_active; then
    packaged_main "$@"
    return
  fi
'''


def patch(path, block, anchor_after_paths):
    p = Path(path)
    text = p.read_text()
    if MARKER in text:
        print(f"{path}: already patched")
        return
    body = block.format(marker=MARKER, cert=PACKAGED_CERT, pdir=PACKAGED_DIR,
                        psub=PACKAGED_SUBDIR,
                        libexec="@VIBESHINE_PRIVILEGED_LIBEXEC_INSTALL_DIR@")
    # 1. Insert helper functions immediately before main().
    text = replace_once(text, r"^main\(\) \{", body.lstrip("\n") + "\nmain() {", "main()")
    # 2. Dispatch to packaged mode at the top of main(), after production
    #    paths are configured (drm) or immediately (ds5).
    if anchor_after_paths:
        text = replace_once(
            text,
            r'(^main\(\) \{\n.*?^  KERNEL_RELEASE_OVERRIDE=""\n)',
            lambda m: m.group(1) + DISPATCH,
            "main(): configure_install_paths block")
    else:
        text = replace_once(text, r"(^main\(\) \{\n)",
                            lambda m: m.group(1) + DISPATCH, "main() opener")
    p.write_text(text)
    print(f"{path}: patched")


def main():
    if len(sys.argv) != 3:
        die("usage: packaged-modules.py <vibeshine-drm-install.in> <vibeshine-ds5-install.in>")
    drm, ds5 = sys.argv[1:]
    # Required upstream helpers we rely on; fail early if renamed.
    drm_text = Path(drm).read_text()
    for fn in ("verify_module_signature_matches_certificate", "report_enrollment_needed",
               "module_signing_trust_is_usable", "module_signing_trust_is_available",
               "report_loaded_module_freshness", "mok_certificate_is_enrolled",
               "mok_certificate_is_enrollment_pending", "signing_status", "unload_module",
               "require_supported_kernel", "validate_kernel_release", "current_kernel_release"):
        if not re.search(rf"^{fn}\(\) ", drm_text, re.M):
            die(f"{drm}: required helper {fn}() missing upstream")
    ds5_text = Path(ds5).read_text()
    for fn in ("module_status", "load_module", "current_kernel_release", "usage"):
        if not re.search(rf"^{fn}\(\) ", ds5_text, re.M):
            die(f"{ds5}: required helper {fn}() missing upstream")
    patch(drm, DRM_BLOCK, anchor_after_paths=True)
    patch(ds5, DS5_BLOCK, anchor_after_paths=False)


if __name__ == "__main__":
    main()
