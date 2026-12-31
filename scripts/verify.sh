#!/bin/bash
# Runs every check of the project and ends with one line per check.
#
#   scripts/verify.sh          domain, backend, texts, design rules, acceptance cases, app build and its tests (about 3 minutes)
#   scripts/verify.sh --ui     the same plus all UI tests (about 25 minutes)
#
# DESTINATION='platform=iOS Simulator,name=iPhone 17' picks another simulator. WORKERS=3 runs the UI tests on three copies
# of it at once, each needs about 3 GB of memory. Logs go to build/verify.
set -uo pipefail
cd "$(dirname "$0")/.."
logs=build/verify; mkdir -p "$logs"; failed=0; results=()

report() { # name, exit code, seconds, detail
  if [ "$2" = 0 ]; then state=passed; else state=FAILED; failed=1; fi
  results+=("$(printf '%-16s %-7s %4ss  %s' "$1" "$state" "$3" "$4")")
}

check() { # name, command that prints one line of detail
  local name=$1 start=$SECONDS detail; shift
  detail=$("$@" 2>>"$logs/$name.log"); local code=$?
  echo "$code $((SECONDS - start)) $detail" > "$logs/$name.result"
}

package() {
  swift test --package-path Packages/TrackerKit > "$logs/package.log" 2>&1; local code=$?
  awk '/Test run with [0-9]+ tests/ { for (i = 1; i <= NF; i++) if ($i == "with") sum += $(i + 1) } END { print sum + 0 " tests" }' "$logs/package.log"
  return $code
}
backend() {
  (cd backend && { [ -d node_modules ] || npm ci; } && npm run typecheck && npm test) > "$logs/backend.log" 2>&1; local code=$?
  sed -nE 's/^. pass ([0-9]+)$/\1 tests/p' "$logs/backend.log" | tail -1
  return $code
}
strings() { python3 scripts/strings.py check | tee "$logs/strings.log" | tail -1; return "${PIPESTATUS[0]}"; }
design() { python3 scripts/design-check.py | tee "$logs/design.log" | tail -1; return "${PIPESTATUS[0]}"; }
acceptance() { python3 scripts/acceptance.py check | tee "$logs/acceptance.log" | tail -1; return "${PIPESTATUS[0]}"; }

simulator() {
  xcrun simctl list devices available --json | python3 -c '
import json, sys
runtimes = json.load(sys.stdin)["devices"]
phones = [d["udid"] for r in sorted(runtimes, reverse=True) if "iOS" in r for d in runtimes[r] if d["name"].startswith("iPhone")]
print("platform=iOS Simulator,id=" + phones[0] if phones else "")'
}
DESTINATION=${DESTINATION:-$(simulator)}
phone() { # name and iOS version of the simulator in use
  xcrun simctl list devices available --json | DESTINATION=$DESTINATION python3 -c '
import json, os, sys
wanted = os.environ["DESTINATION"]
for runtime, phones in json.load(sys.stdin)["devices"].items():
    for phone in phones:
        if phone["udid"] in wanted or wanted.endswith("name=" + phone["name"]):
            print(phone["name"] + ", iOS " + runtime.rsplit("iOS-", 1)[-1].replace("-", ".")); sys.exit()
print(wanted)'
}
xcode() { xcodebuild -project Tracker.xcodeproj -scheme Tracker -destination "$DESTINATION" -derivedDataPath build/DerivedData "$@"; }

app() {
  [ -n "$DESTINATION" ] || { echo "no iPhone simulator is installed"; return 1; }
  xcode build-for-testing > "$logs/app.log" 2>&1; local code=$?
  if [ $code = 0 ]; then phone; else grep -E "error:" "$logs/app.log" | sort -u | head -3; fi
  return $code
}
apptests() {
  xcode -parallel-testing-enabled NO -only-testing:TrackerTests test-without-building > "$logs/apptests.log" 2>&1; local code=$?
  echo "$(sed -nE 's/.*Test run with ([0-9]+) tests.*/\1/p' "$logs/apptests.log" | tail -1) tests"
  return $code
}
ui() {
  # The cloud tests talk to the real backend on this Mac. It answers with sample data and calls nobody.
  local code_word; code_word="test-$(openssl rand -hex 12)"
  (cd backend && PAIRING_CODE=$code_word SESSION_SECRET=$(openssl rand -hex 24) AI_PROVIDER=mock OPEN_FOOD_FACTS=off PORT=8787 \
    exec node --permission --allow-fs-read=. src/main.ts) > "$logs/server.log" 2>&1 &
  local server=$!
  local copies=(-parallel-testing-enabled NO)
  [ "${WORKERS:-1}" -gt 1 ] && copies=(-parallel-testing-enabled YES -parallel-testing-worker-count "$WORKERS")
  TEST_RUNNER_FOOD_SERVER_CODE=$code_word xcode "${copies[@]}" -only-testing:TrackerUITests \
    test-without-building > "$logs/ui.log" 2>&1; local code=$?
  kill $server 2>/dev/null
  echo "$(grep -cE "Test [Cc]ase.*passed" "$logs/ui.log") passed, $(grep -cE "Test [Cc]ase.*failed" "$logs/ui.log") failed"
  return $code
}

rm -f "$logs"/*.result "$logs"/*.log
checks=(package backend strings design acceptance)
for name in "${checks[@]}"; do check "$name" "$name" & done
wait
for name in app apptests; do check "$name" "$name"; checks+=("$name"); done
if [ "${1:-}" = --ui ]; then check ui ui; checks+=(ui); fi

for name in "${checks[@]}"; do
  read -r code seconds detail < "$logs/$name.result"
  report "$name" "$code" "$seconds" "$detail"
done
echo "macOS $(sw_vers -productVersion), $(xcodebuild -version | tr '\n' ' ')iOS SDK $(xcrun --sdk iphonesimulator --show-sdk-version)"
printf '%s\n' "${results[@]}"
exit $failed
