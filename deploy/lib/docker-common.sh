#!/usr/bin/env bash

pc_abort() {
    echo "Error: $*" >&2
    exit 1
}

pc_docker_preflight() {
    local mode="${PEOPLECINE_DOCKER_MODE:-auto}"
    local security_options

    case "${mode}" in
        auto|rootless|rootful) ;;
        *) pc_abort "PEOPLECINE_DOCKER_MODE must be auto, rootless, or rootful." ;;
    esac

    if [[ "${mode}" == rootless && "$(id -u)" == 0 ]]; then
        pc_abort "Run rootless deployment as your normal account, without sudo."
    fi

    command -v docker >/dev/null 2>&1 || pc_abort "docker is required."
    security_options="$(docker info --format '{{json .SecurityOptions}}')" ||
        pc_abort "Cannot reach Docker as $(id -un). Check that Docker is running and your account has Docker socket access (usually the docker group). See deploy/README.md; rootless Docker is not required."
    docker compose version >/dev/null 2>&1 || pc_abort "The Docker Compose plugin is required."

    PC_DOCKER_ROOTLESS=0
    PC_DEPLOY_UID="$(id -u)"
    PC_DEPLOY_GID="$(id -g)"
    if [[ "${security_options}" == *'name=rootless'* ]]; then
        PC_DOCKER_ROOTLESS=1
        PC_DEPLOY_UID=0
        PC_DEPLOY_GID=0
        [[ "$(id -u)" != 0 ]] || pc_abort "Do not use sudo with a rootless Docker daemon."
        [[ "${mode}" != rootful ]] || pc_abort "The selected Docker daemon is rootless, not rootful."
        echo "Using rootless Docker as $(id -un)."
    else
        [[ "${mode}" != rootless ]] || pc_abort "The selected Docker daemon is NOT rootless. Select docker context use rootless (and check DOCKER_HOST/DOCKER_CONTEXT). No deployment changes made."
        echo "Using your existing Docker daemon as $(id -un); no sudo or rootless setup required."
    fi
}

pc_compose() {
    docker compose -f "${COMPOSE_FILE}" --env-file "${ENV_FILE}" "$@"
}

pc_prepare_deployment_directories() {
    local data_root="${DATA_ROOT:?Deployment entry point must set DATA_ROOT}"
    [[ ! -L "${data_root}" ]] || pc_abort "Refusing a symlink data root: ${data_root}"
    mkdir -p "${data_root}" || pc_abort "The checkout must be writable by your deployment account."
    echo "Preparing deployment-user ownership without host sudo ..."
    # These variables are expanded by the helper container, not the host shell.
    # shellcheck disable=SC2016
    docker run --rm --user 0:0 --entrypoint sh \
        -e "DEPLOY_UID=${PC_DEPLOY_UID}" -e "DEPLOY_GID=${PC_DEPLOY_GID}" \
        -v "${data_root}:/data" composer:2 -eu -c '
        for path in /data /data/app /data/app/code /data/bootstrap /data/bootstrap/sqlite \
            /data/config /data/legacy /data/legacy/wboard /data/mariadb; do
            [ ! -L "$path" ] || { echo "Refusing a symlink data directory: $path" >&2; exit 1; }
            mkdir -p "$path"
            chown "$DEPLOY_UID:$DEPLOY_GID" "$path"
            chmod u+rwx "$path"
        done
        mkdir -p /data/mariadb/data
        # Repair code/vendor from earlier sudo deployments, never the database
        # or web-owned storage/cache trees. Do not follow symlinks.
        find /data/app/code -xdev \
            \( -path /data/app/code/storage -o -path /data/app/code/bootstrap/cache \) -prune -o \
            \( -type d -o -type f \) -exec chown "$DEPLOY_UID:$DEPLOY_GID" {} +
        find /data/app/code -xdev \
            \( -path /data/app/code/storage -o -path /data/app/code/bootstrap/cache \) -prune -o \
            -type d -exec chmod u+rwx {} +
        if [ -f /data/config/peoplecine.env ]; then
            chown "$DEPLOY_UID:$DEPLOY_GID" /data/config/peoplecine.env
            chmod 600 /data/config/peoplecine.env
        fi
        ' || pc_abort "Could not prepare deployment ownership. Check the selected Docker daemon and data directory."
}

pc_sync_app() {
    command -v rsync >/dev/null 2>&1 || pc_abort "rsync is required; refusing an unsafe delete-and-copy fallback."
    echo "Syncing application code; preserving storage, vendor, and runtime configuration ..."
    rsync -rlt --delete --omit-dir-times \
        --exclude '.env' \
        --exclude '.peoplecine-web-gid' \
        --exclude 'node_modules/' \
        --exclude 'vendor/' \
        --exclude 'bootstrap/cache/' \
        --exclude 'storage/' \
        --exclude 'database/*.sqlite' \
        --exclude 'database/*.sqlite-journal' \
        "${APP_SOURCE}/" "${APP_RUNTIME}/" ||
        pc_abort "Code sync failed. Check deployment-user ownership and filesystem permissions; see deploy/README.md."
}

pc_install_dependencies() {
    local container_user="0:0"
    if [[ "${PC_DOCKER_ROOTLESS}" == 0 ]]; then
        container_user="$(id -u):$(id -g)"
    fi

    echo "Reconciling PHP dependencies with composer.lock ..."
    docker run --rm --user "${container_user}" \
        -e COMPOSER_HOME=/tmp/composer \
        -e COMPOSER_ALLOW_SUPERUSER=1 \
        -v "${APP_RUNTIME}:/app" -w /app \
        composer:2 install --no-dev --prefer-dist --no-interaction \
        --optimize-autoloader --no-scripts
}

pc_prepare_web_permissions() {
    local scope="${1:-runtime}"
    local data_root="${2:-${DATA_ROOT}}"

    # Share web files with the deployment user's group, not the host root group.
    # Rootless Docker maps the deployment account to namespace UID/GID 0.
    # shellcheck disable=SC2016
    docker run --rm --user 0:0 --entrypoint sh \
        -e "DEPLOY_UID=${PC_DEPLOY_UID}" -e "DEPLOY_GID=${PC_DEPLOY_GID}" \
        -v "${data_root}:/data" composer:2 -eu -c '
        scope="$1"
        if [ ! -f /data/app/code/.peoplecine-web-gid ] || \
            [ "$(cat /data/app/code/.peoplecine-web-gid)" != "$DEPLOY_GID" ]; then
            scope=all
        fi
        paths="/data/app/code/bootstrap/cache /data/app/code/storage /data/bootstrap/sqlite"
        if [ "$scope" = all ]; then
            paths="$paths /data/legacy/wboard"
        fi
        for path in $paths; do
            [ ! -L "$path" ] || { echo "Refusing a symlink writable root: $path" >&2; exit 1; }
        done
        mkdir -p /data/app/code/storage/app/private \
            /data/app/code/storage/framework/cache \
            /data/app/code/storage/framework/sessions \
            /data/app/code/storage/framework/views /data/app/code/storage/logs
        if [ "$scope" = all ]; then
            mkdir -p /data/legacy/wboard/icons /data/legacy/wboard/uploads /data/legacy/wboard/picpost
        fi
        for path in $paths; do
            mkdir -p "$path"
            find "$path" -xdev -type d -exec chown "33:$DEPLOY_GID" {} +
            find "$path" -xdev -type d -exec chmod 2775 {} +
            find "$path" -xdev -type f -exec chown "33:$DEPLOY_GID" {} +
            find "$path" -xdev -type f -exec chmod 664 {} +
        done
        [ ! -L /data/app/code/.peoplecine-web-gid ] || { echo "Refusing a symlink group marker" >&2; exit 1; }
        printf "%s\n" "$DEPLOY_GID" > /data/app/code/.peoplecine-web-gid
        chown "$DEPLOY_UID:$DEPLOY_GID" /data/app/code/.peoplecine-web-gid
        chmod 644 /data/app/code/.peoplecine-web-gid
        ' sh "${scope}" ||
        pc_abort "Container-side permission setup failed. Check Docker access and the data directory; see deploy/README.md."
}

pc_wait_for_database() {
    local attempt
    for ((attempt = 1; attempt <= 60; attempt++)); do
        # Expand credentials inside the database container, never on the host.
        # shellcheck disable=SC2016
        if pc_compose exec -T db sh -ec \
            'MYSQL_PWD="$MARIADB_ROOT_PASSWORD" mariadb-admin ping -h127.0.0.1 -uroot --silent' >/dev/null 2>&1; then
            return 0
        fi
        sleep 2
    done
    pc_abort "MariaDB did not become ready within 120 seconds. Check docker compose logs db; no import was attempted."
}

pc_database_table_count() {
    local count
    # shellcheck disable=SC2016
    count="$(pc_compose exec -T db sh -ec \
        'MYSQL_PWD="$MARIADB_ROOT_PASSWORD" mariadb --user=root --batch --skip-column-names "$MARIADB_DATABASE" --execute="SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = DATABASE()"')" ||
        pc_abort "Cannot inspect the existing database; refusing to import."
    count="${count//$'\r'/}"
    [[ "${count}" =~ ^[0-9]+$ ]] || pc_abort "Unexpected database table count; refusing to import."
    printf '%s\n' "${count}"
}

pc_laravel_maintenance() {
    pc_compose exec -T app php artisan config:clear
    pc_compose exec -T app php artisan package:discover --ansi
    pc_compose exec -T app php artisan migrate --force
    pc_compose exec -T app php artisan optimize:clear
    pc_compose exec -T app php artisan optimize
}
