#!/bin/bash
# SPDX-FileCopyrightText: © 2024 m-creations GmbH
# SPDX-License-Identifier: AGPL-3.0-or-later

# Enables the apt repository that holds libh2o-evloop-dev for the running
# distro (meant for CI containers). Reads are authenticated: the
# credentials come from NET_RC (base64 netrc, instance-level CI
# variable) or NEXUS_APT_USER/NEXUS_APT_PASSWORD.
# Usage: enable-apt-repository.sh [NEXUS_URL]
set -eu

NEXUS_URL=${1:-${NEXUS_URL:?address of the repository server}}
host=${NEXUS_URL#https://}; host=${host#http://}; host=${host%%/*}

mkdir -p /etc/apt/auth.conf.d
if [ -n "${NET_RC:-}" ]; then
    echo "$NET_RC" | base64 -d > /etc/apt/auth.conf.d/hclo-build.conf
elif [ -n "${NEXUS_APT_USER:-}" ]; then
    printf 'machine %s login %s password %s\n' \
        "$host" "$NEXUS_APT_USER" "$NEXUS_APT_PASSWORD" \
        > /etc/apt/auth.conf.d/hclo-build.conf
fi
chmod 0600 /etc/apt/auth.conf.d/hclo-build.conf 2>/dev/null || true
codename=$(. /etc/os-release && echo "$VERSION_CODENAME")
here=$(dirname "$(readlink -f "$0")")

install -D -m 0644 "$here/apt-repository-key.asc" \
  /etc/apt/keyrings/hclo-build.asc
cat > /etc/apt/sources.list.d/hclo-build.sources <<EOF
Types: deb
URIs: $NEXUS_URL/repository/apt-$codename
Suites: $codename
Components: main
Architectures: amd64
Signed-By: /etc/apt/keyrings/hclo-build.asc
EOF
apt-get update -q >/dev/null
echo "enabled apt-$codename at $NEXUS_URL"
