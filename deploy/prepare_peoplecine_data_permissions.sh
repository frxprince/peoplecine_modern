#!/usr/bin/env bash
set -euo pipefail

DEPLOY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${DEPLOY_DIR}/.." && pwd)"
DATA_ROOT="${1:-${PROJECT_ROOT}/peoplecine_data}"

source "${DEPLOY_DIR}/lib/docker-common.sh"
[[ "$#" -le 1 ]] || pc_abort "Usage: bash $0 [/absolute/path/to/peoplecine_data]. Host UID/GID overrides are no longer used."
pc_docker_preflight
[[ -d "${DATA_ROOT}" ]] || pc_abort "Data directory not found: ${DATA_ROOT}"
DATA_ROOT="$(cd "${DATA_ROOT}" && pwd)"

pc_prepare_deployment_directories
pc_prepare_web_permissions all "${DATA_ROOT}"
if [[ -f "${DATA_ROOT}/config/peoplecine.env" ]]; then
    chmod 600 "${DATA_ROOT}/config/peoplecine.env"
fi

echo "Code/configuration belong to the deployment account; web files share its group."
echo "MariaDB ownership is managed by the official MariaDB entrypoint, not host chown."
echo "Do not recursively chown raw MariaDB files; use SQL dumps for database backups."
