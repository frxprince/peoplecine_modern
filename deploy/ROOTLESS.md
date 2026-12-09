# Rootless Docker deployment (Ubuntu)

**Optional only:** to use your existing normal Docker daemon without `sudo`,
follow [README.md](README.md) instead. No rootless setup or migration is needed.

The installer, `rebuild.sh`, and data-permission script support a **rootless
Docker daemon**. Merely running ordinary Docker without `sudo` (for example,
through the `docker` group) is not rootless Docker.

The scripts detect the selected daemon. Set `PEOPLECINE_DOCKER_MODE=rootless`
to require rootless mode and stop before modifying deployment files if the
wrong daemon is selected. The default, `auto`, also supports existing rootful
installations. The scripts never change Docker contexts or stop another daemon.

## One-time Docker setup

Follow Docker's [rootless installation instructions](https://docs.docker.com/engine/security/rootless/).
Ubuntu needs `uidmap`, subordinate UID/GID ranges, Docker's rootless extras,
the Compose plugin, and `rsync`. Installing these prerequisites and enabling
lingering can require an administrator **once**. No `sudo` is used for normal
PeopleCine installation or updates afterwards.

With the prerequisites installed, sign in as the deployment account (`ohm`),
not root, and run:

```bash
dockerd-rootless-setuptool.sh install
systemctl --user enable --now docker
docker context use rootless
docker info
```

Check that Docker's **Security Options** includes `rootless`. For unattended
startup after reboot, an administrator should run once:

```bash
sudo loginctl enable-linger ohm
```

If `DOCKER_HOST` or `DOCKER_CONTEXT` is already exported, check that it selects
the intended rootless daemon; it can override the active context. The setup
tool may ask you to deal with an existing rootful daemon. Do not disable a
production daemon until you have planned and backed up its migration.

## Fresh installation

Run from your user-owned checkout. Keep the checkout and `peoplecine_data`
on a local Linux filesystem, not an NFS share.

```bash
cd /home/ohm/peoplecine_modern
export PEOPLECINE_DOCKER_MODE=rootless
export SQLITE_SOURCE_PATH=/absolute/path/to/peoplecine-modern.sqlite
export LEGACY_WBOARD_SOURCE=/home/ohm/peoplecine_modern/old_website/wboard
bash deploy/install_peoplecine_docker.sh
```

If intentionally creating a completely new website with no imported members
or topics, use `PEOPLECINE_IMPORT_SQLITE=never` instead of providing a snapshot.

Existing environment settings and existing copied media/snapshots are kept.
SQLite is imported only when the MariaDB database has **zero tables**.
The importer itself truncates target tables, so it is never invoked on an
existing schema. A failed/partial import must be reviewed and recovered from
backup deliberately; rerunning the installer will not erase it automatically.

Set the real HTTPS `APP_URL` and mail settings in
`peoplecine_data/config/peoplecine.env`, then run the rebuild command below.
The website remains on port **7000**; MariaDB remains on **127.0.0.1:7010**
unless its existing environment settings specify otherwise. Both host ports
work without privileged-port configuration.

## Updates after git pull

```bash
cd /home/ohm/peoplecine_modern
git pull --ff-only
PEOPLECINE_DOCKER_MODE=rootless bash rebuild.sh
```

The rebuild preserves the database, uploads, all Laravel storage, the
environment file, and cached runtime directories during code synchronization.
It reconciles Composer dependencies, rebuilds containers, runs additive Laravel
migrations, and refreshes Laravel caches. It does not run a SQLite import.

To repair web upload/cache permissions after copying more media:

```bash
PEOPLECINE_DOCKER_MODE=rootless bash deploy/prepare_peoplecine_data_permissions.sh
```

Permissions are applied **inside** Docker's user namespace. PHP continues to
run requests as `www-data`, not root. Writable web directories use container
owner `33:0`, setgid, and a group-writable umask. Container group 0 maps to
the deployment user's host group in rootless mode. MariaDB's official
entrypoint manages its own database-file ownership. Do not use host
`chown -R 33:33`, `chown -R 999:999`, or `chmod -R 777` on rootless data.
The environment file remains private (mode `600`).

## Existing rootful production installation

**Changing the Docker context is not an in-place data migration.** Rootful and
rootless Docker have separate containers/images, and different UID mappings.
Do not run two MariaDB containers against the same data directory, and do not
start the rootless stack while the old stack is still using ports 7000/7010.

1. Schedule maintenance and stop website writes. Make a consistent MariaDB SQL
   dump through the existing database container. Back up uploaded media, PDFs,
   application storage, and the environment file. Test the backups.
2. Stop the old stack using its original Docker context. Do not delete its
   containers, database directory, or backups until recovery has been verified.
3. Prepare a separate user-owned checkout/data directory for rootless Docker.
   Copy media/storage/configuration from the backup, **not the raw MariaDB data
   directory**. An administrator may need to make old root-owned backups
   readable to `ohm`; the scripts deliberately do not run `sudo` for you.
4. Use the rootless context and install with
   `PEOPLECINE_DOCKER_MODE=rootless PEOPLECINE_IMPORT_SQLITE=never`. Stop the new
   app while restoring the SQL dump into its new MariaDB container. Keep the
   original `APP_KEY` and matching database credentials from your backup.
5. Run `PEOPLECINE_DOCKER_MODE=rootless bash rebuild.sh`, verify accounts,
   topics, images, PDFs, and posting, then resume traffic. Keep the old backup
   for rollback. SQL dumps, rather than live raw MariaDB directory copies, are
   also the recommended database backup method afterwards.

For an existing rootful server that is **not** being migrated, ordinary
`bash rebuild.sh` keeps using its existing daemon. To reject accidental context
changes in that case, set `PEOPLECINE_DOCKER_MODE=rootful`.

## Checks

```bash
docker info
docker compose -f deploy/docker-compose.production.yml \
  --env-file peoplecine_data/config/peoplecine.env ps
bash deploy/tests/rootless-deployment.sh
```

The regression tests mock Docker and use disposable temporary fixtures; they
do not start containers or modify a live database. A real Ubuntu rootless
deployment still needs to be verified on the target server.

References: [Docker rootless mode](https://docs.docker.com/engine/security/rootless/),
[UID/GID mapping](https://docs.docker.com/engine/security/rootless/uid-gid-mapping/),
[daemon startup, contexts, and ports](https://docs.docker.com/engine/security/rootless/tips/).
