#!/bin/sh
# Runs KOReader in place of the Kindle's own interface, which frees memory.
# This runs from a copy in /tmp, because /mnt/us goes away while a computer
# has the Kindle open as a USB drive.
#
# Starting the Kindle's interface takes about ten seconds, so it stays off for a
# USB visit. It is only started again on "Exit to Kindle", after a crash, or when
# the drive does not open without it.

ROOT="${SIMPLEHOME_ROOT:-}"     # only set by the tests
KO="$ROOT/mnt/us/koreader"
BOOT="$KO/plugins/simplehome.koplugin/boot"
TMP="$ROOT/tmp"
NEXT="$TMP/simplehome-next"
PIDFILE="$TMP/simplehome-run.pid"
LOG="$TMP/simplehome.log"
SHIM="$TMP/simplehome-bin"
FBINK="$TMP/simplehome-fbink"
FONT="$TMP/simplehome-font.ttf"
KPM="$ROOT/var/local/kmc/bin/kpm"
MOUNTS="$ROOT/proc/mounts"
[ -n "$ROOT" ] || PATH="/usr/local/bin:/usr/local/sbin:/usr/bin:/usr/sbin:/bin:/sbin"
SYSTEM_PATH="$PATH"
export PATH

note() { echo "$(date '+%F %T') $*" >>"$LOG"; }

line() {  # text, size, distance from the top
    "$FBINK" -q -m -t "regular=$FONT,px=$2,top=$3,left=40,right=40" -- "$1" >/dev/null 2>&1 ||
        "$FBINK" -q -m -S 3 -y $(($3 / 24)) -- "$1" >/dev/null 2>&1
}

# A message in the middle of an empty screen.
show() {
    "$FBINK" -q -c -f >/dev/null 2>&1
    line "$1" 62 600
    [ -n "$2" ] && line "$2" 40 700
}

cd / || exit 1
# Stopping the interface may also send us a TERM. Carry on.
trap : TERM

if [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; then
    note "already running"
    exit 0
fi
if pidof reader.lua >/dev/null 2>&1; then
    note "KOReader is already open"
    exit 0
fi
echo $$ >"$PIDFILE"
cp "$KO/fbink" "$FBINK" 2>/dev/null
cp "$KO/fonts/noto/NotoSans-Regular.ttf" "$FONT" 2>/dev/null
note "start: ${1:-tap}, uid $(id -u)"

if [ "$1" = "boot" ]; then
    # Two starts in a row that did not last a minute: leave the Kindle alone.
    tries=$(cat "$BOOT/tries" 2>/dev/null)
    case "$tries" in '' | *[!0-9]*) tries=0 ;; esac
    if [ "$tries" -ge 2 ]; then
        note "skipped after $tries failed starts"
        cp "$LOG" "$BOOT/last.log"
        rm -f "$BOOT/tries" "$PIDFILE"
        exit 0
    fi
    echo $((tries + 1)) >"$BOOT/tries"
    sync
    (
        sleep 60
        pidof reader.lua >/dev/null 2>&1 && rm -f "$BOOT/tries"
    ) &
    sleep 2
fi

# koreader.sh stops the interface when it starts and brings it back, and wakes
# volumd (the USB service), when it ends. These stand-ins come first in its PATH:
# they skip what is already done, and leave both alone when a USB visit is next.
make_shims() {
    rm -rf "$SHIM"
    mkdir -p "$SHIM" || return 1
    cat >"$SHIM/stop" <<END
#!/bin/sh
PATH="$SYSTEM_PATH"
if [ "\$1" = lab126_gui ]; then
    case "\$(status lab126_gui 2>/dev/null)" in
    *stop/waiting*) : >"$SHIM/off"; exit 0 ;;
    esac
fi
exec stop "\$@"
END
    cat >"$SHIM/start" <<END
#!/bin/sh
PATH="$SYSTEM_PATH"
[ "\$1" = lab126_gui ] && [ "\$(cat "$NEXT" 2>/dev/null)" = usb ] && exit 0
exec start "\$@"
END
    cat >"$SHIM/killall" <<END
#!/bin/sh
PATH="$SYSTEM_PATH"
[ "\$*" = "-CONT volumd" ] && [ "\$(cat "$NEXT" 2>/dev/null)" = usb ] && exit 0
exec killall "\$@"
END
    # koreader.sh waits this long for the interface to end. Not if it was off.
    cat >"$SHIM/usleep" <<END
#!/bin/sh
PATH="$SYSTEM_PATH"
[ "\$1" = 1250000 ] && [ -e "$SHIM/off" ] && rm -f "$SHIM/off" && exit 0
exec usleep "\$@"
END
    chmod 755 "$SHIM"/*
}

OURS=no
[ "$(id -u)" = 0 ] && make_shims && OURS=yes

# kpm knows how to get the rights KOReader needs when a tap did not give them.
open_koreader() {
    if [ "$OURS" = yes ]; then
        PATH="$SHIM:$SYSTEM_PATH" /bin/sh "$KO/koreader.sh" --framework_stop
    elif [ -x "$KPM" ]; then
        "$KPM" launch koreader --framework_stop
    else
        /bin/sh "$KO/koreader.sh" --framework_stop
    fi
}

gui_on() { case "$(status lab126_gui 2>/dev/null)" in *start/running*) return 0 ;; esac; return 1; }

# Puts the Kindle back the way Amazon left it.
hand_back() {
    killall -CONT volumd 2>/dev/null
    gui_on || start lab126_gui >>"$LOG" 2>&1
}

storage_here() { grep -q ' /mnt/base-us ' "$MOUNTS" && [ -e "$KO/koreader.sh" ]; }

# No computer on the USB port, and no power from it either.
cable_out() {
    grep -q "not attached" "$ROOT"/sys/class/udc/*/state 2>/dev/null &&
        [ "$(lipc-get-prop com.lab126.powerd isCharging 2>/dev/null)" = 0 ]
}

lun_empty() {
    for lun in "$ROOT"/sys/devices/platform/*.usb/gadget/lun0/file; do
        [ -n "$(cat "$lun" 2>/dev/null)" ] && return 1
    done
    return 0
}

# An open file on the storage keeps volumd from handing the drive over.
free_storage() {
    for round in 1 2 3; do
        busy=""
        for p in /proc/[0-9]*; do
            [ "$p" = "/proc/$$" ] && continue
            [ "$(readlink "$p/exe" 2>/dev/null)" ] || continue
            ls -l "$p/cwd" "$p/fd" 2>/dev/null | grep -q -- "-> $KO" && busy="$busy ${p#/proc/}"
        done
        [ -z "$busy" ] && return
        note "still using the storage:$busy"
        # shellcheck disable=SC2086
        [ "$round" = 1 ] && kill $busy 2>/dev/null
        [ "$round" = 2 ] && kill -9 $busy 2>/dev/null
        sleep 1
    done
}

# The computer can take the drive again right after an eject. Put volumd to
# sleep first, and only then trust that the storage stays.
take_storage() {
    while :; do
        until storage_here; do sleep 1; done
        n=0
        until lun_empty || [ "$n" -ge 10 ]; do sleep 1; n=$((n + 1)); done
        sleep 1
        [ "$OURS" = yes ] || return
        killall -STOP volumd
        storage_here && return
        killall -CONT volumd
        sleep 1
    done
}

# Gives the computer the drive, and returns once the storage is ours again.
usb_visit() {
    if cable_out; then
        show "Plug in the cable" "Without it, Simple Home comes back in a minute"
    else
        show "Connecting to your computer" "This takes a few seconds"
    fi
    if [ "$OURS" = yes ]; then
        free_storage
        killall -CONT volumd
    fi

    waited=0
    out=0
    told=no
    while storage_here; do
        sleep 1
        waited=$((waited + 1))
        if cable_out; then
            out=$((out + 1))
            [ "$out" -ge 60 ] && note "no cable" && break
            waited=0
            continue
        fi
        out=0
        if [ "$waited" -ge 4 ] && [ "$told" = no ]; then
            # volumd slept while KOReader ran and may have missed the cable.
            told=yes
            note "telling the USB service about the cable"
            for event in usbPlugOut usbPlugIn usbConfigured; do
                lipc-send-event com.lab126.hal "$event" >>"$LOG" 2>&1
                sleep 1
            done
        elif [ "$waited" = 12 ] && ! gui_on; then
            note "no drive yet, starting the Kindle's interface"
            start lab126_gui >>"$LOG" 2>&1
        elif [ "$waited" = 30 ] || [ "$waited" = 60 ]; then
            show "Unplug the cable, then plug it in again"
        elif [ "$waited" -ge 120 ]; then
            note "the drive did not open"
            break
        fi
    done
    if ! storage_here; then
        note "USB drive open after $waited s"
        show "Connected to your computer" "Eject the Kindle there when you are done"
        take_storage
        note "USB drive closed"
    else
        take_storage
    fi
    show "Opening Simple Home"
}

show "Opening Simple Home"
while :; do
    : >"$NEXT"
    open_koreader >>"$LOG" 2>&1 </dev/null
    note "KOReader closed: $?"
    while pidof reader.lua >/dev/null 2>&1; do sleep 1; done
    cp "$LOG" "$BOOT/last.log" 2>/dev/null
    sync
    [ "$(cat "$NEXT" 2>/dev/null)" = usb ] || break
    usb_visit
    cp "$LOG" "$BOOT/last.log" 2>/dev/null
done
[ "$OURS" = yes ] && hand_back
rm -rf "$NEXT" "$PIDFILE" "$SHIM" "$FONT" "$FBINK"
