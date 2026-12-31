#!/bin/sh
# Screenshot every screen of the DEBUG app in day and night on one simulator, headless.
# Usage: scripts/screenshots.sh <device-udid> <out-dir> [app-path] [prefix]
set -eu
# ONLY="scan name demo-map": take just these tags (day, night and large text), e.g. after a small fix.
ONLY=${ONLY:-}
want() { [ -z "$ONLY" ] && return 0; for o in $ONLY; do [ "$o" = "$1" ] && return 0; done; return 1; }
D=$1; OUT=$2; APP=${3:-build/dd/Build/Products/Debug-iphonesimulator/EFMesh.app}; PREFIX=${4:-phone}
BID=com.efmesh.app
mkdir -p "$OUT"
xcrun simctl boot "$D" 2>/dev/null || true
xcrun simctl bootstatus "$D" -b >/dev/null
xcrun simctl status_bar "$D" override --time 9:41 --batteryState charged --batteryLevel 100 --cellularMode notSupported --wifiBars 3 >/dev/null 2>&1 || true
xcrun simctl install "$D" "$APP"
xcrun simctl privacy "$D" grant all "$BID" >/dev/null 2>&1 || true
# One throwaway launch first: the first start after an install is slow (map style, fonts) and its shot can miss
# the squad dots and the meet pin (SHOTS-IOS-REVIEW bug 10).
SIMCTL_CHILD_EFM_SCREEN=map SIMCTL_CHILD_EFM_DEMO=ready xcrun simctl launch "$D" "$BID" >/dev/null 2>&1 || true
sleep 15; xcrun simctl terminate "$D" "$BID" >/dev/null 2>&1 || true

# screen:demo:wait[:tag]  (demo: - none, fresh, ready = a set-up radio, tryout = "Try without a radio")
SHOTS="welcome:-:3 permissions:-:3 scan:-:3 confirm:-:3 scanempty:-:3 connecting:fresh:3 efcheck:fresh:5 changes:fresh:5 changesname:fresh:5
squad:-:3 squadstart:-:3 squadjoin:-:3 name:fresh:4 invite:ready:6 map:ready:12 chats:ready:7 chat:ready:8
layers:ready:12 squadtab:ready:7 whocansee:ready:7 whocansee:-:3:whocansee-noradio help:ready:6 why:ready:6 advanced:ready:6 licence:-:3 radio:ready:6 place:-:4
friend:ready:6 search:-:4 nearestnofix:-:3 nearestdenied:-:3 sayhi:ready:9 efcheck:ready:6:efcheck-ready map:tryout:12:demo-map chat:tryout:10:demo-chat
meetask:ready:9 meetcard:ready:10 you:ready:9 meetchat:ready:9 notdelivered:ready:12 notifyask:ready:7 notifyaskforgood:ready:7
advanced-wifi:ready:7 whyfailed:ready:12 bcaststates:ready:17 whyfocus:ready:12 whyfine:ready:12
whocansee-off:ready:12 advanced-sharing:ready:6 advanced-off:ready:12 maplost:ready:12 busy:ready:12 busyplace:ready:12"

for theme in day night; do
  if [ $theme = night ]; then xcrun simctl ui "$D" appearance dark; else xcrun simctl ui "$D" appearance light; fi
  for s in $SHOTS; do
    name=${s%%:*}; rest=${s#*:}; demo=${rest%%:*}; rest=${rest#*:}; wait=${rest%%:*}; tag=${rest#*:}
    [ "$tag" = "$rest" ] && tag=$name
    want "$tag" || continue
    xcrun simctl terminate "$D" "$BID" >/dev/null 2>&1 || true
    if [ "$demo" = "-" ]; then
      SIMCTL_CHILD_EFM_SCREEN=$name SIMCTL_CHILD_EFM_THEME=$theme xcrun simctl launch "$D" "$BID" >/dev/null
    else
      SIMCTL_CHILD_EFM_SCREEN=$name SIMCTL_CHILD_EFM_THEME=$theme SIMCTL_CHILD_EFM_DEMO=$demo xcrun simctl launch "$D" "$BID" >/dev/null
    fi
    sleep "$wait"
    xcrun simctl io "$D" screenshot --type=png "$OUT/$PREFIX-$theme-$tag.png" >/dev/null 2>&1
  done
done
xcrun simctl terminate "$D" "$BID" >/dev/null 2>&1 || true

# Large text (Dynamic Type accessibility size), day only.
xcrun simctl ui "$D" appearance light
for s in welcome:-:3 permissions:-:3 scan:-:3 efcheck:fresh:5 changes:fresh:5 changesname:fresh:5 name:fresh:4 map:ready:12 layers:ready:12 chat:ready:8 squadtab:ready:7 whocansee:ready:7 invite:ready:6 map:tryout:12 meetask:ready:9 meetcard:ready:10 you:ready:9 meetchat:ready:9 notdelivered:ready:12; do
  name=${s%%:*}; rest=${s#*:}; demo=${rest%%:*}; wait=${rest#*:}
  btag=$name; [ "$demo" = tryout ] && btag=demo-$name
  want "$btag" || continue
  xcrun simctl terminate "$D" "$BID" >/dev/null 2>&1 || true
  if [ "$demo" = "-" ]; then
    SIMCTL_CHILD_EFM_SCREEN=$name SIMCTL_CHILD_EFM_THEME=day SIMCTL_CHILD_EFM_TEXT=large xcrun simctl launch "$D" "$BID" >/dev/null
  else
    SIMCTL_CHILD_EFM_SCREEN=$name SIMCTL_CHILD_EFM_THEME=day SIMCTL_CHILD_EFM_TEXT=large SIMCTL_CHILD_EFM_DEMO=$demo xcrun simctl launch "$D" "$BID" >/dev/null
  fi
  sleep "$wait"
  tag=$name; [ "$demo" = tryout ] && tag=demo-$name
  xcrun simctl io "$D" screenshot --type=png "$OUT/$PREFIX-bigtext-$tag.png" >/dev/null 2>&1
done
xcrun simctl terminate "$D" "$BID" >/dev/null 2>&1 || true
