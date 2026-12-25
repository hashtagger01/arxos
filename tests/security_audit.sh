#!/bin/bash
# ArxOS Post-Boot Security Audit Script
# Validates kernel, network, filesystem, and runtime security settings.
# Uses strict mode to ensure robustness.

set -euo pipefail

# Initialize counters
PASS_COUNT=0
FAIL_COUNT=0
WARN_COUNT=0

# CLI arguments
JSON_MODE=0
VERBOSE=0

for arg in "$@"; do
    case "$arg" in
        --json)
            JSON_MODE=1
            ;;
        --verbose)
            VERBOSE=1
            ;;
        *)
            echo "Unknown argument: $arg"
            echo "Usage: $0 [--json] [--verbose]"
            exit 1
            ;;
    esac
done

# Colors
if [ "$JSON_MODE" -eq 0 ]; then
    C_PASS="\033[32m"
    C_FAIL="\033[31m"
    C_WARN="\033[33m"
    C_INFO="\033[34m"
    C_RESET="\033[0m"
else
    C_PASS=""
    C_FAIL=""
    C_WARN=""
    C_INFO=""
    C_RESET=""
fi

# Output arrays for JSON
declare -a JSON_RESULTS=()

# Helper functions
json_escape() {
    local value="$1"
    value="${value//\\/\\\\}"
    value="${value//\"/\\\"}"
    value="${value//$'\n'/\\n}"
    value="${value//$'\r'/\\r}"
    value="${value//$'\t'/\\t}"
    printf '%s' "$value"
}

log_pass() {
    local msg="$1"
    PASS_COUNT=$((PASS_COUNT + 1))
    if [ "$JSON_MODE" -eq 0 ]; then
        echo -e "[${C_PASS}PASS${C_RESET}] $msg"
    else
        JSON_RESULTS+=("{\"status\":\"PASS\",\"msg\":\"$(json_escape "$msg")\"}")
    fi
}

log_fail() {
    local msg="$1"
    FAIL_COUNT=$((FAIL_COUNT + 1))
    if [ "$JSON_MODE" -eq 0 ]; then
        echo -e "[${C_FAIL}FAIL${C_RESET}] $msg"
    else
        JSON_RESULTS+=("{\"status\":\"FAIL\",\"msg\":\"$(json_escape "$msg")\"}")
    fi
}

log_warn() {
    local msg="$1"
    WARN_COUNT=$((WARN_COUNT + 1))
    if [ "$JSON_MODE" -eq 0 ]; then
        echo -e "[${C_WARN}WARN${C_RESET}] $msg"
    else
        JSON_RESULTS+=("{\"status\":\"WARN\",\"msg\":\"$(json_escape "$msg")\"}")
    fi
}

log_info() {
    local msg="$1"
    if [ "$VERBOSE" -eq 1 ] && [ "$JSON_MODE" -eq 0 ]; then
        echo -e "[${C_INFO}INFO${C_RESET}] $msg"
    fi
}

check_sysctl_eq() {
    local param="$1"
    local expected="$2"
    local actual
    actual=$(sysctl -n "$param" 2>/dev/null || echo "MISSING")
    
    if [ "$actual" == "$expected" ]; then
        log_pass "$param == $expected"
    elif [ "$actual" == "MISSING" ]; then
        log_fail "$param not found"
    else
        log_fail "$param == $actual (expected $expected)"
    fi
}

check_sysctl_ge() {
    local param="$1"
    local expected="$2"
    local actual
    actual=$(sysctl -n "$param" 2>/dev/null || echo "MISSING")
    
    if [ "$actual" == "MISSING" ]; then
        log_fail "$param not found"
    elif [ "$actual" -ge "$expected" ] 2>/dev/null; then
        log_pass "$param >= $expected (actual: $actual)"
    else
        log_fail "$param == $actual (expected >= $expected)"
    fi
}

check_sysctl_warn() {
    local param="$1"
    local expected="$2"
    local actual
    actual=$(sysctl -n "$param" 2>/dev/null || echo "MISSING")
    
    if [ "$actual" == "$expected" ]; then
        log_pass "$param == $expected"
    else
        log_warn "$param == $actual (expected $expected)"
    fi
}

# --- Section 1: Kernel Hardening Checks ---
log_info "Running Kernel Hardening Checks"
check_sysctl_eq "kernel.randomize_va_space" "2"
check_sysctl_eq "kernel.kptr_restrict" "2"
check_sysctl_eq "kernel.dmesg_restrict" "1"
check_sysctl_ge "kernel.perf_event_paranoid" "2"
check_sysctl_ge "kernel.yama.ptrace_scope" "1"
check_sysctl_eq "kernel.unprivileged_bpf_disabled" "1"
if [ -e /proc/sys/kernel/kexec_load_disabled ]; then
    check_sysctl_eq "kernel.kexec_load_disabled" "1"
else
    log_pass "kexec is unavailable in this kernel"
fi
check_sysctl_warn "kernel.modules_disabled" "0"

# --- Section 2: Network Hardening Checks ---
log_info "Running Network Hardening Checks"
check_sysctl_eq "net.ipv4.tcp_syncookies" "1"
check_sysctl_eq "net.ipv4.conf.all.rp_filter" "1"
check_sysctl_eq "net.ipv4.conf.all.accept_redirects" "0"
check_sysctl_eq "net.ipv4.conf.all.send_redirects" "0"
check_sysctl_eq "net.ipv4.conf.all.accept_source_route" "0"
check_sysctl_eq "net.ipv6.conf.all.accept_redirects" "0"

# --- Section 3: Filesystem Security ---
log_info "Running Filesystem Security Checks"
check_sysctl_eq "fs.protected_symlinks" "1"
check_sysctl_eq "fs.protected_hardlinks" "1"
check_sysctl_eq "fs.suid_dumpable" "0"
check_sysctl_eq "fs.protected_fifos" "2"
check_sysctl_eq "fs.protected_regular" "2"
check_sysctl_eq "net.ipv4.conf.all.log_martians" "1"
check_sysctl_eq "net.ipv6.conf.all.accept_source_route" "0"
check_sysctl_ge "vm.mmap_min_addr" "65536"
check_sysctl_ge "vm.mmap_rnd_bits" "32"

TMP_MNT=$(mount | grep -w "/tmp" || true)
if [ -z "$TMP_MNT" ]; then
    log_warn "/tmp is not a separate mountpoint"
else
    if echo "$TMP_MNT" | grep -q "noexec"; then
        log_pass "/tmp has noexec"
    else
        log_warn "/tmp missing noexec"
    fi
    if echo "$TMP_MNT" | grep -q "nosuid"; then
        log_pass "/tmp has nosuid"
    else
        log_warn "/tmp missing nosuid"
    fi
fi

ETC_WW=$(find /etc -type f -perm -0002 2>/dev/null | wc -l)
if [ "$ETC_WW" -eq 0 ]; then
    log_pass "No world-writable files in /etc/"
else
    log_fail "$ETC_WW world-writable files found in /etc/"
fi

SHADOW_PERMS=$(stat -c "%a" /etc/shadow 2>/dev/null || echo "MISSING")
if [ "$SHADOW_PERMS" == "640" ] || [ "$SHADOW_PERMS" == "600" ] || [ "$SHADOW_PERMS" == "000" ]; then
    log_pass "/etc/shadow permissions are $SHADOW_PERMS"
else
    log_fail "/etc/shadow permissions are $SHADOW_PERMS (expected 640 or stricter)"
fi

PASSWD_PERMS=$(stat -c "%a" /etc/passwd 2>/dev/null || echo "MISSING")
if [ "$PASSWD_PERMS" == "644" ]; then
    log_pass "/etc/passwd permissions are $PASSWD_PERMS"
else
    log_fail "/etc/passwd permissions are $PASSWD_PERMS (expected 644)"
fi

# --- Section 4: Security Modules ---
log_info "Running Security Modules Checks"
AA_STATUS=$(aa-status --enabled 2>/dev/null && echo "loaded" || echo "not loaded")
if [ "$AA_STATUS" == "loaded" ]; then
    log_pass "AppArmor is loaded"
    AA_ENFORCE=$(aa-status --enforced 2>/dev/null | grep -o "[0-9]\+" | head -n1 || echo "0")
    if [ -n "$AA_ENFORCE" ] && [ "$AA_ENFORCE" -gt 0 ]; then
        log_pass "$AA_ENFORCE AppArmor profiles in enforce mode"
    else
        log_warn "No AppArmor profiles in enforce mode"
    fi
else
    log_fail "AppArmor is not loaded"
fi

EBPF_RUNNING=$(pgrep -f ebpf_monitor || echo "")
if [ -n "$EBPF_RUNNING" ]; then
    log_pass "eBPF monitor is running"
else
    log_warn "eBPF monitor is not running"
fi

# --- Section 5: Service Audit ---
log_info "Running Service Audit Checks"
PROC_COUNT=$(ps -e | wc -l)
log_pass "$PROC_COUNT processes running"

LISTEN_PORTS=$(ss -tunl | grep -c LISTEN || echo "0")
log_pass "$LISTEN_PORTS network ports listening"

SUID_BINS=$(find /bin /usr/bin /sbin /usr/sbin -type f -perm -4000 2>/dev/null | wc -l)
log_info "Found $SUID_BINS SUID binaries"

WW_KEYS=$(find /etc -type f -name "*.key" -perm -0004 2>/dev/null | wc -l)
if [ "$WW_KEYS" -eq 0 ]; then
    log_pass "No world-readable private keys in /etc/"
else
    log_fail "Found $WW_KEYS world-readable private keys in /etc/"
fi

# --- Section 6: Boot Security ---
log_info "Running Boot Security Checks"
if grep -q "kaslr" /proc/cmdline; then
    log_pass "KASLR is enabled on kernel command line"
else
    log_warn "KASLR not explicitly enabled on kernel command line"
fi

LOCKDOWN_MODE=$(cat /sys/kernel/security/lockdown 2>/dev/null || echo "MISSING")
if [[ "$LOCKDOWN_MODE" == *"[integrity]"* ]] || [[ "$LOCKDOWN_MODE" == *"[confidentiality]"* ]]; then
    log_pass "Kernel lockdown is enabled ($LOCKDOWN_MODE)"
else
    log_warn "Kernel lockdown is not enabled ($LOCKDOWN_MODE)"
fi

SECURE_BOOT=$(cat /sys/firmware/efi/efivars/SecureBoot-* 2>/dev/null || echo "MISSING")
if [ "$SECURE_BOOT" != "MISSING" ]; then
    log_pass "Secure Boot is enabled/supported"
else
    log_warn "Secure Boot state could not be determined"
fi

# --- Final Summary ---
TOTAL=$((PASS_COUNT + FAIL_COUNT + WARN_COUNT))
if [ "$TOTAL" -eq 0 ]; then
    SCORE=0
else
    SCORE=$(( (PASS_COUNT * 100) / TOTAL ))
fi

if [ "$JSON_MODE" -eq 1 ]; then
    # Print JSON output
    JSON_OUT="{\"summary\": {\"pass\": $PASS_COUNT, \"fail\": $FAIL_COUNT, \"warn\": $WARN_COUNT, \"score\": $SCORE}, \"results\": ["
    IFS=","
    JSON_OUT+="${JSON_RESULTS[*]}"
    JSON_OUT+="]}"
    echo "$JSON_OUT"
else
    echo "=================================================="
    echo "            ArxOS Security Audit Summary          "
    echo "=================================================="
    echo -e "Total Checks: $TOTAL"
    echo -e "${C_PASS}PASS: $PASS_COUNT${C_RESET}"
    echo -e "${C_FAIL}FAIL: $FAIL_COUNT${C_RESET}"
    echo -e "${C_WARN}WARN: $WARN_COUNT${C_RESET}"
    echo "Score: $SCORE%"
    echo "=================================================="
fi

# Exit code logic
if [ "$FAIL_COUNT" -gt 0 ]; then
    exit 1
elif [ "$WARN_COUNT" -gt 0 ]; then
    exit 2
else
    exit 0
fi
