#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "$ROOT/demo.conf"
mkdir -p "$ROOT/runtime"
PIDFILE="$ROOT/runtime/demo.pid"
LOGFILE="$ROOT/runtime/demo.log"
running() {
    [[ -s "$PIDFILE" ]] || return 1
    local demo_pid
    read -r demo_pid < "$PIDFILE"
    [[ "$demo_pid" =~ ^[0-9]+$ && -r "/proc/$demo_pid/cmdline" ]] || return 1
    local cmdline
    cmdline="$(tr '\0' ' ' < "/proc/$demo_pid/cmdline")"
    [[ "$cmdline" == *"$ROOT/server.py"* ]] && kill -0 "$demo_pid" 2>/dev/null
}
check() {
    command -v "$PYTHON_BIN" >/dev/null || { echo 'Python 3.9+ not found; set PYTHON_BIN in demo.conf.' >&2; exit 1; }
    "$PYTHON_BIN" -c 'import sys; assert sys.version_info >= (3, 9), "Python 3.9+ required"; print(sys.version.split()[0])'
    [[ -f "$ROOT/dist/index.html" ]] || { echo 'dist/index.html missing' >&2; exit 1; }
    [[ "$PORT" =~ ^[0-9]+$ ]] && (( PORT > 0 && PORT < 65536 )) || { echo 'Invalid PORT' >&2; exit 1; }
}
case "${1:-start}" in
    check) check; echo "Ready: bind=$BIND port=$PORT" ;;
    start)
        if running; then echo "Already running; PID=$(cat "$PIDFILE")"; exit 0; fi
        check
        nohup "$PYTHON_BIN" -u "$ROOT/server.py" --bind "$BIND" --port "$PORT" > "$LOGFILE" 2>&1 < /dev/null &
        demo_pid=$!
        echo "$demo_pid" > "$PIDFILE"
        if "$PYTHON_BIN" - "$PORT" "$demo_pid" <<'PY'
import os, sys, time
from urllib.request import build_opener, ProxyHandler
opener = build_opener(ProxyHandler({}))
for _ in range(50):
    try:
        os.kill(int(sys.argv[2]), 0)
        with opener.open('http://127.0.0.1:' + sys.argv[1] + '/healthz', timeout=0.3) as r:
            if r.read() == b'eso-demo-20261026\n':
                sys.exit(0)
    except (OSError, ValueError):
        pass
    time.sleep(0.1)
sys.exit(1)
PY
        then
            if running; then
                echo "Started; PID=$demo_pid. Open http://SERVER_IP:$PORT/#/login"
                echo "Log: $LOGFILE"
            else echo 'Startup failed; check runtime/demo.log' >&2; exit 1; fi
        else
            echo 'Startup failed; check runtime/demo.log' >&2
            tail -n 12 "$LOGFILE"
            exit 1
        fi
        ;;
    status)
        if running; then echo "Running; PID=$(cat "$PIDFILE")"; else echo 'Stopped'; exit 1; fi
        ;;
    stop)
        if running; then
            read -r demo_pid < "$PIDFILE"
            kill -TERM "$demo_pid"
            for _ in {1..50}; do
                if ! running; then rm -f -- "$PIDFILE"; echo 'Stopped'; exit 0; fi
                sleep 0.1
            done
            echo 'Still stopping; inspect runtime/demo.log' >&2; exit 1
        else echo 'Already stopped'; fi
        ;;
    run) check; exec "$PYTHON_BIN" -u "$ROOT/server.py" --bind "$BIND" --port "$PORT" ;;
    *) echo 'Usage: bash demo.sh {check|start|status|stop|run}' >&2; exit 2 ;;
esac
