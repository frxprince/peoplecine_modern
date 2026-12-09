#!/usr/bin/env bash
set -euo pipefail
umask 0022

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DATA_ROOT="${PROJECT_ROOT}/peoplecine_data"
APP_SOURCE="${PROJECT_ROOT}/modern-app"
APP_RUNTIME="${DATA_ROOT}/app/code"
ENV_FILE="${DATA_ROOT}/config/peoplecine.env"
COMPOSE_FILE="${PROJECT_ROOT}/deploy/docker-compose.production.yml"
PHP_UPLOADS_INI="${PROJECT_ROOT}/deploy/php/uploads.ini"

source "${PROJECT_ROOT}/deploy/lib/docker-common.sh"

main() {
    pc_docker_preflight
    for file in "${COMPOSE_FILE}" \
        "${APP_SOURCE}/composer.json" "${APP_SOURCE}/composer.lock"; do
        [[ -f "${file}" ]] || pc_abort "Required file not found: ${file}"
    done
    pc_prepare_deployment_directories
    [[ -f "${ENV_FILE}" ]] || pc_abort "Required file not found: ${ENV_FILE}"
    mkdir -p "${APP_RUNTIME}" "${DATA_ROOT}/bootstrap/sqlite" \
        "${DATA_ROOT}/legacy/wboard" "${DATA_ROOT}/mariadb/data" \
        "${PROJECT_ROOT}/peoplecine/public_html/wboard" "$(dirname "${PHP_UPLOADS_INI}")"
    [[ ! -d "${PHP_UPLOADS_INI}" ]] || pc_abort "PHP configuration path is a directory: ${PHP_UPLOADS_INI}"
    if [[ ! -e "${PHP_UPLOADS_INI}" ]]; then
        printf '%s\n' 'upload_max_filesize=16M' 'post_max_size=32M' \
            'max_file_uploads=20' 'memory_limit=512M' \
            'session.upload_progress.enabled=0' > "${PHP_UPLOADS_INI}"
    fi

    pc_sync_app
    pc_prepare_web_permissions runtime
    pc_install_dependencies
    pc_compose up -d --build db app
    pc_wait_for_database
    pc_laravel_maintenance

    echo
    echo "PeopleCine rebuild complete. Existing database and uploads were preserved."
    echo "Website: http://localhost:7000"
    echo "Hard refresh the browser if CSS or JS changed."
}

main "$@"
