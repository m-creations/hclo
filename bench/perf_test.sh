#!/bin/sh
# SPDX-FileCopyrightText: © 2023 m-creations GmbH
# SPDX-License-Identifier: AGPL-3.0-or-later

# Sequential h2load benchmark of the echo servers, one at a time.
# CONCURRENCY and DURATION override h2load's -c and -D.
set -u
cd "$(dirname "$0")"

CONCURRENCY=${CONCURRENCY:-25}
DURATION=${DURATION:-10s}

PATTERNS="raw_h2o_echo$ hclo_echo\.lisp$ hunchentoot_echo\.lisp$ clack_echo\.lisp$ woo_echo\.lisp$"

cleanup() {
    for p in $PATTERNS; do pkill -f "$p" 2>/dev/null; done
}
trap cleanup EXIT INT TERM

wait_for() {
    for _ in $(seq 1 50); do
        curl -sf -o /dev/null "$1" 2>/dev/null && return 0
        sleep 0.2
    done
    return 1
}

run() {
    name=$1 cmd=$2 url=$3 pattern=$4
    echo "=== $name ==="
    log=$(mktemp)
    sh -c "$cmd" >"$log" 2>&1 &
    if ! wait_for "$url"; then
        echo "FAIL: $name never came up"
        cat "$log"
        pkill -f "$pattern" 2>/dev/null
        rm -f "$log"
        return
    fi
    # --h1: plain HTTP/1.1, no h2c upgrade
    ./h2load --h1 -c "$CONCURRENCY" -D "$DURATION" "$url"
    pkill -f "$pattern" 2>/dev/null
    rm -f "$log"
    echo
}

run raw_h2o_echo "./raw_h2o_echo"                      http://127.0.0.1:8080/ 'raw_h2o_echo$'
run hclo_echo    "sbcl --script hclo_echo.lisp"        http://127.0.0.1:8081/ 'hclo_echo\.lisp$'
run hunchentoot  "sbcl --script hunchentoot_echo.lisp" http://127.0.0.1:8082/ 'hunchentoot_echo\.lisp$'
run clack        "sbcl --script clack_echo.lisp"       http://127.0.0.1:8083/ 'clack_echo\.lisp$'
run woo          "sbcl --script woo_echo.lisp"         http://127.0.0.1:8084/ 'woo_echo\.lisp$'
