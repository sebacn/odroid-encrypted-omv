#!/bin/sh
# Runs in the HC4's initramfs: asks the server for the second half of the disk key.
# SSH and the console keep working at the same time.
CONF="${CONF:-/etc/hc4-unlock}"
CA="${CA:-$CONF/ca.crt}"
RUN="${RUN:-/run}"
KMSG="${KMSG:-/dev/kmsg}"
POLL="${POLL:-3}"
RETRY="${RETRY:-20}"
RESOLV="${RESOLV:-/etc/resolv.conf}"
SYSRQ="${SYSRQ:-/proc/sysrq-trigger}"
MAPPER="${MAPPER:-/dev/mapper}"
CRYPTTAB="${CRYPTTAB:-/cryptroot/crypttab}"
umask 077

log() { echo "hc4-unlock: $*" > "$KMSG"; }

CF_ID='' CF_SECRET=''
# shellcheck source=/dev/null
. "$CONF/config" || exit 1   # URL TOKEN KEY_PART, optional: CF_ID CF_SECRET
out="$RUN/hc4-unlock.out"

# Logins for the server and, if used, for Cloudflare Access
headers() {
  printf 'header = "Authorization: Bearer %s"\n' "$TOKEN"
  [ -z "$CF_ID" ] || printf 'header = "CF-Access-Client-%s: %s"\n' Id "$CF_ID" Secret "$CF_SECRET"
}

# HTTP status in $code. The logins go in on stdin, so ps does not show them.
api() {
  code=$(headers |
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
  now=$(curl -sSk --proto =https --max-time 8 "$URL/time" 2>/dev/null | head -c 12)
  case "$now" in ''|*[!0-9]*) return ;; esac
  [ "$now" -gt "$(cat "$CONF/built")" ] || return
  date -s "@$now" > /dev/null 2>&1 && log "clock set from the server"
}

# Ask the server to send a message. Short time limits: this can delay the boot.
report() {
  api --max-time 8 -X POST --data "$1" "$URL/event"
  [ "$err" -ne 60 ] || fix_clock
  [ "$code" = 200 ] || api --max-time 8 -X POST --data "$1" "$URL/event"
  [ "$code" = 200 ] || log "message '$1' not sent (HTTP $code, curl $err)"
}

unlocked() {
  while read -r name _; do
    [ -z "$name" ] || ! [ -e "$MAPPER/$name" ] || return 0
  done < "$CRYPTTAB"
  return 1
}

# Nothing is mounted yet, so an immediate power-off is safe. If someone has just
# unlocked the disk over SSH or on the console, leave the board running.
power_off() {
  unlocked || report "$1"
  if unlocked; then
    log "the disk is already unlocked: not powering off"
    return
  fi
  log "$1"
  poweroff -f
  sleep 5
  echo o > "$SYSRQ"          # if poweroff did not work
}

if [ "$1" = check ]; then
  # Ask for a request that cannot exist. The server answers 'gone' only to a known HC4.
  api --max-time 20 "$URL/request/0000000000000000"
  answer=$(head -c 20 "$out" 2>/dev/null)
  rm -f "$out"
  [ "$code $answer" != "404 gone" ] || exit 0
  echo "HTTP $code, curl $err" >&2
  exit 1
fi

if [ "$1" = event ]; then
  # Without a network there is nobody to tell, so do not delay the boot
  if [ -s "$RESOLV" ]; then report "$2"; fi
  rm -f "$out"
  exit 0
fi

echo $$ > "$RUN/hc4-unlock.pid"
trap 'rm -f "$out" "$RUN/hc4-unlock.pid"' EXIT
while ! [ -s "$RESOLV" ]; do sleep 1; done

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
        : > "$RUN/hc4-unlock.approved"
        if printf '%s%s' "$KEY_PART" "$part" | cryptroot-unlock > /dev/null 2>&1; then
          log "unlocked"
        else
          rm -f "$RUN/hc4-unlock.approved"
          log "unlocking failed, use SSH or the console"
          report failed
        fi
        exit ;;
      403)                    # a proxy such as Cloudflare can also answer 403
        case "$(cat "$out")" in
          denied) log "denied, use SSH or the console"; exit ;;
          poweroff-denied|poweroff-timeout) power_off "$(cat "$out")"; exit ;;
        esac ;;
      *) break ;;             # expired, or the server restarted: ask again
    esac
  done
  sleep "$RETRY"
done
