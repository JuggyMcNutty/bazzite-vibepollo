#!/usr/bin/env bash
# Decide what to build. Emits GitHub Actions outputs (or KEY=VALUE on stdout).
#
#   upstream_version   Vibepollo tag for $CHANNEL (default nightly; or $VERSION_OVERRIDE)
#   matrix             JSON matrix of variants that need (re)building
#   build              "true" if matrix is non-empty
#
# A variant is rebuilt when any of these differ from the labels on our last
# published image: upstream version, base image digest, this repo's commit.
#
# Env: IMAGE_REGISTRY (ghcr.io/<owner>), REPO_SHA, VERSION_OVERRIDE, FORCE,
#      CHANNEL (nightly|stable), GITHUB_TOKEN (optional, raises API rate
#      limit), VARIANTS (space list).
set -euo pipefail

IMAGE_REGISTRY=${IMAGE_REGISTRY:?ghcr.io/<owner>}
REPO_SHA=${REPO_SHA:-$(git rev-parse HEAD 2>/dev/null || echo unknown)}
VARIANTS=${VARIANTS:-"bazzite bazzite-deck"}
FORCE=${FORCE:-false}
TAG=${TAG:-stable}

emit() {
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then printf '%s=%s\n' "$1" "$2" >>"$GITHUB_OUTPUT"; fi
  printf '%s=%s\n' "$1" "$2"
}

api() {
  local auth=()
  [[ -n "${GITHUB_TOKEN:-}" ]] && auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
  curl -fsSL "${auth[@]}" -H 'Accept: application/vnd.github+json' "https://api.github.com/$1"
}

# --- upstream: newest release on the selected channel.
if [[ -n "${VERSION_OVERRIDE:-}" ]]; then
  upstream=$VERSION_OVERRIDE
else
  upstream=$(bash "$(dirname "$0")/ci/upstream-tag.sh" "${CHANNEL:-nightly}")
fi
[[ $upstream =~ ^v?[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.]+)?$ ]] || {
  echo "unexpected upstream tag: '$upstream'" >&2; exit 1; }
emit upstream_version "$upstream"

# --- NetBird: latest stable release (RPM version has no leading "v").
netbird=$(api repos/netbirdio/netbird/releases/latest | jq -r .tag_name)
netbird=${netbird#v}
[[ $netbird =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "unexpected netbird tag: '$netbird'" >&2; exit 1; }
emit netbird_version "$netbird"

entries=()
for v in $VARIANTS; do
  base="ghcr.io/ublue-os/$v:$TAG"
  base_digest=$(skopeo inspect --no-tags --format '{{.Digest}}' "docker://$base")
  base_version=$(skopeo inspect --no-tags --format '{{index .Labels "org.opencontainers.image.version"}}' "docker://$base")
  ours="$IMAGE_REGISTRY/$v-vibepollo:$TAG"
  labels=$(skopeo inspect --no-tags --format \
    '{{index .Labels "io.github.vibepollo.version"}} {{index .Labels "io.github.vibepollo.base-digest"}} {{index .Labels "io.github.vibepollo.repo-sha"}} {{index .Labels "io.github.vibepollo.netbird-version"}}' \
    "docker://$ours" 2>/dev/null || echo "none none none none")
  read -r have_ver have_base have_sha have_nb <<<"$labels"
  reason=""
  [[ $FORCE == true ]] && reason="forced"
  [[ -z $reason && $have_ver != "$upstream" ]] && reason="upstream $have_ver -> $upstream"
  [[ -z $reason && $have_base != "$base_digest" ]] && reason="base digest changed"
  [[ -z $reason && $have_sha != "$REPO_SHA" ]] && reason="repo changed"
  [[ -z $reason && ${have_nb:-none} != "$netbird" ]] && reason="netbird ${have_nb:-none} -> $netbird"
  if [[ -n $reason ]]; then
    echo "build $v: $reason" >&2
    entries+=("$(jq -cn --arg variant "$v" --arg base "$base" --arg digest "$base_digest" \
      --arg base_version "$base_version" '{variant:$variant, base_image:$base, base_digest:$digest, base_version:$base_version}')")
  else
    echo "skip $v: up to date ($upstream, $base_digest)" >&2
  fi
done

if ((${#entries[@]})); then
  matrix=$(printf '%s\n' "${entries[@]}" | jq -cs '{include: .}')
  emit matrix "$matrix"
  emit build true
else
  emit matrix '{"include":[]}'
  emit build false
fi
