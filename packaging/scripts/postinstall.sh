#!/bin/sh
set -eu

was_active=false
if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet caddy.service; then
    was_active=true
fi

systemd-sysusers /usr/lib/sysusers.d/caddy.conf
install -d -o caddy -g caddy -m 0750 /var/lib/caddy
systemctl daemon-reload
systemctl enable caddy.service

if [ "$was_active" = true ]; then
    systemctl restart caddy.service
fi
