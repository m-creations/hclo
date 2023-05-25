#!/bin/sh
# Smoke-tests every bench variant after `make build`; each curl is retried.
set -u
cd "$(dirname "$0")"

wait_for() {
    for _ in $(seq 1 50); do
        curl -sk -o /dev/null "$1" 2>/dev/null && return 0
        sleep 0.2
    done
    return 1
}

check() {
    name=$1 url=$2 want_h2=$3
    if ! wait_for "$url"; then
        echo "FAIL: $name never came up"
        return 1
    fi
    if [ "$want_h2" = h2 ]; then
        out=$(curl -sk --http2 -w '|||HTTPVER:%{http_version}|||' "$url")
    else
        out=$(curl -s "$url")
    fi
    if ! echo "$out" | grep -q "Hello, World!"; then
        echo "FAIL: $name: body mismatch"
        return 1
    fi
    if [ "$want_h2" = h2 ] && ! echo "$out" | grep -q '|||HTTPVER:2|||'; then
        echo "FAIL: $name: h2 not negotiated"
        return 1
    fi
    echo "PASS: $name"
}

./raw_h2o_echo & pids=$!
./raw_h2o_echo_h2 & pids="$pids $!"
sbcl --script hclo_echo.lisp >/dev/null 2>&1 & pids="$pids $!"
sbcl --script hclo_echo_h2.lisp >/dev/null 2>&1 & pids="$pids $!"
trap 'kill $pids 2>/dev/null' EXIT

status=0
check "raw_h2o_echo (h1)"    "http://127.0.0.1:8080/"  plain || status=1
check "raw_h2o_echo_h2 (h2)" "https://127.0.0.1:8443/" h2    || status=1
check "hclo_echo (h1)"       "http://127.0.0.1:8081/"  plain || status=1
check "hclo_echo_h2 (h2)"    "https://127.0.0.1:8444/" h2    || status=1

exit $status
