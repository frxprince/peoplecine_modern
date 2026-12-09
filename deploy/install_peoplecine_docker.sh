#!/usr/bin/env bash
set -euo pipefail
umask 0022

DEPLOY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${DEPLOY_DIR}/.." && pwd)"
DATA_ROOT="${PROJECT_ROOT}/peoplecine_data"
APP_SOURCE="${PROJECT_ROOT}/modern-app"
APP_RUNTIME="${DATA_ROOT}/app/code"
ENV_TEMPLATE="${DEPLOY_DIR}/env.production.example"
ENV_FILE="${DATA_ROOT}/config/peoplecine.env"
COMPOSE_FILE="${DEPLOY_DIR}/docker-compose.production.yml"
PHP_UPLOADS_INI="${DEPLOY_DIR}/php/uploads.ini"

source "${DEPLOY_DIR}/lib/docker-common.sh"
pc_docker_preflight
command -v rsync >/dev/null 2>&1 || pc_abort "Install rsync before running this script."
for file in "${COMPOSE_FILE}" "${ENV_TEMPLATE}" \
    "${APP_SOURCE}/composer.json" "${APP_SOURCE}/composer.lock"; do
    [[ -f "${file}" ]] || pc_abort "Required file not found: ${file}"
done

SQLITE_SOURCE_PATH="${SQLITE_SOURCE_PATH:-${PROJECT_ROOT}/peoplecine-modern.sqlite}"
IMPORT_SQLITE="${PEOPLECINE_IMPORT_SQLITE:-auto}"
case "${IMPORT_SQLITE}" in
    auto|never) ;;
    *) pc_abort "PEOPLECINE_IMPORT_SQLITE must be auto or never." ;;
esac

ensure_directory() {
    local path="$1"
    [[ ! -e "${path}" || -d "${path}" ]] || pc_abort "Path is not a directory: ${path}"
    mkdir -p "${path}"
}

copy_file_if_missing() {
    local source="$1" target="$2"
    [[ ! -d "${target}" ]] || pc_abort "Path is not a file: ${target}"
    if [[ -e "${target}" ]]; then
        echo "Skipping existing file: ${target}"
        return 0
    fi
    cp "${source}" "${target}"
}

copy_tree_preserving_existing() {
    local source="$1" target="$2"
    [[ -d "${source}" ]] || pc_abort "Legacy source directory not found: ${source}"
    ensure_directory "${target}"
    rsync -rlt --ignore-existing --omit-dir-times "${source}/" "${target}/"
}

generate_secret() {
    if command -v openssl >/dev/null 2>&1; then
        openssl rand -hex 24
    else
        od -An -N24 -tx1 /dev/urandom | tr -d ' \n'
    fi
}

replace_env_value() {
    sed -i.bak "s#^${1}=.*#${1}=${2}#" "${ENV_FILE}"
    rm -f "${ENV_FILE}.bak"
}

pc_prepare_deployment_directories
for directory in \
    "${APP_RUNTIME}" "${DATA_ROOT}/bootstrap/sqlite" "${DATA_ROOT}/config" \
    "${DATA_ROOT}/legacy/wboard" "${DATA_ROOT}/mariadb/data" \
    "${PROJECT_ROOT}/peoplecine/public_html/wboard" "${DEPLOY_DIR}/php"; do
    ensure_directory "${directory}"
done

[[ ! -d "${PHP_UPLOADS_INI}" ]] || pc_abort "PHP configuration path is a directory: ${PHP_UPLOADS_INI}"
if [[ ! -e "${PHP_UPLOADS_INI}" ]]; then
    printf '%s\n' 'upload_max_filesize=16M' 'post_max_size=32M' \
        'max_file_uploads=20' 'memory_limit=512M' \
        'session.upload_progress.enabled=0' > "${PHP_UPLOADS_INI}"
fi

pc_sync_app
pc_prepare_web_permissions all

[[ ! -d "${ENV_FILE}" ]] || pc_abort "Environment path is a directory: ${ENV_FILE}"
if [[ ! -f "${ENV_FILE}" ]]; then
    cp "${ENV_TEMPLATE}" "${ENV_FILE}"
    chmod 600 "${ENV_FILE}"
    APPLICATION_DB_PASSWORD="$(generate_secret)"
    replace_env_value DB_PASSWORD "${APPLICATION_DB_PASSWORD}"
    replace_env_value MARIADB_PASSWORD "${APPLICATION_DB_PASSWORD}"
    replace_env_value MARIADB_ROOT_PASSWORD "$(generate_secret)"
fi
chmod 600 "${ENV_FILE}"

if grep -q '^APP_KEY=$' "${ENV_FILE}"; then
    APP_KEY_VALUE="base64:$(head -c 32 /dev/urandom | base64 | tr -d '\n')"
    replace_env_value APP_KEY "${APP_KEY_VALUE}"
fi

if [[ -f "${SQLITE_SOURCE_PATH}" ]]; then
    copy_file_if_missing "${SQLITE_SOURCE_PATH}" "${DATA_ROOT}/bootstrap/sqlite/peoplecine-modern.sqlite"
fi

if [[ -n "${LEGACY_WBOARD_SOURCE:-}" ]]; then
    copy_tree_preserving_existing "${LEGACY_WBOARD_SOURCE}" "${DATA_ROOT}/legacy/wboard"
else
    if [[ -n "${LEGACY_UPLOADS_SOURCE:-}" ]]; then
        copy_tree_preserving_existing "${LEGACY_UPLOADS_SOURCE}" "${DATA_ROOT}/legacy/wboard/uploads"
    fi
    if [[ -n "${LEGACY_ICONS_SOURCE:-}" ]]; then
        copy_tree_preserving_existing "${LEGACY_ICONS_SOURCE}" "${DATA_ROOT}/legacy/wboard/icons"
    fi
fi

if [[ -n "${LEGACY_WBOARD_SOURCE:-}${LEGACY_UPLOADS_SOURCE:-}${LEGACY_ICONS_SOURCE:-}" ]]; then
    pc_prepare_web_permissions all
fi
pc_install_dependencies
pc_compose up -d --build db
pc_wait_for_database

# Never run the import command against an existing schema: it truncates tables.
TABLE_COUNT="$(pc_database_table_count)"
SHOULD_IMPORT=false
if [[ "${TABLE_COUNT}" == 0 && "${IMPORT_SQLITE}" == auto ]]; then
    [[ -f "${DATA_ROOT}/bootstrap/sqlite/peoplecine-modern.sqlite" ]] ||
        pc_abort "The database is empty. Set SQLITE_SOURCE_PATH to your snapshot, or PEOPLECINE_IMPORT_SQLITE=never for a new empty website."
    SHOULD_IMPORT=true
elif [[ "${TABLE_COUNT}" != 0 ]]; then
    echo "Existing MariaDB schema found (${TABLE_COUNT} tables). Preserving it; SQLite import skipped."
fi

pc_compose up -d --build app
if [[ "${SHOULD_IMPORT}" == true ]]; then
    pc_compose exec -T app php artisan config:clear
    pc_compose exec -T app php artisan peoplecine:migrate-sqlite-to-mariadb \
        --fresh \
        --source=/var/www/peoplecine_data/bootstrap/sqlite/peoplecine-modern.sqlite \
        --source-connection=sqlite_source --target-connection=mariadb --chunk=1000
fi
pc_laravel_maintenance

echo
echo "PeopleCine is ready."
echo "Website: http://localhost:7000"
echo "MariaDB: 127.0.0.1:7010 (unless changed in the environment file)"
echo "Configuration and generated passwords: ${ENV_FILE}"
