#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SYSMON="$ROOT/xwindow/bin/sysmon-genmon"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin"

cat > "$TMP/bin/nmcli" <<'MOCK'
#!/usr/bin/env bash
cat "${SYSMON_TEST_CONNECTIVITY_FILE:?}"
MOCK
chmod +x "$TMP/bin/nmcli"

# Free space in KiB for each filesystem that df reports.
cat > "$TMP/bin/df" <<'MOCK'
#!/usr/bin/env bash
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n'
printf '/dev/root 100000000 1 %s 1%% /\n' "${SYSMON_TEST_DISK_FREE_KB:-50000000}"
printf '/dev/home 100000000 1 50000000 1%% /home\n'
MOCK
chmod +x "$TMP/bin/df"

REAL_AWK=$(type -P awk)
cat > "$TMP/bin/awk" <<'MOCK'
#!/usr/bin/env bash
case "${*: -1}" in
    /proc/meminfo) fixture=${SYSMON_TEST_MEMINFO_FILE:-} ;;
    /proc/pressure/memory) fixture=${SYSMON_TEST_MEM_PSI_FILE:-} ;;
esac
if [[ -n ${fixture:-} ]]; then
    set -- "${@:1:$#-1}" "$fixture"
fi
exec "$SYSMON_TEST_REAL_AWK" "$@"
MOCK
chmod +x "$TMP/bin/awk"

run_sample() {
    local state=$1 sequence=$2
    local state_dir="$TMP/$sequence"
    mkdir -p "$state_dir"
    printf '%s\n' "$state" > "$TMP/connectivity"
    PATH="$TMP/bin:$PATH" \
        SYSMON_TEST_REAL_AWK="$REAL_AWK" \
        SYSMON_TEST_CONNECTIVITY_FILE="$TMP/connectivity" \
        SYSMON_STATE_DIR="$state_dir" \
        SYSMON_HIST="$state_dir/history" \
        bash "$SYSMON"
}

online=$(run_sample full online)
[[ $online == *"Net:  online"* ]]
[[ $online != *"#ff79c6"* ]]

limited=$(run_sample limited limited)
if [[ $limited != *"Net:  internet unverified (NetworkManager: limited)"* || $limited == *"#ff79c6"* ]]; then
    printf 'Limited connectivity must show traffic without an outage marker.\n' >&2
    printf '%s\n' "$limited" | rg '^Net:' >&2
    exit 1
fi

portal=$(run_sample portal portal)
[[ $portal == *"Net:  captive portal (NetworkManager)"* ]]
[[ $portal != *"#ff79c6"* ]]

offline=$(run_sample none offline)
[[ $offline == *"Net:  offline (NetworkManager: no network)"* ]]
[[ $offline == *"<span color='#ff79c6'>⢈</span>"* ]]

paired=$(run_sample none offline)
[[ $paired == *"<span color='#ff79c6'>⣉</span>"* ]]

unknown=$(run_sample unknown unknown)
[[ $unknown == *"Net:  unknown"* ]]
[[ $unknown != *"#ff79c6"* ]]

run_sample full transient >/dev/null
run_sample none transient >/dev/null
recovered=$(run_sample full transient)
[[ $recovered == *"Net:  online"* ]]
[[ $recovered == *"#ff79c6"* ]]

mkdir -p "$TMP/legacy"
printf 'net -2 -2\n' > "$TMP/legacy/history"
legacy=$(run_sample limited legacy)
[[ $legacy != *"#ff79c6"* ]]

# Use complete sample pairs at each threshold.
mkdir -p "$TMP/memory"
printf 'mem 89 89 90 90 94 94 95 95 -1\n' > "$TMP/memory/history"
memory=$(run_sample full memory)
memory=${memory#*🧊}
memory=${memory%%💽*}
green="<span color='#50fa7b'>⣤</span>"
yellow="<span color='#f1fa8c'>⣶</span>"
red="<span color='#ff5555'>⣿</span>"
if [[ $memory != *"$green$yellow$yellow$red"* ]]; then
    printf 'Memory must turn yellow at 90%% and red at 95%%.\n' >&2
    exit 1
fi

check_memory_stalls() {
    local ram=$1 stalls=$2 color=$3 glyph=$4 tip=$5
    local sample graph
    printf 'MemTotal: 1000000 kB\nMemAvailable: %d kB\nSwapTotal: 1024000 kB\nSwapFree: 0 kB\n' \
        "$(( (100 - ram) * 10000 ))" > "$TMP/meminfo"
    printf 'some avg10=25.00 avg60=25.00 avg300=25.00 total=12345\nfull avg10=20.00 avg60=%s avg300=8.00 total=12345\n' \
        "$stalls" > "$TMP/memory-pressure"
    sample=$(SYSMON_TEST_MEMINFO_FILE="$TMP/meminfo" SYSMON_TEST_MEM_PSI_FILE="$TMP/memory-pressure" \
        run_sample full "pressure-$ram-$stalls")
    graph=${sample#*🧊}
    graph=${graph%%💽*}
    if [[ $graph != *"<span color='$color'>$glyph</span>"* ||
          $sample != *"Mem:  $ram%"* || $sample != *"Mem stalls (full, 60s): $tip"* ]]; then
        printf 'Expected memory color %s with %s%% RAM and %s PSI.\n' "$color" "$ram" "$tip" >&2
        exit 1
    fi
}

check_memory_stalls 80 0.99 '#50fa7b' ⢠ 0.99%
check_memory_stalls 80 1.00 '#f1fa8c' ⢰ 1.00%
check_memory_stalls 80 4.99 '#f1fa8c' ⢰ 4.99%
check_memory_stalls 80 5.00 '#ff5555' ⢸ 5.00%
check_memory_stalls 95 0.00 '#ff5555' ⢸ 0.00%
check_memory_stalls 80 n/a '#50fa7b' ⢠ n/a

# Disk space: the graph appears only while free space is below 1 GiB.
plenty=$(run_sample full disk-plenty)
[[ $plenty != *"🗄️"* ]]
[[ $plenty == *"Disk: 47G free"* ]]
SYSMON_TEST_DISK_FREE_KB=$(( 1200 * 1024 )) run_sample full disk-edge >/dev/null
edge=$(SYSMON_TEST_DISK_FREE_KB=$(( 1200 * 1024 )) run_sample full disk-edge)
[[ $edge != *"🗄️"* ]]
SYSMON_TEST_DISK_FREE_KB=$(( 3 * 1024 * 1024 )) run_sample full disk-low >/dev/null
low=$(SYSMON_TEST_DISK_FREE_KB=$(( 1023 * 1024 )) run_sample full disk-low)
[[ $low == *"🗄️"* ]]
# The newest cell pairs the yellow 3 GiB sample with the red one, and shows red.
disk_part=${low##*🗄️}
[[ $disk_part == *"<span color='#ff5555'>"* ]]
recovered_disk=$(SYSMON_TEST_DISK_FREE_KB=$(( 2 * 1024 * 1024 )) run_sample full disk-low)
[[ $recovered_disk != *"🗄️"* ]]

printf 'sysmon connectivity, memory, and disk tests passed\n'
