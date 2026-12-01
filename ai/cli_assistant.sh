#!/usr/bin/env bash
set -euo pipefail

# ArxOS AI CLI Assistant
# Provides a shell interface to the ArxOS AI daemon.
#
# Usage: ai [OPTIONS] <prompt>
# Examples:
#   ai "explain this error log"
#   ai -c "analyze security" < /var/log/auth.log
#   echo "what is this process" | ai
#   ai --context "$(dmesg | tail -20)" "what went wrong?"
#   ai --health
#   ai --stats

VERSION="0.1.0"
SOCKET_PATH="${SOCKET_PATH:-/run/arxos/ai-daemon.sock}"
MAX_TOKENS=512
CONTEXT=""
PROMPT=""
RAW_OUTPUT=0
JSON_OUTPUT=0
CMD_METHOD="query"

# Colors
if [ -z "${NO_COLOR:-}" ] && [ -t 1 ]; then
    C_RESET=$'\033[0m'
    C_BOLD=$'\033[1m'
    C_BLUE=$'\033[34m'
    C_RED=$'\033[31m'
    C_GREEN=$'\033[32m'
else
    C_RESET=""
    C_BOLD=""
    C_BLUE=""
    C_RED=""
    C_GREEN=""
fi

print_help() {
    cat << EOF
ArxOS AI CLI Assistant (v${VERSION})

Usage: ai [OPTIONS] <prompt>

Options:
  -c, --context FILE_STR  Attach context (reads file if path exists, otherwise uses as string)
  -m, --max-tokens N      Max response tokens (default: 512)
  -r, --raw               Output raw response without formatting
  -j, --json              Output full JSON response
  --health                Check daemon health
  --stats                 Show daemon statistics
  --socket PATH           Override socket path (default: /run/arxos/ai-daemon.sock)
  -h, --help              Show this help message
  -v, --version           Print version

Examples:
  ai "How do I restart the network service?"
  ai -c /var/log/syslog "Analyze these logs for errors"
  dmesg | tail -n 50 | ai "What caused the kernel panic?"
EOF
}

# Generate UUID
generate_uuid() {
    if [ -f /proc/sys/kernel/random/uuid ]; then
        cat /proc/sys/kernel/random/uuid
    elif command -v uuidgen >/dev/null 2>&1; then
        uuidgen
    else
        # Fallback pseudo-random UUID for pure bash
        printf "%04x%04x-%04x-%04x-%04x-%04x%04x%04x" \
            $RANDOM $RANDOM $RANDOM $RANDOM $RANDOM $RANDOM $RANDOM $RANDOM
    fi
}

# Parse Arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        -c|--context)
            if [ -f "$2" ]; then
                CONTEXT=$(cat "$2")
            else
                CONTEXT="$2"
            fi
            shift 2
            ;;
        -m|--max-tokens)
            MAX_TOKENS="$2"
            shift 2
            ;;
        -r|--raw)
            RAW_OUTPUT=1
            shift
            ;;
        -j|--json)
            JSON_OUTPUT=1
            shift
            ;;
        --health)
            CMD_METHOD="health"
            shift
            ;;
        --stats)
            CMD_METHOD="stats"
            shift
            ;;
        --socket)
            SOCKET_PATH="$2"
            shift 2
            ;;
        -h|--help)
            print_help
            exit 0
            ;;
        -v|--version)
            echo "ArxOS AI CLI Assistant v${VERSION}"
            exit 0
            ;;
        *)
            if [ -z "$PROMPT" ]; then
                PROMPT="$1"
            else
                PROMPT="${PROMPT} $1"
            fi
            shift
            ;;
    esac
done

# Read from stdin if no prompt and stdin is not a terminal
if [ -z "$PROMPT" ] && [ ! -t 0 ]; then
    PROMPT=$(cat)
fi

# Validation
if [ "$CMD_METHOD" = "query" ] && [ -z "$PROMPT" ]; then
    echo -e "${C_RED}Error: Prompt is required.${C_RESET}"
    echo "Use 'ai --help' for usage."
    exit 1
fi

if [ ! -S "$SOCKET_PATH" ]; then
    echo -e "${C_RED}Error: AI Daemon is not running or socket not found at ${SOCKET_PATH}${C_RESET}"
    exit 1
fi

REQ_ID=$(generate_uuid)

# Build JSON request using Python to handle escaping safely
JSON_REQ=$(python3 -c '
import json, sys
req = {
    "id": sys.argv[1],
    "method": sys.argv[2],
    "params": {
        "prompt": sys.argv[3],
        "context": sys.argv[4],
        "max_tokens": int(sys.argv[5])
    }
}
print(json.dumps(req))
' "$REQ_ID" "$CMD_METHOD" "$PROMPT" "$CONTEXT" "$MAX_TOKENS")

# Send request via Python one-liner (avoids depending on socat/nc)
RESPONSE=$(python3 -c '
import socket, sys
sock_path = sys.argv[1]
data = sys.argv[2] + "\n"
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
try:
    s.connect(sock_path)
    s.sendall(data.encode("utf-8"))
    resp = b""
    while True:
        chunk = s.recv(4096)
        if not chunk: break
        resp += chunk
    print(resp.decode("utf-8"))
except Exception as e:
    print(f"{{\"status\": \"error\", \"error\": {{\"message\": \"{e}\"}}}}")
' "$SOCKET_PATH" "$JSON_REQ")

if [ -z "$RESPONSE" ]; then
    echo -e "${C_RED}Error: Empty response from daemon.${C_RESET}"
    exit 1
fi

if [ "$JSON_OUTPUT" -eq 1 ]; then
    echo "$RESPONSE"
    exit 0
fi

# Parse JSON response using Python
python3 -c '
import json, sys, textwrap
try:
    resp = json.loads(sys.argv[1])
    raw = sys.argv[2] == "1"
    color_bold = sys.argv[4]
    color_blue = sys.argv[5]
    color_green = sys.argv[6]
    color_reset = sys.argv[7]

    if resp.get("status") == "error":
        err_msg = resp.get("error", {}).get("message", "Unknown error")
        print(f"Error: {err_msg}", file=sys.stderr)
        sys.exit(1)

    res = resp.get("result", {})
    method = sys.argv[3]

    if method == "health":
        uptime = res.get("uptime_seconds", 0)
        bstatus = res.get("backend_status", {}).get("message", "")
        print(f"{color_bold}Uptime:{color_reset} {uptime}s")
        print(f"{color_bold}Backend Status:{color_reset} {bstatus}")
    elif method == "stats":
        qcount = res.get("query_count", 0)
        ecount = res.get("error_count", 0)
        avg_lat = res.get("avg_latency_ms", 0)
        print(f"{color_blue}Total Queries:{color_reset} {qcount}")
        print(f"{color_blue}Total Errors:{color_reset} {ecount}")
        print(f"{color_blue}Avg Latency:{color_reset} {avg_lat}ms")
    else:
        text = res.get("text", "")
        if raw:
            print(text)
        else:
            wrapped = textwrap.fill(text, width=80)
            print(f"{color_green}{wrapped}{color_reset}")
            print("-" * 40)
            tused = res.get("tokens_used", 0)
            lat = res.get("latency_ms", 0)
            print(f"Tokens: {tused} | Latency: {lat}ms")
except Exception as e:
    print(f"Failed to parse response: {e}\nRaw output: {sys.argv[1]}", file=sys.stderr)
    sys.exit(1)
' "$RESPONSE" "$RAW_OUTPUT" "$CMD_METHOD" "$C_BOLD" "$C_BLUE" "$C_GREEN" "$C_RESET"
