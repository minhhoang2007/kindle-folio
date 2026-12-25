#!/bin/sh
# Name: Simple Home
# Author: Simple Home
# DontUseFBInk
RUN=/mnt/us/koreader/plugins/simplehome.koplugin/boot/run.sh
cp "$RUN" /tmp/simplehome-run.sh || exit 1
if command -v setsid >/dev/null 2>&1; then
    setsid /bin/sh /tmp/simplehome-run.sh tap >/dev/null 2>&1 </dev/null &
else
    /bin/sh /tmp/simplehome-run.sh tap >/dev/null 2>&1 </dev/null &
fi
