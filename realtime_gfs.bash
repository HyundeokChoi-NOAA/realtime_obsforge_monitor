#!/bin/bash
# realtime_gfs.bash
# Checks GFS obsForge output for a given cycle and optional component,
# logs per-file obs counts, and reports a summary.
#
# Usage:
#   realtime_gfs.bash <hour> [base_dir] [component]
#
# Arguments:
#   hour        – 2-digit cycle hour: 00 | 06 | 12 | 18  (default: 00)
#   base_dir    – COMROOT realtime base (default: emc.da production path)
#   component   – atmos | ocean  (default: run all components)

set -euo pipefail

###############################################################################
# CONFIG
###############################################################################
NCDUMP="/apps/prod/hpc-stack/intel-19.1.3.304/netcdf/4.7.4/bin/ncdump"

currentDir="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"

# shellcheck source=realtime_common.bash
source "$currentDir/realtime_common.bash"

load_modules
check_ncdump

###############################################################################
# ARGUMENTS
###############################################################################
hour="${1:-00}"
obsforgeDir="${2:-/lfs/h2/emc/da/noscrub/emc.da/obsForge_realtime/COMROOT/realtime}"
filter_component="${3:-}"   # empty = run all components
date_arg="${4:-}"

#today=$(date +%Y%m%d)
today="${date_arg:-$(date +%Y%m%d)}"
cycle="t${hour}z"

###############################################################################
# SUBDIRECTORY → EXPECTED-FILE-LIST MAPPING
# Grouped by component (atmos | ocean/*)
###############################################################################
declare -A filelists=(
    ["atmos"]="$currentDir/atmos.txt"
    ["ocean/adt"]="$currentDir/ocean-adt.txt"
    ["ocean/icec"]="$currentDir/ocean-icec.txt"
    ["ocean/insitu"]="$currentDir/ocean-insitu.txt"
    ["ocean/sss"]="$currentDir/ocean-sss.txt"
    ["ocean/sst"]="$currentDir/ocean-sst.txt"
)

# Map component name → subdirs to process
declare -A component_subdirs=(
    ["atmos"]="atmos"
    ["ocean"]="ocean/adt ocean/icec ocean/insitu ocean/sss ocean/sst"
)

# Determine which components to run
if [[ -n "$filter_component" ]]; then
    run_components=("$filter_component")
else
    run_components=("atmos" "ocean")
fi

###############################################################################
# LOG FILE
# Named by component when filtering, otherwise covers all components.
# Includes base_tag so parallel calls for different bases don't collide.
###############################################################################
mkdir -p "$currentDir/logs"

if [[ "$obsforgeDir" == *"/emc.da/"* ]]; then
    base_tag="emcda"
else
    base_tag="backup"
fi

if [[ -n "$filter_component" ]]; then
    log_file="$currentDir/logs/gfs_${today}_${hour}_${filter_component}_${base_tag}.log"
else
    log_file="$currentDir/logs/gfs_${today}_${hour}_${base_tag}.log"
fi
> "$log_file"

{
    echo "ObsForge GFS diagnostic"
    echo "  Date     : $today"
    echo "  Cycle    : $cycle"
    echo "  Component: ${filter_component:-all}"
    echo "  Base     : $obsforgeDir"
    echo "  Run at   : $(date '+%Y-%m-%d %H:%M:%S %Z')"
    echo ""
} >> "$log_file"

###############################################################################
# MAIN LOOP — iterate over selected components and their subdirectories
###############################################################################
for comp in "${run_components[@]}"; do
    if [[ -z "${component_subdirs[$comp]+_}" ]]; then
        echo "  [ERROR] Unknown component: $comp" >> "$log_file"
        continue
    fi

    read -ra subdirs <<< "${component_subdirs[$comp]}"

    for subdir in "${subdirs[@]}"; do
        dir="$obsforgeDir/gfs.${today}/${hour}/${subdir}"
        listfile="${filelists[$subdir]}"

        echo "=== $subdir ===" >> "$log_file"
        echo "Directory: $dir" >> "$log_file"
        echo "" >> "$log_file"

        if [[ ! -d "$dir" ]]; then
            echo "  [ERROR] Directory does not exist" >> "$log_file"
            echo "" >> "$log_file"
            (( _total_missing++ )) || true
            continue
        fi

        if [[ ! -f "$listfile" ]]; then
            echo "  [ERROR] Missing expected list file: $listfile" >> "$log_file"
            echo "" >> "$log_file"
            continue
        fi

        mapfile -t suffixes < "$listfile"
        expected_files=()
        for suf in "${suffixes[@]}"; do
            expected_files+=("gfs.${cycle}.${suf}")
        done

        print_table "$dir" "${expected_files[@]}"
    done
done

print_summary

echo "Diagnostics complete. Log: $log_file"
