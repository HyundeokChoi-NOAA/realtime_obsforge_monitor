#!/bin/bash
# realtime_common.bash
# Shared library for realtime_gfs.bash and realtime_gdas.bash.
# Source this file; do not execute it directly.
#
# Provides:
#   - load_modules             : initialize Lmod and load hpc stack
#   - check_ncdump             : verify $NCDUMP binary is executable
#   - get_nobs FILE            : print nlocs from a NetCDF file header
#   - print_table DIR FILE…    : write formatted table to $log_file
#   - print_summary            : write totals summary to $log_file
#
# Callers must set before sourcing or before calling print_table/print_summary:
#   $log_file   – absolute path of the log file to append to
#   $NCDUMP     – path to the ncdump binary

###############################################################################
# Sanity-check that this file is being sourced, not executed
###############################################################################
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    echo "ERROR: realtime_common.bash must be sourced, not executed." >&2
    exit 1
fi

###############################################################################
# Module loading
###############################################################################
load_modules() {
    local lmod_init="/usr/share/lmod/lmod/init/bash"
    if [[ ! -f "$lmod_init" ]]; then
        echo "ERROR: Lmod init not found at $lmod_init" >&2
        return 1
    fi
    # shellcheck source=/dev/null
    source "$lmod_init"
    module use /apps/prod/hpc-stack/modulefiles/stack
    module load hpc/1.2.0
    
    module load intel/19.1.3.304
    module load netcdf/4.7.4
}

###############################################################################
# Verify ncdump is available
###############################################################################
check_ncdump() {
    if [[ ! -x "$NCDUMP" ]]; then
        echo "ERROR: NCDUMP binary not found or not executable: $NCDUMP" >&2
        return 1
    fi
}

###############################################################################
# get_nobs FILE
#   Extracts the "Location" dimension (nlocs) from a NetCDF file header.
#   Prints 0 if the file is unreadable or the dimension is missing/UNLIMITED.
###############################################################################
get_nobs() {
    local file="$1"
    local nlocs
    nlocs=$("$NCDUMP" -h "$file" 2>/dev/null \
        | awk '/^[[:space:]]*Location[[:space:]]*=/ {print $3; exit}') || true

    if [[ -z "$nlocs" || "$nlocs" == "UNLIMITED" ]]; then
        echo 0
    else
        echo "$nlocs"
    fi
}

###############################################################################
# Counters used by print_table and reported by print_summary.
# Automatically reset each time print_summary is called.
###############################################################################
_total_expected=0
_total_found=0
_total_missing=0
_total_obs=0

reset_counters() {
    _total_expected=0
    _total_found=0
    _total_missing=0
    _total_obs=0
}

###############################################################################
# print_table DIR EXPECTED_FILE…
#   Appends a formatted table to $log_file for one subdirectory.
#   Columns: EXPECTED FILE | STATUS | N_OBS
###############################################################################
print_table() {
    local dir="$1"
    shift
    local expected_files=("$@")

    {
        printf "%-50s | %-10s | %s\n" "FILE NAME" "STATUS" "N_OBS"
        printf "%s\n" "$(printf '%0.s-' {1..75})"
    } >> "$log_file"

    for f in "${expected_files[@]}"; do
        local fullpath="$dir/$f"
        (( _total_expected++ )) || true

        if [[ -f "$fullpath" ]]; then
            local n_obs
            n_obs=$(get_nobs "$fullpath")
            (( _total_found++  )) || true
            (( _total_obs += n_obs )) || true
            printf "%-50s | %-10s | %d\n" "$f" "OK" "$n_obs" >> "$log_file"
        else
            (( _total_missing++ )) || true
            printf "%-50s | %-10s | %s\n" "$f" "-" "-" >> "$log_file"
        fi
    done

    echo "" >> "$log_file"
}

###############################################################################
# print_summary
#   Appends a totals block to $log_file. Call once after all print_table calls.
###############################################################################
print_summary() {
    {
        echo "============================================================"
        printf "SUMMARY  expected=%-4d  found=%-4d  missing=%-4d  total_obs=%d\n" \
            "$_total_expected" "$_total_found" "$_total_missing" "$_total_obs"
        echo "============================================================"
        echo ""
    } >> "$log_file"
    reset_counters
}
