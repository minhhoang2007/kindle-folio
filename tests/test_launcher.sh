#!/bin/sh
# Runs the launcher against a pretend Kindle in a temporary folder.
# Usage: test_launcher.sh [direct|needs_gui|no_cable|eject_race|exit]
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
[ $# -gt 0 ] || { bad=0; for c in direct needs_gui no_cable eject_race exit; do sh "$0" "$c" || bad=1; done; exit $bad; }
CASE="$1"
R="$(mktemp -d)"; export R CASE SIMPLEHOME_ROOT="$R"
mkdir -p "$R/bin" "$R/tmp" "$R/proc" "$R/sys/class/udc/x" "$R/sys/devices/platform/x.usb/gadget/lun0" \
    "$R/mnt/us/koreader/plugins/simplehome.koplugin/boot"
echo running >"$R/gui"; echo stopped >"$R/volumd"; : >"$R/events"
echo "loop /mnt/base-us vfat" >"$R/proc/mounts"
: >"$R/sys/devices/platform/x.usb/gadget/lun0/file"
if [ "$CASE" = no_cable ]; then echo "not attached"; else echo configured; fi >"$R/sys/class/udc/x/state"

fake() { printf '#!/bin/sh\n%s\n' "$2" >"$R/bin/$1"; chmod +x "$R/bin/$1"; }
fake id 'echo 0'                      # the Kindle runs this as root
fake status '[ "$(cat $R/gui)" = running ] && echo "lab126_gui start/running" || echo "lab126_gui stop/waiting"'
fake stop 'echo stop_gui >>$R/events; echo stopped >$R/gui'
fake start 'echo start_gui >>$R/events; echo running >$R/gui'
fake usleep 'echo usleep >>$R/events'
fake pidof 'exit 1'
fake lipc-send-event 'echo "event $2" >>$R/events'
fake lipc-get-prop '[ "$CASE" = no_cable ] && echo 0 || echo 1'
fake sync ':'
fake sleep 'exec /bin/sleep 0.0$1'
fake killall 'case "$1" in -CONT) echo volumd_on >>$R/events; echo running >$R/volumd ;; -STOP) echo stopped >$R/volumd ;; esac'
KO="$R/mnt/us/koreader"
cat >"$KO/koreader.sh" <<'END'
runs=$(($(cat $R/runs 2>/dev/null || echo 0) + 1)); echo $runs >$R/runs
echo "reader $runs" >>$R/events
stop lab126_gui; usleep 1250000; killall -STOP volumd
[ -e "$R/away" ] && echo STORAGE_GONE >>$R/events
[ $runs = 1 ] && [ $CASE != exit ] && echo usb >$R/tmp/simplehome-next
killall -CONT volumd; start lab126_gui
END
cp "$KO/koreader.sh" "$R/keep"

# The computer: takes the drive when volumd is awake (and, in one case, only with the interface up).
away() { touch "$R/away"; : >"$R/proc/mounts"; rm -f "$KO/koreader.sh"; echo dev >"$R/sys/devices/platform/x.usb/gadget/lun0/file"; }
back() { cp "$R/keep" "$KO/koreader.sh"; echo "loop /mnt/base-us vfat" >"$R/proc/mounts"
         : >"$R/sys/devices/platform/x.usb/gadget/lun0/file"; rm -f "$R/away"; }
computer() {
    until grep -q "volumd_on" "$R/events" 2>/dev/null; do /bin/sleep 0.01; done
    if [ "$CASE" = needs_gui ]; then until [ "$(cat "$R/gui")" = running ]; do /bin/sleep 0.01; done; fi
    away; /bin/sleep 0.3; back
    if [ "$CASE" = eject_race ]; then
        /bin/sleep 0.008
        [ "$(cat "$R/volumd")" = running ] && { away; /bin/sleep 0.2; back; }
    fi
}
case "$CASE" in direct | needs_gui | eject_race) computer & ;; esac
PATH="$R/bin:$PATH" timeout 60 dash "$HERE/../simplehome.koplugin/boot/run.sh" tap
result=$?
wait
events="$(tr '\n' ' ' <"$R/events")"
want_runs=2; [ "$CASE" = exit ] && want_runs=1
fail=""
[ "$result" = 0 ] || fail="exit code $result"
[ "$(cat "$R/runs")" = "$want_runs" ] || fail="$fail wrong number of starts"
[ "$(cat "$R/gui")" = running ] || fail="$fail interface left off"
[ "$(cat "$R/volumd")" = running ] || fail="$fail volumd left asleep"
case "$events" in *STORAGE_GONE*) fail="$fail started without storage" ;; esac
starts=$(grep -c start_gui "$R/events")
case "$CASE" in direct | eject_race | no_cable | exit) [ "$starts" = 1 ] || fail="$fail interface started $starts times" ;; esac
[ -z "$fail" ] && echo "ok   $CASE" || { echo "FAIL $CASE:$fail"; echo "  $events"; cat "$R/tmp/simplehome.log"; }
rm -rf "$R"
[ -z "$fail" ]
