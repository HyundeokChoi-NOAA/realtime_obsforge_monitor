#!/usr/bin/env bash

SRC_DIR="/lfs/h2/emc/da/noscrub/Hyundeok.Choi/realtime_obsforge_monitor/logs"
DEST_TARGET="hchoi@emcrzdm.ncep.noaa.gov:/home/people/emc/ftp/obsforge_realtime/"
LOCK_FILE="/tmp/sync_obsforge_logs.lock"

# Avoid concurrent runs if a previous transfer is still in progress
exec 200>"$LOCK_FILE"
flock -n 200 || exit 0

# Sync only .log files that are new or updated
rsync -avz \
    -e "ssh -o BatchMode=yes -o ConnectTimeout=30" \
    --include="*.log" \
    --exclude="*" \
    "${SRC_DIR}/" \
    "${DEST_TARGET}"
