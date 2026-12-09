# Deploy as your Linux user, without sudo

Use your **existing, normal Docker daemon**. You do not need rootless Docker,
a different Docker context, or a database/container migration.

## Docker access (one-time prerequisite)

Sign in as the deployment user (`ohm`) and check:

```bash
docker info
docker compose version
```

If these already work without `sudo`, no Docker permission changes are needed.
If Docker reports permission denied on its socket, ask an administrator to run
once (replace `ohm` if needed):

```bash
sudo usermod -aG docker ohm
```

Log out of SSH completely, log back in, and run `docker info` again. If the
`docker` group does not exist, the administrator should create it first.
Docker group access grants **root-equivalent control of the host**, even
though deployment commands do not use `sudo`. Do not make the Docker socket
world-writable. See Docker's [official Linux post-installation guide](https://docs.docker.com/engine/install/linux-postinstall/).

Install Docker, the Compose plugin, and `rsync` beforehand. Installing system
packages may still require an administrator once. Keep the Git checkout
writable by your deployment user.

## Existing installation: update

```bash
cd /home/ohm/peoplecine_modern
unset PEOPLECINE_DOCKER_MODE
git pull --ff-only
bash rebuild.sh
```

The `unset` removes any earlier instruction to require rootless Docker. The
default `auto` mode uses the currently selected daemon without changing it.
To explicitly require your normal daemon, you can instead run
`PEOPLECINE_DOCKER_MODE=rootful bash rebuild.sh`.

No SQLite import or database reset runs during rebuild. Existing uploads,
Laravel storage, and environment settings are preserved.

## First installation

```bash
cd /home/ohm/peoplecine_modern
unset PEOPLECINE_DOCKER_MODE
export SQLITE_SOURCE_PATH=/absolute/path/to/peoplecine-modern.sqlite
export LEGACY_WBOARD_SOURCE=/home/ohm/peoplecine_modern/old_website/wboard
bash deploy/install_peoplecine_docker.sh
```

SQLite is required only to import an existing website into a database with zero
tables. Use `PEOPLECINE_IMPORT_SQLITE=never` for an intentionally empty website.
An existing MariaDB schema is never automatically overwritten or reimported.

## File permissions

The scripts use short-lived helper containers to prepare only `peoplecine_data`
without calling host `sudo`. This also repairs code/vendor/config ownership
left by earlier sudo deployments, so Composer and code synchronization can
run as the deployment account. Raw MariaDB files are not recursively changed;
MariaDB's own entrypoint manages their ownership.

Writable web files belong to PHP's `www-data` user, with the deployment user's
group and setgid directories. The recorded group is kept across app restarts.
The environment file remains mode `600` and belongs to the deployment user.
Do not recursively chown the entire data tree to the deployment user, since
MariaDB needs its own file ownership. Back up the database with a SQL dump.

After manually copying extra media, repair permissions without sudo:

```bash
bash deploy/prepare_peoplecine_data_permissions.sh
```

The scripts do not change your Docker context, create another daemon, or
modify Docker socket permissions. Ports remain 7000 (web) and 7010 (MariaDB,
loopback-only by default). Optional rootless-daemon instructions are separate
in [ROOTLESS.md](ROOTLESS.md); they are not required for this deployment.
