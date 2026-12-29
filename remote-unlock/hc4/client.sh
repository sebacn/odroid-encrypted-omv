#!/bin/sh
# Runs in the HC4's initramfs: asks the server for the second half of the disk key.
# SSH and the console keep working at the same time.
CONF="${CONF:-/etc/hc4-unlock}"
CA="${CA:-$CONF/ca.crt}"
RUN="${RUN:-/run}"
KMSG="${KMSG:-/dev/kmsg}"
POLL="${POLL:-3}"
RETRY="${RETRY:-20}"
SYSRQ="${SYSRQ:-/proc/sysrq-trigger}"
MAPPER="${MAPPER:-/dev/mapper}"
CRYPTTAB="${CRYPTTAB:-/cryptroot/crypttab}"
umask 077

log() { echo "hc4-unlock: $*" > "$KMSG"; }

# shellcheck source=/dev/null
. "$CONF/config" || exit 1   # URL TOKEN KEY_PART
echo $$ > "$RUN/hc4-unlock.pid"
out="$RUN/hc4-unlock.out"
trap 'rm -f "$out"' EXIT

# HTTP status in $code. The token goes in on stdin, so ps does not show it.
api() {
  code=$(printf 'header = "Authorization: Bearer %s"\n' "$TOKEN" |
    curl -sS -K - --proto =https --cacert "$CA" --connect-timeout 15 --max-time 45 \
      -o "$out" -w '%{http_code}' "$@" 2>/dev/null)
  err=$?
  [ $err -eq 0 ] || code=000
  return $err
}

# A wrong clock makes every certificate look invalid. Take the time from the server
# without checking its certificate, then do the real request with full checks.
# Never go back before the day this initramfs was built.
fix_clock() {
  now=$(curl -sSk --proto =https --max-time 20 "$URL/time" 2>/dev/null | head -c 12)
  case "$now" in ''|*[!0-9]*) return ;; esac
  [ "$now" -gt "$(cat "$CONF/built")" ] || return
  date -s "@$now" > /dev/null 2>&1 && log "clock set from the server"
}

# Nothing is mounted yet, so an immediate power-off is safe. If someone has just
# unlocked the disk over SSH or on the console, leave the board running.
power_off() {
  while read -r name _; do
    if [ -n "$name" ] && [ -e "$MAPPER/$name" ]; then
      log "the disk is already unlocked: not powering off"
      return
    fi
  done < "$CRYPTTAB"
  log "denied or no answer, powering off"
  poweroff -f
  sleep 5
  echo o > "$SYSRQ"          # if poweroff did not work
}

while ! [ -s "${RESOLV:-/etc/resolv.conf}" ]; do sleep 1; done

while :; do
  api -X POST --data '' "$URL/request"
  if [ "$err" -eq 60 ]; then
    fix_clock
    api -X POST --data '' "$URL/request"
  fi
  if [ "$code" != 200 ]; then
    log "request failed (HTTP $code, curl $err), trying again"
    sleep "$RETRY"
    continue
  fi
  id=$(cat "$out")
  case "$id" in ''|*[!0-9a-f]*) sleep "$RETRY"; continue ;; esac
  log "waiting for approval"

  while :; do
    sleep "$POLL"
    api "$URL/request/$id"
    case "$code" in
      202|000|429|5??) ;;     # pending, or a passing network problem
      200)
        part=$(cat "$out")
        rm -f "$out"
        case "$part" in ''|*[!0-9a-f]*) break ;; esac
        log "approved, unlocking"
        if printf '%s%s' "$KEY_PART" "$part" | cryptroot-unlock > /dev/null 2>&1; then
          log "unlocked"
        else
          log "unlocking failed, use SSH or the console"
        fi
        exit ;;
      403)                    # a proxy such as Cloudflare can also answer 403
        case "$(cat "$out")" in
          denied) log "denied, use SSH or the console"; exit ;;
          poweroff) power_off; exit ;;
        esac ;;
      *) break ;;             # expired, or the server restarted: ask again
    esac
  done
  sleep "$RETRY"
done
