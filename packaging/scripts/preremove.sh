#!/bin/sh
set -eu

if [ "${1:-}" = remove ] && command -v systemctl >/dev/null 2>&1; then
    systemctl stop caddy.service || true
    systemctl disable caddy.service || true
fi
