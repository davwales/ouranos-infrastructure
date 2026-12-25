# shellcheck shell=bash
# Shared helpers for the ouranos-* commands. Sourced, not run.

REPO=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)
# shellcheck disable=SC2034  # used by the commands that source this file
QUADLET_DEST=/etc/containers/systemd/ouranos
# shellcheck disable=SC2034
MARKER=.managed-by-ouranos-infrastructure

die() { echo "error: $*" >&2; exit 1; }

# Re-run the calling command under sudo unless already root: as_root "$@"
as_root() {
  [ "$(id -u)" -eq 0 ] || exec sudo "$(readlink -f "$0")" "$@"
}

quadlet_bin() {
  local q
  for q in /usr/libexec/podman/quadlet /usr/lib/podman/quadlet; do
    [ -x "$q" ] && { echo "$q"; return; }
  done
  die "quadlet not found; is podman installed?"
}

# Copy quadlets/ into $1 with @REPO@ replaced by $2 (default: this checkout).
render() {
  local out=$1 repo=${2:-$REPO} f
  mkdir -p "$out"
  for f in "$REPO"/quadlets/*; do
    sed "s#@REPO@#$repo#g" "$f" > "$out/$(basename "$f")"
  done
  ! grep -l '@REPO@' "$out"/* 2>/dev/null || die "unrendered @REPO@ left in $out"
}

# Variables the units expand with ${VAR}.
required_vars() {
  grep -ohE '\$\{[A-Z_]+\}' "$REPO"/quadlets/* | sed 's/[^A-Z_]//g' | sort -u
}

# Fail unless every required variable is set and non-empty in env file $1.
check_env() {
  local file=$1 missing
  [ -f "$file" ] || die "$file not found; copy sample.env to .env and fill it in"
  # shellcheck source=/dev/null
  missing=$(set -a; . "$file"; set +a
    for v in $(required_vars); do [ -n "${!v:-}" ] || echo "$v"; done
    if [ -n "${GITHUB_RUNNER_REPOS:-}" ]; then
      for v in GITHUB_RUNNER_OWNER GITHUB_RUNNER_TOKEN; do [ -n "${!v:-}" ] || echo "$v"; done
    fi)
  [ -z "$missing" ] || die "$file is missing: ${missing//$'\n'/ }"
}

# Repositories that get a self-hosted runner: GITHUB_RUNNER_REPOS in .env.
# Kept out of this public repo, since they are private.
runner_repos() {
  # shellcheck source=/dev/null
  (set -a; . "$REPO/.env"; echo "${GITHUB_RUNNER_REPOS:-}")
}

# Add a github-runner@<repo> instance for each repository to the units rendered
# into $1.
add_runners() {
  local out=$1 repo; shift
  for repo in "$@"; do
    [[ $repo =~ ^[A-Za-z0-9._-]+$ ]] || die "GITHUB_RUNNER_REPOS: '$repo' is not a repository name"
    ln -s github-runner@.container "$out/github-runner@$repo.container"
  done
}

# Those of them whose jobs may build images: GITHUB_RUNNER_BUILD_REPOS.
build_repos() {
  # shellcheck source=/dev/null
  (set -a; . "$REPO/.env"; echo "${GITHUB_RUNNER_BUILD_REPOS:-}")
}

# Give the runners of these repositories, already in $1, access to BuildKit.
allow_builds() {
  local out=$1 repo; shift
  for repo in "$@"; do
    [ -e "$out/github-runner@$repo.container" ] ||
      die "GITHUB_RUNNER_BUILD_REPOS: '$repo' is not in GITHUB_RUNNER_REPOS"
    install -D -m 644 "$REPO/config/github-runner/buildkit.conf" \
      "$out/github-runner@$repo.container.d/buildkit.conf"
  done
}

# Every image the units pull. Images made by a .build unit are left out.
images() {
  grep -h '^Image=' "$REPO"/quadlets/*.container | cut -d= -f2 | grep -v '\.build$' | sort -u
}

# Service names, one per .container file (postgres, pantheon-gateway, ...), and
# for a template one per installed instance (github-runner@my-repo).
services() {
  local f s
  for f in "$REPO"/quadlets/*.container; do
    s=$(basename "$f" .container)
    case $s in
      *@) instances "$s" ;;
      *) echo "$s" ;;
    esac
  done
}

# Installed instances of template $1 (github-runner@).
instances() {
  local f
  for f in "$QUADLET_DEST/$1"?*.container; do
    if [ -e "$f" ]; then basename "$f" .container; fi
  done
}

# Map service names to unit names, rejecting unknown ones. No arguments means
# the whole stack (ouranos.target).
units() {
  local s
  [ $# -gt 0 ] || { echo ouranos.target; return; }
  for s in "$@"; do
    s=${s%.service}
    services | grep -x "$s" >/dev/null || die "unknown service '$s' (one of: $(services | paste -sd' '))"
    echo "$s.service"
  done
}
