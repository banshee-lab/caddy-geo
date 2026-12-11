#!/bin/sh
set -eu

was_active=false
if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet caddy.service; then
    was_active=true
fi

systemd-sysusers /usr/lib/sysusers.d/caddy.conf
install -d -o caddy -g caddy -m 0750 /var/lib/caddy
systemctl daemon-reload

unit_state=$(systemctl is-enabled caddy.service 2>/dev/null || true)
case "$unit_state" in
    masked|masked-runtime)
        echo "caddy.service is $unit_state; leaving it unchanged."
        was_active=false
        ;;
    *)
        systemctl enable caddy.service
        ;;
esac

if [ "$was_active" = true ]; then
    systemctl restart caddy.service
fi
