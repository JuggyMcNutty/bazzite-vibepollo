# vim: set ft=make :
# Shipped by the vibepollo RPM; imported by Bazzite's justfile (import? 60-custom.just).

# Set up the Vibepollo game-stream host. Options: setup | status | enroll | enable | disable | portal | gamemode | gamemode-off
[group("gaming")]
vibepollo-setup ACTION="setup" USER="":
    #!/usr/bin/bash
    set -euo pipefail
    action="{{ ACTION }}"
    user="{{ USER }}"
    case "$action" in
      status|portal|help) exec /usr/bin/vibepollo-bazzite-setup "$action" ;;
      *) VIBEPOLLO_USER="${user:-$USER}" exec sudo --preserve-env=VIBEPOLLO_USER \
           /usr/bin/vibepollo-bazzite-setup "$action" ${user:+"$user"} ;;
    esac
