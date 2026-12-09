#!/usr/bin/env bash
set -euo pipefail
umask 0002

mkdir -p \
    /var/www/html/bootstrap/cache \
    /var/www/html/storage/app/private \
    /var/www/html/storage/framework/cache \
    /var/www/html/storage/framework/sessions \
    /var/www/html/storage/framework/views \
    /var/www/html/storage/logs \
    /var/www/peoplecine_data/bootstrap/sqlite \
    /var/www/peoplecine_data/legacy/wboard/icons \
    /var/www/peoplecine_data/legacy/wboard/uploads \
    /var/www/peoplecine_data/legacy/wboard/picpost

# The deployment script records the host user's group (0 for rootless Docker).
# Keep it across restarts so uploads remain maintainable without host sudo.
web_gid=0
if [[ -f /var/www/html/.peoplecine-web-gid ]]; then
    web_gid="$(< /var/www/html/.peoplecine-web-gid)"
    [[ "${web_gid}" =~ ^[0-9]+$ ]] || { echo "Invalid web permission group" >&2; exit 1; }
fi
paths=(
    /var/www/html/bootstrap/cache
    /var/www/html/storage
    /var/www/html/storage/app/private
    /var/www/html/storage/framework/cache
    /var/www/html/storage/framework/sessions
    /var/www/html/storage/framework/views
    /var/www/html/storage/logs
    /var/www/peoplecine_data/bootstrap/sqlite
)
if [[ "${PEOPLECINE_SKIP_LEGACY_PERMISSIONS:-0}" != 1 ]]; then
    paths+=(
        /var/www/peoplecine_data/legacy/wboard/icons
        /var/www/peoplecine_data/legacy/wboard/uploads
        /var/www/peoplecine_data/legacy/wboard/picpost
    )
fi
for path in "${paths[@]}"; do
    chown "www-data:${web_gid}" "${path}"
    chmod 2775 "${path}"
done

exec "$@"
