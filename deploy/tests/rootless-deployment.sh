#!/usr/bin/env bash
set -euo pipefail

DEPLOY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REAL_RSYNC="$(command -v rsync || true)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "${TEST_ROOT}"' EXIT
mkdir -p "${TEST_ROOT}/bin"
export TEST_DOCKER_LOG="${TEST_ROOT}/docker.log"
export TEST_RSYNC_LOG="${TEST_ROOT}/rsync.log"
export FAKE_UID=1000 FAKE_ROOTLESS=1 FAKE_TABLE_COUNT=25

cat > "${TEST_ROOT}/bin/id" <<'SH'
#!/usr/bin/env bash
case "$1" in
    -u|-g) echo "${FAKE_UID:-1000}" ;;
    -un) echo ohm ;;
    *) exit 1 ;;
esac
SH
cat > "${TEST_ROOT}/bin/docker" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${TEST_DOCKER_LOG}"
if [[ "$1" == info ]]; then
    [[ "${FAKE_UNAVAILABLE:-0}" == 0 ]] || exit 1
    if [[ "${FAKE_ROOTLESS}" == 1 ]]; then
        echo '["name=seccomp,profile=builtin","name=rootless"]'
    else
        echo '["name=seccomp,profile=builtin"]'
    fi
elif [[ "$*" == *'information_schema.tables'* ]]; then
    [[ "${FAKE_COUNT_ERROR:-0}" == 0 ]] || exit 1
    printf '%s\n' "${FAKE_TABLE_COUNT}"
elif [[ "$*" == *'mariadb-admin ping'* && "${FAKE_PING_FAIL:-0}" == 1 ]]; then
    exit 1
fi
SH
cat > "${TEST_ROOT}/bin/rsync" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${TEST_RSYNC_LOG}"
target="${@: -1}"
source="${@: -2:1}"
mkdir -p "$target"
for name in composer.json composer.lock; do
    [[ ! -f "$source/$name" ]] || cp "$source/$name" "$target/$name"
done
SH
chmod +x "${TEST_ROOT}/bin/"*
export PATH="${TEST_ROOT}/bin:${PATH}"
export PEOPLECINE_DOCKER_MODE=rootless
# shellcheck source=../lib/docker-common.sh
source "${DEPLOY_DIR}/lib/docker-common.sh"

passes=0
pass() { passes=$((passes + 1)); echo "PASS: $*"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
expect_failure() {
    local message="$1"
    shift
    if ( "$@" ) >"${TEST_ROOT}/failure.log" 2>&1; then
        fail "Unexpected success: ${message}"
    fi
    grep -Fq "${message}" "${TEST_ROOT}/failure.log" || {
        cat "${TEST_ROOT}/failure.log" >&2
        fail "Missing error: ${message}"
    }
    pass "${message}"
}

pc_docker_preflight >/dev/null
[[ "${PC_DOCKER_ROOTLESS}" == 1 ]] || fail 'Rootless detection'
pass 'Rootless daemon detected for ordinary account'

export FAKE_ROOTLESS=0
expect_failure 'NOT rootless' pc_docker_preflight
export PEOPLECINE_DOCKER_MODE=auto
pc_docker_preflight >/dev/null
[[ "${PC_DOCKER_ROOTLESS}" == 0 ]] || fail 'Rootful compatibility'
[[ "${PC_DEPLOY_UID}:${PC_DEPLOY_GID}" == 1000:1000 ]] || fail 'Rootful deployment ownership'
pass 'Auto mode preserves rootful compatibility'

export PEOPLECINE_DOCKER_MODE=rootless FAKE_ROOTLESS=1 FAKE_UID=0
expect_failure 'without sudo' pc_docker_preflight
export PEOPLECINE_DOCKER_MODE=auto
expect_failure 'Do not use sudo' pc_docker_preflight
export PEOPLECINE_DOCKER_MODE=rootful FAKE_UID=1000
expect_failure 'not rootful' pc_docker_preflight
export PEOPLECINE_DOCKER_MODE=invalid
expect_failure 'must be auto, rootless, or rootful' pc_docker_preflight
export PEOPLECINE_DOCKER_MODE=rootless FAKE_UNAVAILABLE=1
expect_failure 'Cannot reach Docker' pc_docker_preflight
export FAKE_UNAVAILABLE=0
pc_docker_preflight >/dev/null

APP_RUNTIME="${TEST_ROOT}/runtime"
mkdir -p "${APP_RUNTIME}"
pc_install_dependencies >/dev/null
grep -Fq 'run --rm --user 0:0' "${TEST_DOCKER_LOG}" || fail 'Rootless Composer mapping'
pass 'Rootless Composer uses namespace root (host deployment user)'
: > "${TEST_DOCKER_LOG}"
PC_DOCKER_ROOTLESS=0
pc_install_dependencies >/dev/null
grep -Fq 'run --rm --user 1000:1000' "${TEST_DOCKER_LOG}" || fail 'Rootful Composer mapping'
pass 'Rootful Composer uses caller UID/GID'

COMPOSE_FILE=/test/compose.yml ENV_FILE=/test/peoplecine.env
[[ "$(pc_database_table_count)" == 25 ]] || fail 'Existing database detection'
pass 'Existing schema table count read'
export FAKE_TABLE_COUNT=broken
expect_failure 'Unexpected database table count' pc_database_table_count
export FAKE_COUNT_ERROR=1
expect_failure 'Cannot inspect the existing database' pc_database_table_count
export FAKE_COUNT_ERROR=0 FAKE_TABLE_COUNT=25
export FAKE_PING_FAIL=1
# Called indirectly by pc_wait_for_database to keep timeout tests immediate.
# shellcheck disable=SC2317
sleep() { :; }
expect_failure 'MariaDB did not become ready' pc_wait_for_database
unset -f sleep
export FAKE_PING_FAIL=0

fixture() {
    local name="$1"
    FIXTURE="${TEST_ROOT}/${name}"
    mkdir -p "${FIXTURE}/deploy/lib" "${FIXTURE}/modern-app" \
        "${FIXTURE}/peoplecine_data/config" "${FIXTURE}/peoplecine_data/app/code/storage"
    cp "${DEPLOY_DIR}/install_peoplecine_docker.sh" "${FIXTURE}/deploy/"
    cp "${DEPLOY_DIR}/lib/docker-common.sh" "${FIXTURE}/deploy/lib/"
    cp "${DEPLOY_DIR}/../rebuild.sh" "${FIXTURE}/"
    printf '{}\n' > "${FIXTURE}/modern-app/composer.json"
    printf '{}\n' > "${FIXTURE}/modern-app/composer.lock"
    printf 'services: {}\n' > "${FIXTURE}/deploy/docker-compose.production.yml"
    printf '%s\n' 'APP_KEY=' 'DB_PASSWORD=GENERATED_BY_INSTALLER' \
        'MARIADB_PASSWORD=GENERATED_BY_INSTALLER' \
        'MARIADB_ROOT_PASSWORD=GENERATED_BY_INSTALLER' > "${FIXTURE}/deploy/env.production.example"
    printf '%s\n' 'APP_KEY=keep-this-key' 'DB_PASSWORD=keep-this-password' \
        'MARIADB_ROOT_PASSWORD=keep-root-password' > "${FIXTURE}/peoplecine_data/config/peoplecine.env"
    printf 'keep uploaded data\n' > "${FIXTURE}/peoplecine_data/app/code/storage/sentinel"
    cp "${FIXTURE}/peoplecine_data/config/peoplecine.env" "${FIXTURE}/original.env"
    : > "${TEST_DOCKER_LOG}"
    : > "${TEST_RSYNC_LOG}"
}

fixture existing
bash "${FIXTURE}/deploy/install_peoplecine_docker.sh" > "${TEST_ROOT}/install.log"
if grep -Fq 'peoplecine:migrate-sqlite' "${TEST_DOCKER_LOG}"; then
    fail 'Installer imported into existing database'
fi
cmp "${FIXTURE}/original.env" "${FIXTURE}/peoplecine_data/config/peoplecine.env" || fail 'Environment overwritten'
grep -Fq 'keep uploaded data' "${FIXTURE}/peoplecine_data/app/code/storage/sentinel" || fail 'Storage lost'
pass 'Installer preserves existing database, credentials, and storage without requiring SQLite'
for exclusion in '--exclude storage/' '--exclude vendor/' '--exclude bootstrap/cache/' '--exclude .env'; do
    grep -Fq -- "$exclusion" "${TEST_RSYNC_LOG}" || fail "Missing preservation rule: $exclusion"
done
pass 'Code sync protects runtime storage, cache, vendor, and environment'
[[ "$(stat -c %a "${FIXTURE}/peoplecine_data/config/peoplecine.env")" == 600 ]] || fail 'Environment mode'
pass 'Environment file remains private'

fixture empty-no-snapshot
export FAKE_TABLE_COUNT=0
expect_failure 'The database is empty' bash "${FIXTURE}/deploy/install_peoplecine_docker.sh"
if grep -Fq 'peoplecine:migrate-sqlite' "${TEST_DOCKER_LOG}"; then fail 'Import without snapshot'; fi
pass 'Missing snapshot never triggers import'

fixture empty-with-snapshot
mkdir -p "${FIXTURE}/peoplecine_data/bootstrap/sqlite"
printf 'test snapshot\n' > "${FIXTURE}/peoplecine_data/bootstrap/sqlite/peoplecine-modern.sqlite"
bash "${FIXTURE}/deploy/install_peoplecine_docker.sh" > "${TEST_ROOT}/install.log"
grep -Fq 'peoplecine:migrate-sqlite-to-mariadb --fresh' "${TEST_DOCKER_LOG}" || fail 'Empty schema not imported'
pass 'SQLite import allowed only for confirmed empty schema with snapshot'

fixture empty-intentional
PEOPLECINE_IMPORT_SQLITE=never bash "${FIXTURE}/deploy/install_peoplecine_docker.sh" > "${TEST_ROOT}/install.log"
if grep -Fq 'peoplecine:migrate-sqlite' "${TEST_DOCKER_LOG}"; then fail 'Unexpected import'; fi
grep -Fq 'artisan migrate --force' "${TEST_DOCKER_LOG}" || fail 'New schema not migrated'
pass 'Intentional empty website uses additive migrations without SQLite'

fixture rebuild
export FAKE_TABLE_COUNT=25
bash "${FIXTURE}/rebuild.sh" > "${TEST_ROOT}/rebuild.log"
if grep -Fq -- '--fresh' "${TEST_DOCKER_LOG}"; then fail 'Destructive rebuild'; fi
grep -Fq 'artisan migrate --force' "${TEST_DOCKER_LOG}" || fail 'Missing migrations'
pass 'Rootless rebuild never imports or resets database'

fixture first-install
rm "${FIXTURE}/peoplecine_data/config/peoplecine.env"
PEOPLECINE_IMPORT_SQLITE=never bash "${FIXTURE}/deploy/install_peoplecine_docker.sh" > "${TEST_ROOT}/install.log"
if grep -Fq 'GENERATED_BY_INSTALLER' "${FIXTURE}/peoplecine_data/config/peoplecine.env"; then
    fail 'Uninitialized database passwords'
fi
grep -Eq '^APP_KEY=base64:.+' "${FIXTURE}/peoplecine_data/config/peoplecine.env" || fail 'Missing application key'
pass 'Fresh install generates database secrets and application key'

fixture normal-docker-install
export FAKE_ROOTLESS=0
(
    unset PEOPLECINE_DOCKER_MODE
    bash "${FIXTURE}/deploy/install_peoplecine_docker.sh" > "${TEST_ROOT}/normal-install.log"
)
grep -Fq 'no sudo or rootless setup required' "${TEST_ROOT}/normal-install.log" || fail 'Normal Docker message'
grep -Fq -- '-e DEPLOY_UID=1000 -e DEPLOY_GID=1000' "${TEST_DOCKER_LOG}" || fail 'Host ownership not passed to helper'
grep -Fq -- 'run --rm --user 1000:1000' "${TEST_DOCKER_LOG}" || fail 'Composer did not use normal account'
if grep -Eq 'context use|peoplecine:migrate-sqlite' "${TEST_DOCKER_LOG}"; then fail 'Unexpected daemon/data migration'; fi
pass 'Default installer uses normal Docker without sudo or migration'

fixture normal-docker-rebuild
(
    unset PEOPLECINE_DOCKER_MODE
    bash "${FIXTURE}/rebuild.sh" > "${TEST_ROOT}/normal-rebuild.log"
)
grep -Fq -- '-e DEPLOY_UID=1000 -e DEPLOY_GID=1000' "${TEST_DOCKER_LOG}" || fail 'Rebuild owner mapping'
if grep -Eq -- '--fresh|context use' "${TEST_DOCKER_LOG}"; then fail 'Unsafe normal rebuild'; fi
pass 'Default rebuild uses normal Docker and repairs deployment-user ownership'
export PEOPLECINE_DOCKER_MODE=rootless

fixture wrong-daemon
export FAKE_ROOTLESS=0
expect_failure 'NOT rootless' bash "${FIXTURE}/deploy/install_peoplecine_docker.sh"
[[ ! -d "${FIXTURE}/peoplecine_data/mariadb" ]] || fail 'Wrong daemon changed deployment'
pass 'Wrong daemon rejected before deployment mutation'

if [[ -n "${REAL_RSYNC}" ]]; then
    (
        rsync() { "${REAL_RSYNC}" "$@"; }
        APP_SOURCE="${TEST_ROOT}/rsync-source"
        APP_RUNTIME="${TEST_ROOT}/rsync-runtime"
        mkdir -p "${APP_SOURCE}" "${APP_RUNTIME}/storage" \
            "${APP_RUNTIME}/bootstrap/cache" "${APP_RUNTIME}/vendor"
        printf 'new code\n' > "${APP_SOURCE}/code.php"
        printf 'obsolete code\n' > "${APP_RUNTIME}/obsolete.php"
        for file in storage/upload.jpg bootstrap/cache/keep.php vendor/autoload.php .env; do
            printf 'keep\n' > "${APP_RUNTIME}/${file}"
        done
        pc_sync_app >/dev/null
        [[ -f "${APP_RUNTIME}/code.php" && ! -e "${APP_RUNTIME}/obsolete.php" ]] || fail 'Real rsync code update'
        for file in storage/upload.jpg bootstrap/cache/keep.php vendor/autoload.php .env; do
            grep -Fxq keep "${APP_RUNTIME}/${file}" || fail "Real rsync deleted ${file}"
        done
    )
    pass 'Real rsync updates code and preserves runtime-only files'
fi

echo "${passes} deployment regression checks passed."
