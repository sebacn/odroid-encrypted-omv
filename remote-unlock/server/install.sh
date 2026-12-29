#!/bin/bash
# Install or update the unlock service on the Ubuntu server. Run as root.
#   install.sh NETWORK     NETWORK is the Docker network of your nginx container
# Works from a folder or straight from GitHub:
#   curl -fsSL <address of this file> | bash -s -- NETWORK
# Safe to repeat: your settings and devices in DIR/data are kept.
set -euo pipefail

RAW="${RAW:-https://raw.githubusercontent.com/sebacn/odroid-hc4-encrypted-omv/${REF:-main}/remote-unlock/server}"
DIR="${DIR:-/opt/hc4-unlock}"
FILES=(hc4_unlock_server.py Dockerfile compose.yml .dockerignore config.ini.example nginx-location.conf)

die() { echo "$*" >&2; exit 1; }

# Everything is in functions, so a broken download runs nothing
main() {
  [[ $EUID -eq 0 ]] || die "Run as root."
  docker compose version >/dev/null 2>&1 || die "Docker with the compose plugin is missing."
  local network="${1:-}" file src self="${BASH_SOURCE[0]:-}"
  if [[ -z $network && -f $DIR/.env ]]; then
    network=$(sed -n 's/^PROXY_NETWORK=//p' "$DIR/.env")
  fi
  if [[ -z $network ]] || ! docker network inspect "$network" >/dev/null 2>&1; then
    echo "Give the Docker network of your nginx container. These exist:" >&2
    docker network ls --format '  {{.Name}}' >&2
    exit 1
  fi

  # Get every file before changing anything
  src=$(mktemp -d)
  # shellcheck disable=SC2064  # expand now, src is local
  trap "rm -rf '$src'" EXIT
  for file in "${FILES[@]}"; do
    if [[ -f $self && -f $(dirname "$self")/compose.yml ]]; then
      cp "$(dirname "$self")/$file" "$src/$file"
    else
      curl -fsSL "$RAW/$file" -o "$src/$file" || die "Cannot download $RAW/$file"
    fi
  done

  mkdir -p "$DIR/data"
  for file in "${FILES[@]}"; do install -m 644 "$src/$file" "$DIR/$file"; done
  echo "PROXY_NETWORK=$network" > "$DIR/.env"
  [[ -e $DIR/data/config.ini ]] || install -m 600 "$src/config.ini.example" "$DIR/data/config.ini"
  chmod 700 "$DIR/data"
  chown -R 10001:10001 "$DIR/data"    # the user inside the container

  cd "$DIR"
  if grep -qE '^(telegram|viber)_token *= *[^ ]' data/config.ini; then
    docker compose up -d --build < /dev/null
    echo "Running. Log: cd $DIR && docker compose logs"
  else
    echo
    echo "Installed in $DIR. Next:"
    echo "  1. Add your bot token:  nano $DIR/data/config.ini"
    echo "  2. Start it:            cd $DIR && docker compose up -d --build"
    echo "  3. Add $DIR/nginx-location.conf to your HTTPS site and reload nginx"
  fi
}

main "$@"
