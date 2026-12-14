#!/usr/bin/env bash
# Point rootless podman at the runner's large /mnt volume.
set -euo pipefail
sudo mkdir -p /mnt/containers
sudo chown "$(id -u):$(id -g)" /mnt/containers
mkdir -p ~/.config/containers
cat >~/.config/containers/storage.conf <<'EOF'
[storage]
driver = "overlay"
graphroot = "/mnt/containers"
EOF
df -h / /mnt
