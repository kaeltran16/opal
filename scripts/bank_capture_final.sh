#!/bin/sh
#
# Final command for bank capture: builds the seeded web app, serves it, drives
# Today's bank card, the Bank capture screen, Add anyway, You, Data and
# privacy and the bank account name field with playwright-cli, saves a PNG per step and writes
# ARC_FINAL_OUT/shots.json. The Swift capture action is a skip step: it needs a
# Mac and an iPhone.
#
# Exit: 0 every web step passed, 1 a step failed, 3 a tool is missing.

set -u

ARC_FINAL_OUT="${ARC_FINAL_OUT:-build/scenario}"
mkdir -p "$ARC_FINAL_OUT"
OUT=$(cd "$ARC_FINAL_OUT" && pwd)
PORT="${BANK_FINAL_PORT:-8765}"
SESSION=bank-final
# polls of a second each before a step gives up on its screen.
WAIT_TRIES=30

command -v flutter >/dev/null 2>&1 || { echo 'could not verify: flutter is not installed'; exit 3; }
command -v playwright-cli >/dev/null 2>&1 || { echo 'could not verify: playwright-cli is not installed'; exit 3; }
PYTHON=$(command -v python3 || command -v python) || { echo 'could not verify: python is needed to serve the web build'; exit 3; }

flutter build web --dart-define=SEED_DATA=true || { echo 'flutter build web failed'; exit 1; }

"$PYTHON" -m http.server "$PORT" --bind 127.0.0.1 --directory build/web >/dev/null 2>&1 &
SERVER=$!
pw() { playwright-cli -s="$SESSION" "$@"; }
cleanup() { pw close >/dev/null 2>&1; kill "$SERVER" 2>/dev/null; }
trap cleanup EXIT

STEPS=''
FAILED=0
record() { # name state file detail
  entry=$(printf '{ "step": "%s", "state": "%s"' "$1" "$2")
  [ -n "$3" ] && entry="$entry, \"file\": \"$3\""
  [ -n "$4" ] && entry="$entry, \"detail\": \"$4\""
  STEPS="${STEPS:+$STEPS,
}      $entry }"
}

# every label, text and field value the Flutter semantics tree shows, one string.
SEMANTICS_TEXT='() => [...document.querySelectorAll("flt-semantics, [aria-label], input, textarea")].map(e => (e.getAttribute("aria-label") || "") + " " + (e.value || e.textContent)).join(" | ")'

has() { pw eval "$SEMANTICS_TEXT" --raw 2>/dev/null | grep -qF -- "$1"; }

# waits until every argument shows; a leading ! waits until it is gone.
wait_for() {
  i=0
  while [ "$i" -lt "$WAIT_TRIES" ]; do
    ok=1
    for want in "$@"; do
      case "$want" in
        !*) has "${want#!}" && ok=0 ;;
        *) has "$want" || ok=0 ;;
      esac
    done
    [ "$ok" = 1 ] && return 0
    i=$((i + 1))
    sleep 1
  done
  return 1
}

tap() {
  pw run-code "async page => { await page.getByRole('button', { exact: true, name: $(printf '%s' "$1" | "$PYTHON" -c 'import json,sys; print(json.dumps(sys.stdin.read()))') }).first().click(); }" >/dev/null
}

# name, then what must and must not show.
step() {
  name=$1
  shift
  file=$(printf '%s' "$name" | tr ' :' '--' | tr -s '-').png
  if wait_for "$@"; then
    pw screenshot --filename="$OUT/$file" >/dev/null
    record "$name" pass "$file" ''
  else
    pw screenshot --filename="$OUT/$file" >/dev/null
    record "$name" fail "$file" "expected: $*"
    FAILED=1
    echo "step failed: $name (expected: $*)"
  fi
}

i=0
until "$PYTHON" -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:$PORT/')" 2>/dev/null; do
  i=$((i + 1))
  [ "$i" -gt "$WAIT_TRIES" ] && { echo "the web server did not start on port $PORT"; exit 1; }
  sleep 1
done

pw open "http://127.0.0.1:$PORT/" >/dev/null || { echo 'playwright-cli could not open the browser'; exit 1; }
# tall enough that each screen shows whole, so a screenshot holds every check.
pw resize 430 2200 >/dev/null
pw localstorage-set flutter.settings.onboardingComplete true >/dev/null
pw reload >/dev/null
# Flutter web builds its semantics tree only once asked to.
enable_semantics() {
  pw eval '() => { const p = document.querySelector("flt-semantics-placeholder"); if (p) p.click(); return !!p; }' >/dev/null 2>&1
}
j=0
until has 'Your day'; do
  enable_semantics
  j=$((j + 1))
  [ "$j" -gt "$WAIT_TRIES" ] && break
  sleep 1
done

step 'today: bank card' 'Pal skipped 2 bank alerts'

tap 'Pal skipped 2 bank alerts'
step 'bank capture: skipped list' 'Looks like a pending payment' 'Looks like an OTP' \
  'Last capture' 'Capture every alert' 'Run Immediately'

tap 'Add anyway: Saigon Bakery'
step 'bank capture: add anyway editor' 'New entry' 'Saigon Bakery' '8.40'

tap 'Add'
step 'bank capture: added' 'Verification code' 'Looks like an OTP' '!Saigon Bakery' '!New entry'

step 'bank capture: back tap steps' 'Catch one it missed' 'Back Tap' 'share sheet' 'clipboard' \
  '!Add the shortcut'

# back first, so the You tab opens on its root later.
tap 'Back to You'
tap 'Today'
step 'today: card gone after review' 'Your day' '!Pal skipped'

tap 'You'
step 'you: bank capture row' 'Bank capture' 'Data and privacy' '!Email sync'

tap 'Data and privacy'
step 'privacy: bank capture line' 'Bank capture is opt-in' 'redacted on your phone' '!Email sync'

# loads the app afresh, so what the field shows on the second visit was saved.
# Flutter web fills a text field's input only once it has focus.
open_name_field() {
  pw goto "http://127.0.0.1:$PORT/" >/dev/null
  pw reload >/dev/null
  k=0
  until has 'Your day'; do
    enable_semantics
    k=$((k + 1))
    [ "$k" -gt "$WAIT_TRIES" ] && break
    sleep 1
  done
  tap 'You'
  wait_for 'Data and privacy'
  pw run-code "async page => { await page.getByRole('button', { name: /^Bank capture/ }).first().click(); }" >/dev/null
  wait_for 'Name on your bank account'
  pw run-code "async page => { await page.getByRole('textbox').first().click(); }" >/dev/null
}
open_name_field
pw run-code "async page => { await page.getByRole('textbox').first().pressSequentially('NGUYEN VAN A', { delay: 50 }); }" >/dev/null
wait_for 'NGUYEN VAN A'
open_name_field
step 'bank capture: bank account name' 'Name on your bank account' 'NGUYEN VAN A'

record 'bank capture: Capture bank notification action' skip '' 'needs a Mac and iPhone: initiative chunk 6'

cat > "$OUT/shots.json" <<EOF
[
  {
    "name": "Bank capture",
    "steps": [
$STEPS
    ]
  }
]
EOF

if [ "$FAILED" = 1 ]; then
  echo 'bank capture final: a step failed'
  exit 1
fi
echo 'bank capture final: every web step passed; the Swift capture action is skipped (needs a Mac and iPhone: initiative chunk 6)'
