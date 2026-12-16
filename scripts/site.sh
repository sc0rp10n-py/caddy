#!/usr/bin/env bash
# Add, update or remove a site without ever leaving a broken config on disk.
#
#   scripts/site.sh add <name> <file>
#   scripts/site.sh rm <name>
set -euo pipefail

# Callers are other projects' deploys: don't inherit their compose settings.
unset COMPOSE_FILE COMPOSE_PROJECT_NAME COMPOSE_PROFILES COMPOSE_ENV_FILES

die() { echo "error: $*" >&2; exit 1; }

action="${1:-}"
name="${2:-}"
file="${3:-}"

case "$action" in add | rm) ;; *) die "usage: site.sh add <name> <file> | rm <name>" ;; esac
[[ "$name" =~ ^[a-z0-9][a-z0-9.-]*$ ]] || die "NAME must be lowercase letters, digits, '.' or '-' (got '$name')"
if [[ "$action" == add ]]; then
  [[ -f "$file" ]] || die "no such file: '$file' (use an absolute path)"
  file="$(cd "$(dirname "$file")" && pwd)/$(basename "$file")"
fi

cd "$(dirname "${BASH_SOURCE[0]}")/.."
live="conf/sites/$name.caddy"
staging=""
lockdir=""
cleanup() {
  [[ -z "$staging" ]] || rm -rf "$staging"
  [[ -z "$lockdir" ]] || rmdir "$lockdir"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

# One change at a time: deploys may run in parallel.
if command -v flock >/dev/null 2>&1; then
  exec 9>.site.lock
  flock -w 120 9 || die "another site change is still running"
else
  tries=0
  until mkdir .site.lock.d 2>/dev/null; do
    tries=$((tries + 1))
    [[ $tries -lt 120 ]] || die "another site change is still running (if not: rmdir $PWD/.site.lock.d)"
    sleep 1
  done
  lockdir=.site.lock.d
fi

[[ "$action" == add || -f "$live" ]] || die "no such site: $name (see: make sites)"

# Validate the complete config with the change applied, on a copy.
staging="$(mktemp -d "$PWD/.staging.XXXXXX")"
cp -R conf "$staging/conf"
if [[ "$action" == add ]]; then
  cp "$file" "$staging/conf/sites/$name.caddy"
  chmod 644 "$staging/conf/sites/$name.caddy"
else
  rm "$staging/conf/sites/$name.caddy"
fi

if ! out="$(docker compose run --rm --no-deps -T -v "$staging/conf:/etc/caddy:ro" caddy \
  caddy validate --config /etc/caddy/Caddyfile </dev/null 2>&1)"; then
  echo "$out" >&2
  die "config is invalid, nothing was changed"
fi

# Apply, keeping the old file until the reload succeeds.
[[ ! -f "$live" ]] || cp -p "$live" "$staging/previous"
if [[ "$action" == add ]]; then
  mv "$staging/conf/sites/$name.caddy" "$live"
else
  rm "$live"
fi

if [[ -z "$(docker ps -q -f 'name=^caddy$' -f status=running)" ]]; then
  echo "warning: saved, but Caddy is not running. Start it with: make up" >&2
  exit 0
fi

if ! out="$(docker exec caddy caddy reload --config /etc/caddy/Caddyfile 2>&1)"; then
  if [[ -f "$staging/previous" ]]; then mv "$staging/previous" "$live"; else rm -f "$live"; fi
  echo "$out" >&2
  die "reload failed, previous config restored"
fi

if [[ "$action" == add ]]; then echo "Site '$name' is live"; else echo "Site '$name' removed"; fi
