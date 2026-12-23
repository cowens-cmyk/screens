#!/bin/zsh
# A stop-and-go scroll through a whole plan, as an operator looks for a
# slide: flicks of about a screen with short pauses between, down the page
# and back up. The pauses let the page start making rows and let the
# selection move from item to item, which longscroll.sh's one long wheel
# run does not show. Otherwise as longscroll.sh (same staging, library and
# analysis). MXU_PERF_FLICKS flicks each way (default 24), MXU_PERF_REST
# seconds from one flick to the next (default 0.75, the flick being 0.35),
# MXU_PERF_BOOTH=1 lays the window out as the booth's: both side panels
# pinned open and four slides in a row. MXU_PERF_STILL seconds of the still
# page first (default 15). For a quick look at an idea, about a minute:
# MXU_PERF_FLICKS=10 MXU_PERF_STILL=2.
#   scripts/perf/flickscroll.sh <label> [round]
set -u
zmodload zsh/mathfunc
LABEL=$1
ROUND=${2:-1}
HERE=${0:A:h}
WORK=${MXU_PERF_DIR:-$HOME/Library/Caches/mxu-slides-perf}
APP=$WORK/Stage/$LABEL.app
BIN="$APP/Contents/MacOS/Screens"
DOMAIN=com.example.mxuslides.perf
OUT=$WORK/runs/flick-$LABEL-r$ROUND-$(date +%H%M%S)
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
[[ -x $BIN ]] || { print -r -- "no staged build at $APP" >&2; exit 2 }
LIB=$(ls -d $WORK/library-*${MXU_PERF_BIG:+-big}/home 2>/dev/null | grep -v -- "${MXU_PERF_BIG:+NOTHING}${MXU_PERF_BIG:--big/}" | head -1)
[[ -n $LIB ]] || { print -r -- "no perf library yet" >&2; exit 2 }
mkdir -p $OUT
caffeinate -dimsu -t 150 &
HOME_DIR=$WORK/homes/vol
rm -rf $HOME_DIR && cp -cR $LIB $HOME_DIR
rm -rf "$HOME_DIR/Library/Application Support/Screens/Diagnostics"
defaults delete $DOMAIN >/dev/null 2>&1
if [[ -n ${MXU_PERF_BOOTH:-} ]]; then
  defaults write $DOMAIN slideGrid.slidesAcross -int 4
  defaults write $DOMAIN shell.plans.pinned -bool YES
  defaults write $DOMAIN shell.screens.pinned -bool YES
  defaults write $DOMAIN shell.sidebarVisible -bool YES
fi
CFFIXED_USER_HOME=$HOME_DIR MXU_SKIP_KEYCHAIN=1 MXU_PERF_SCENARIO=present \
  sandbox-exec -f $HERE/nonet.sb $BIN > $OUT/app.log 2>&1 &
PID=$!
CRUMBS="$HOME_DIR/Library/Application Support/Screens/Diagnostics"
setopt nonomatch
for _ in {1..1200}; do
  grep -qE 'perf\.scenario\.(ready|failed)' "$CRUMBS"/breadcrumbs-*.log 2>/dev/null && break
  sleep 0.1
done
grep -hE 'perf\.scenario\.(ready|failed)' "$CRUMBS"/breadcrumbs-*.log 2>/dev/null | tail -1
sleep 6

mark() { notifyutil -p com.example.mxuslides.perf.mark; sleep 0.2; print -r -- "$(python3 -c 'import time; print(f"{time.time():.3f}")') $1" >> $OUT/phases.txt }
input() { print -r -- "$1" > "$HOME_DIR/perf-input.txt"; notifyutil -p com.example.mxuslides.perf.input }

# Just long enough for the phases below: a short run ends sooner.
LIMIT=$(( int(ceil(${MXU_PERF_STILL:-15} + 2 * ${MXU_PERF_FLICKS:-24} * (${MXU_PERF_REST:-0.75} + 0.13) + 14)) ))
xcrun xctrace record --template 'Time Profiler' --attach $PID --time-limit ${LIMIT%.*}s \
  --output $OUT/t.trace > $OUT/xctrace.log 2>&1 &
TRACER=$!
sleep 4
mark start
mark still; sleep ${MXU_PERF_STILL:-15}
FLICKS=${MXU_PERF_FLICKS:-24}
flicks() { for _ in {1..$FLICKS}; do input "scroll $1 20"; sleep ${MXU_PERF_REST:-0.75}; done }
mark down; flicks -60
mark turn; sleep 2
mark up; flicks 60
mark rest; sleep 3
mark end
wait $TRACER
cp "$CRUMBS"/breadcrumbs-*.log $OUT/ 2>/dev/null
kill -TERM $PID 2>/dev/null; sleep 2; kill -KILL $PID 2>/dev/null
defaults delete $DOMAIN >/dev/null 2>&1
python3 -I $HERE/volunteer-analyze.py $OUT
grep -h "perf.mark" $OUT/breadcrumbs-*.log | sed -E 's/^.{20}//' | cut -c1-200
print -r -- "==> $OUT"
