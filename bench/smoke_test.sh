#!/bin/sh
# SPDX-FileCopyrightText: © 2023 m-creations GmbH
# SPDX-License-Identifier: AGPL-3.0-or-later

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
    name=$1 url=$2 proto=$3
    if [ "$proto" != h3 ] && ! wait_for "$url"; then
        echo "FAIL: $name never came up"
        return 1
    fi
    case "$proto" in
    h2) out=$(curl -sk --http2 -w '|||HTTPVER:%{http_version}|||' "$url") ;;
    h3)
        # the static h3 curl; --http3-only, so success proves h3
        if [ ! -x ./curl ]; then
            echo "FAIL: $name: bench/curl missing; run 'make curl'"
            return 1
        fi
        out=""
        for _ in $(seq 1 50); do
            out=$(./curl --http3-only -sk "$url" 2>/dev/null) && break
            sleep 0.2
        done
        if [ -z "$out" ]; then
            echo "FAIL: $name never came up"
            return 1
        fi
        ;;
    *) out=$(curl -s "$url") ;;
    esac
    if ! echo "$out" | grep -q "Hello, World!"; then
        echo "FAIL: $name: body mismatch"
        return 1
    fi
    if [ "$proto" = h2 ] && ! echo "$out" | grep -q '|||HTTPVER:2|||'; then
        echo "FAIL: $name: h2 not negotiated"
        return 1
    fi
    echo "PASS: $name"
}

./raw_h2o_echo & pids=$!
./raw_h2o_echo_h2 & pids="$pids $!"
sbcl --script hclo_echo.lisp >/dev/null 2>&1 & pids="$pids $!"
sbcl --script hclo_echo_h2.lisp >/dev/null 2>&1 & pids="$pids $!"
sbcl --script hclo_echo_h3.lisp >/dev/null 2>&1 & pids="$pids $!"
trap 'kill $pids 2>/dev/null' EXIT

status=0
check "raw_h2o_echo (h1)"    "http://127.0.0.1:8080/"  plain || status=1
check "raw_h2o_echo_h2 (h2)" "https://127.0.0.1:8443/" h2    || status=1
check "hclo_echo (h1)"       "http://127.0.0.1:8081/"  plain || status=1
check "hclo_echo_h2 (h2)"    "https://127.0.0.1:8444/" h2    || status=1
check "hclo_echo_h3 (h3)"    "https://127.0.0.1:8445/" h3    || status=1

exit $status
