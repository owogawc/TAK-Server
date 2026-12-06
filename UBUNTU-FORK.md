# Ubuntu 24.04 and 26.04 fork

This branch is TAK Server 5.7-RELEASE-14 with one change: the Ubuntu package
installs from Ubuntu's own repositories on 24.04 and 26.04.

## The problem

The upstream `.deb` depends on `postgresql-15` and `postgresql-15-postgis-3`, and
its database setup script looks only in the PostgreSQL 15 directories. No Ubuntu
release ships PostgreSQL 15:

| Ubuntu | PostgreSQL in the release |
| --- | --- |
| 22.04 | 14 |
| 24.04 | 16 |
| 26.04 | 18 |

On a plain 24.04 or 26.04 system `apt install ./takserver_*.deb` stops with
`Depends: postgresql-15 but it is not installable`. The upstream package does
install on both releases once the PostgreSQL project's repository
(apt.postgresql.org) is added, because that repository carries version 15.

## The change

Four files:

- `src/takserver-package/build.gradle`, `src/takserver-package/takserver/build.gradle`
  and `src/takserver-package/database/build.gradle`: the `.deb` dependency accepts
  PostgreSQL 15, 16, 17 or 18, each with its matching PostGIS package.
- `src/takserver-schemamanager/scripts/takserver-setup-db.sh`: on a Debian or
  Ubuntu host the script sets up the PostgreSQL cluster that owns port 5432,
  whatever its version, and stops with a message if that version is older
  than 15 or no cluster is on that port. The RPM and Docker paths are unchanged.

## What was tested

Each row is a fresh container running systemd. The test installed the package,
let it create the database, generated certificates, started the server, called
`/Marti/api/version` with the admin certificate, sent one position report to the
TLS streaming port (8089) with a client certificate and read it back from the
`cot_router` table.

| Package | Ubuntu | PostgreSQL / PostGIS | Result |
| --- | --- | --- | --- |
| This fork | 24.04 | 16.15 / 3.4 | pass |
| This fork | 26.04 | 18.6 / 3.6 | pass |
| Upstream + apt.postgresql.org | 24.04 | 15.20 / 3.7 | pass |
| Upstream + apt.postgresql.org | 26.04 | 15.20 / 3.7 | pass |
| Upstream, no extra repository | 24.04, 26.04 | none | does not install |

Not tested: PostgreSQL 17, upgrading an existing PostgreSQL 15 database to a
newer version, a real ATAK, iTAK or WinTAK client, WebTAK, data packages,
missions, federation, and the RPM and Docker builds. On PostgreSQL 18 the bundled
Flyway warns that the database is newer than it was tested against; all 94
migrations applied.

## Building the package

The build needs Java 17 and the `patch` tool. Three things got in the way of a
build from a fresh clone, none of them related to Ubuntu:

1. The build reads its version from `git describe`, which ignores the
   lightweight release tags. Re-create the release tag as an annotated tag in
   your clone: `git tag -f -a 5.7-RELEASE-14 -m build 5.7-RELEASE-14^{}`.
2. `eclipse-temurin:17-jdk-jammy` has no `patch`; install it in the build image.
3. The web admin page fails its lint step on a drifted dependency. Set
   `DISABLE_ESLINT_PLUGIN=true` for the build.

```
cd src
DISABLE_ESLINT_PLUGIN=true ./gradlew :takserver-package:takserver:buildDeb -x test
```

The package is written to `src/takserver-package/takserver/build/distributions/`.

## Installing

```
sudo apt install ./takserver_5.7-RELEASE14_all.deb
```

Then follow the upstream configuration guide in `src/docs` for certificates and
the first admin account. The server sizes its Java heaps from the machine's
memory; upstream's stated minimum is 4 cores and 8 GB.
