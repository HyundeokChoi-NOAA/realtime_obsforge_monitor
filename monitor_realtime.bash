#!/bin/bash
# monitoring_realtime.bash
# Unified realtime monitor + component-level change detector + dispatcher.
#
# Designed to run from cron every few minutes. On each run it:
#   1. Builds a snapshot of cycle + component directory state.
#   2. Diffs against the previous snapshot; emails the full state if changed.
#   3. Detects which specific component (atmos/ocean/chem) within a cycle
#      newly appeared (NO → YES) since the last run.
#   4. Dispatches the appropriate workflow script per component and sends
#      one targeted email per changed component.
#
# Products tracked:
#   gfs   → components: atmos, ocean
#   gdas  → components: atmos, ocean
#   gcdas → components: chem

export TZ="America/New_York"

###############################################################################
# currentDir must come first — everything else depends on it
###############################################################################
currentDir="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"

###############################################################################
# PART 0 — LOCK: prevent overlapping cron instances
###############################################################################
LOCKFILE="${currentDir}/realtime_monitor.lock"
exec 9>"$LOCKFILE"
if ! flock -n 9; then
    echo "$(date '+%Y-%m-%d %H:%M:%S %Z') Another instance is running; exiting." >&2
    exit 1
fi

###############################################################################
# PART 1 — CONFIG
###############################################################################
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

bases=(
    "/lfs/h2/emc/da/noscrub/emc.da/obsForge_realtime/COMROOT/realtime"
#    "/lfs/h2/emc/da/noscrub/Hyundeok.Choi/obsForge_realtime/COMROOT/realtime"
)

products=("gfs" "gdas" "gcdas")
cycles=("00" "06" "12" "18")

# Components to check per product
declare -A product_components=(
    ["gfs"]="atmos ocean"
    ["gdas"]="atmos ocean"
    ["gcdas"]="chem"
)

# For each component, which subdir to check for existence
declare -A component_checkdir=(
    ["atmos"]="atmos"
    ["ocean"]="ocean"
    ["chem"]="chem"
)

# gcdas chem lives under gcdas tree; everything else under its own product tree
declare -A component_product_tree=(
    ["gfs:atmos"]="gfs"
    ["gfs:ocean"]="gfs"
    ["gdas:atmos"]="gdas"
    ["gdas:ocean"]="gdas"
    ["gcdas:chem"]="gcdas"
)

TODAY=$(date -u +%Y%m%d)
YESTERDAY=$(date -u -d "yesterday" +%Y%m%d)
check_dates=("$YESTERDAY" "$TODAY")

TIME=$(date +%H%M)
TIMESTAMP=$(date "+%Y-%m-%d %H:%M:%S %Z")

SNAPSHOT="${currentDir}/realtime_monitor.snapshot"
SNAPSHOT_TMP="${SNAPSHOT}.tmp"

STATUS_LOGDIR="${currentDir}/status_logs"
mkdir -p "$STATUS_LOGDIR"

LOGDIR_RUN="${currentDir}/logs"
mkdir -p "$LOGDIR_RUN"

NOTIFY_EMAIL="hyundeok.choi@noaa.gov"

###############################################################################
# PART 2 — BUILD CURRENT STATE
#
# Format per block:
#   BASE=<path>
#   PROD=<product>
#   DATE=<YYYYMMDD>
#   PRESENT=<cycles or "none">
#   MISSING=<cycles or "none">
#     CYCLE=00  atmos=YES  ocean=NO
#     CYCLE=06  atmos=YES  ocean=YES
#     ...
#   ---
###############################################################################
declare -A present_map          # "$prod|$base"        → space-separated present cycles
declare -A comp_state_map       # "$prod|$base|$c|$comp" → YES|NO

# Step 1: populate comp_state_map and present_map in the current shell
# (must NOT run in a subshell or assignments are lost)
populate_comp_state_map() {
    for base in "${bases[@]}"; do
        for prod in "${products[@]}"; do
            read -ra comps <<< "${product_components[$prod]}"
            for d in "${check_dates[@]}"; do
                for c in "${cycles[@]}"; do
                    for comp in "${comps[@]}"; do
                        local tree="${component_product_tree["${prod}:${comp}"]}"
                        local check_path="${base}/${tree}.${d}/${c}/${component_checkdir[$comp]}"
                        if [[ -d "$check_path" ]]; then
                            comp_state_map["$prod|$base|$d|$c|$comp"]="YES"
                        else
                            comp_state_map["$prod|$base|$d|$c|$comp"]="NO"
                        fi
                    done
                done
            done
        done
    done
}

# Step 2: build the state string from the already-populated maps
# (safe to run in a subshell since it only reads, never writes, the maps)
build_state() {
    local out=""
    for base in "${bases[@]}"; do
        out+="BASE=${base}"$'\n'
        out+=$'\n'
        for prod in "${products[@]}"; do
            read -ra comps <<< "${product_components[$prod]}"
            for d in "${check_dates[@]}"; do
                local cycle_detail=""
                for c in "${cycles[@]}"; do
                    local comp_line="  CYCLE=${c}"
                    for comp in "${comps[@]}"; do
                        local val="${comp_state_map["$prod|$base|$d|$c|$comp"]:-NO}"
                        comp_line+="  ${comp}=${val}"
                    done
                    cycle_detail+="${comp_line}"$'\n'
                done

                out+="PROD=${prod}"$'\n'
                out+="DATE=${d}"$'\n'
                out+="${cycle_detail}"
                out+="---"$'\n'
            done
        done
    done
    printf "%s" "$out"
}

# Populate maps in current shell first, then capture state string
populate_comp_state_map
state=$(build_state)

###############################################################################
# PART 3 — INITIAL SNAPSHOT (first run)
###############################################################################
if [[ ! -f "$SNAPSHOT" ]]; then
    printf "%s" "$state" > "$SNAPSHOT"

    {
        echo "$TIMESTAMP - Initial snapshot created."
        echo ""
        echo "$state"
    } | mailx -s "ObsForge realtime: initial status" "$NOTIFY_EMAIL"

    LOGFILE="${STATUS_LOGDIR}/status_dir_${TODAY}_${TIME}.log"
    {
        echo "$TIMESTAMP - Initial snapshot created"
        echo ""
        echo "$state"
    } > "$LOGFILE"

    exit 0
fi

###############################################################################
# PART 4 — COMPARE WITH PREVIOUS SNAPSHOT; EMAIL FULL STATE ON ANY CHANGE
###############################################################################
previous="$(cat "$SNAPSHOT")"

if [[ "$state" != "$previous" ]]; then
    {
        echo "ObsForge realtime status changed at $TIMESTAMP"
        echo ""
        echo "$state"
    } | mailx -s "ObsForge realtime: status changed" "$NOTIFY_EMAIL"

    LOGFILE="${STATUS_LOGDIR}/status_dir_${TODAY}_${TIME}.log"
    {
        echo "$TIMESTAMP - Change detected"
        echo ""
        echo "$state"
    } > "$LOGFILE"

    # Atomic snapshot update
    printf "%s" "$state" > "$SNAPSHOT_TMP"
    mv -f "$SNAPSHOT_TMP" "$SNAPSHOT"
fi

########### Add 2-minute delay to give enough time to write ###################
sleep 120

###############################################################################
# PART 5 — DETECT COMPONENT-LEVEL NO → YES TRANSITIONS
#
# Parse previous snapshot CYCLE= lines and compare component flags against
# current comp_state_map.  Each NO→YES transition is a dispatch event.
#
# Returns results via the changed_components associative array:
#   key: "$prod|$base|$cycle|$comp"  value: 1
###############################################################################
declare -A changed_components

# Parse the previous snapshot to get component state for a given
# prod, base, cycle, and component.
# Usage: get_prev_comp_state "$previous" "$base" "$prod" "$cycle" "$comp"
get_prev_comp_state() {
    local state_str="$1"
    local target_base="$2"
    local target_prod="$3"
    local target_date="$4"
    local target_cycle="$5"
    local target_comp="$6"

    local base_ok=0
    local prod_ok=0
    local date_ok=0

    while IFS= read -r line; do
        case "$line" in
            BASE=*)
                [[ "${line#BASE=}" == "$target_base" ]] && base_ok=1 || base_ok=0
                prod_ok=0
                date_ok=0
                ;;
            PROD=*)
                if [[ "$base_ok" -eq 1 ]]; then
                    [[ "${line#PROD=}" == "$target_prod" ]] && prod_ok=1 || prod_ok=0
                fi
                date_ok=0
                ;;
            DATE=*)
                if [[ "$base_ok" -eq 1 && "$prod_ok" -eq 1 ]]; then
                    [[ "${line#DATE=}" == "$target_date" ]] && date_ok=1 || date_ok=0
                fi
                ;;
            "---")
                prod_ok=0
                date_ok=0
                ;;
	    *)
                if [[ "$base_ok" -eq 1 && "$prod_ok" -eq 1 && "$date_ok" -eq 1 && \
                      "$line" =~ CYCLE=${target_cycle}[[:space:]] && \
                      "$line" =~ ${target_comp}=(YES|NO) ]]; then
                    echo "${BASH_REMATCH[1]}"
                    return
                fi
                ;;
        esac
    done <<< "$state_str"
    echo "NO"   # default: treat unknown as NO
}

for prod in "${products[@]}"; do
    read -ra comps <<< "${product_components[$prod]}"
    for base in "${bases[@]}"; do
        for d in "${check_dates[@]}"; do
            for c in "${cycles[@]}"; do
                for comp in "${comps[@]}"; do
                    curr="${comp_state_map["$prod|$base|$d|$c|$comp"]:-NO}"
                    prev=$(get_prev_comp_state "$previous" "$base" "$prod" "$d" "$c" "$comp")
                    if [[ "$prev" == "NO" && "$curr" == "YES" ]]; then
                        changed_components["$prod|$base|$d|$c|$comp"]=1
                    fi
                done
            done
        done
    done
done

###############################################################################
# PART 6 — DISPATCH + EMAIL PER CHANGED COMPONENT
#
# For each NO→YES transition:
#   - Call realtime_gfs.bash or realtime_gdas.bash with the specific component
#   - Send one email with the header info + file-level diagnostics table
###############################################################################

# Helper: build the email header block
email_header() {
    local base="$1" prod="$2" date="$3" cycle="$4" comp="$5"
    echo "BASE=${base}"
    echo "PROD=${prod}"
    echo "DATE=${date}"
    echo "CYCLE=t${cycle}z"
    echo "COMPONENT=${comp}"
    echo ""
}

for key in "${!changed_components[@]}"; do
    IFS='|' read -r prod base run_date cycle comp <<< "$key"

    if [[ "$base" == *"/emc.da/"* ]]; then
        base_tag="emcda"
    else
        base_tag="backup"
    fi

    echo "$TIMESTAMP Detected ${prod} ${run_date} ${cycle}z ${comp} appeared at: $base"

    case "$prod" in
        gfs)
            "$currentDir/realtime_gfs.bash" "$cycle" "$base" "$comp" "$run_date"
            log_file="${LOGDIR_RUN}/gfs_${run_date}_${cycle}_${comp}_${base_tag}.log"
            ;;
        gdas|gcdas)
            "$currentDir/realtime_gdas.bash" "$cycle" "$base" "$comp" "$run_date"
            log_file="${LOGDIR_RUN}/gdas_${run_date}_${cycle}_${comp}_${base_tag}.log"
            ;;
        *)
            echo "WARNING: unhandled product '$prod'" >&2
            continue
            ;;
    esac

    if [[ -f "$log_file" ]]; then
        cat "$log_file" \
            | mailx -s "[${base_tag}] ${prod^^} ${run_date} t${cycle}z ${comp}" \
                  "$NOTIFY_EMAIL"
    else
        echo "WARNING: expected log not found: $log_file" >&2
    fi
done
