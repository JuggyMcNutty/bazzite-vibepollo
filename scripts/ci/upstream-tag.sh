#!/usr/bin/env bash
# Print the Vibepollo release tag to build for a channel.
#
#   upstream-tag.sh [nightly|stable]     (default: $CHANNEL, else nightly)
#
# nightly: newest published (non-draft) release, prerelease or not, so a
#          stable release newer than the last nightly still wins.
# stable:  GitHub's releases/latest (newest non-prerelease).
# Env: GITHUB_TOKEN (optional, raises the API rate limit).
set -euo pipefail
channel=${1:-${CHANNEL:-nightly}}
auth=()
[[ -n "${GITHUB_TOKEN:-}" ]] && auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
api() { curl -fsSL "${auth[@]}" -H 'Accept: application/vnd.github+json' "https://api.github.com/$1"; }

case $channel in
  nightly)
    tag=$(api 'repos/Nonary/Vibepollo/releases?per_page=30' |
      jq -r '[.[] | select(.draft | not)] | sort_by(.published_at) | last | .tag_name // empty') ;;
  stable)
    tag=$(api repos/Nonary/Vibepollo/releases/latest | jq -r '.tag_name // empty') ;;
  *) echo "unknown channel '$channel' (nightly|stable)" >&2; exit 2 ;;
esac
[[ $tag =~ ^v?[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.]+)?$ ]] || {
  echo "unexpected upstream tag for $channel: '$tag'" >&2; exit 1; }
printf '%s\n' "$tag"
