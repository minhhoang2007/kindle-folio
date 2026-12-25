#!/bin/sh
# autostart.sh on|off
JOB=/etc/upstart/simplehome.conf
HERE="$(dirname "$0")"

/usr/sbin/mntroot rw || exit 1
if [ "$1" = "on" ]; then
    rm -f "$HERE/tries"
    cp "$HERE/simplehome.conf" "$JOB.new" && mv -f "$JOB.new" "$JOB" || rm -f "$JOB.new"
    touch /tmp/simplehome-booted
else
    rm -f "$JOB"
fi
sync
/usr/sbin/mntroot ro
/sbin/initctl reload-configuration 2>/dev/null
exit 0
