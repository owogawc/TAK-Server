# TAK Server on Ubuntu 24.04 and 26.04

This branch is TAK Server 5.7-RELEASE-14 with one change: the Ubuntu package
installs from Ubuntu's own repositories on 24.04 and 26.04. It is an unofficial
fork and is not affiliated with the TAK Product Center.

## The problem

The upstream `.deb` depends on `postgresql-15` and `postgresql-15-postgis-3`, and
its database setup script looks only in the PostgreSQL 15 directories. No Ubuntu
LTS release ships PostgreSQL 15:

| Ubuntu | PostgreSQL in the release |
| --- | --- |
| 22.04 | 14 |
| 24.04 | 16 |
| 26.04 | 18 |

On a plain 24.04 or 26.04 system `apt install ./takserver_*.deb` stops with
`Depends: postgresql-15 but it is not installable`. The upstream package does
install on both releases once the PostgreSQL project's repository
(apt.postgresql.org) is added, because that repository carries version 15.

## Build and install

There is no prebuilt download; you build the `.deb` from this branch using
`git` and Docker (about 6 GB of disk, nothing installed on the host outside
Docker and `~/.cache/takserver-build`).

### 1. Build the package (10 to 15 minutes the first time)

```
git clone -b ubuntu-postgresql-15-to-18 https://github.com/owogawc/TAK-Server.git
cd TAK-Server
ubuntu-fork/build-deb.sh
```

The last lines name the package, about 580 MB:
`src/takserver-package/takserver/build/distributions/takserver_5.7-RELEASE14_all.deb`

### 2. Install it on Ubuntu 24.04 or 26.04

For a machine with at least 4 cores and 8 GB of memory. Copy the `.deb` to it
first if you built on another machine:

```
sudo apt update
sudo apt install ./takserver_5.7-RELEASE14_all.deb
```

The install creates the `cot` database on whichever PostgreSQL Ubuntu ships.
Next, make a certificate authority (`--ca-name` must be at least 5 characters),
a server certificate, and an admin certificate. Replace the state, city,
organization, unit, and server name (`takserver`) with your own:

```
cd /opt/tak/certs
sudo -u tak env STATE=XX CITY=XX ORGANIZATION=test ORGANIZATIONAL_UNIT=test ./makeRootCa.sh --ca-name takserver-ca
sudo -u tak env STATE=XX CITY=XX ORGANIZATION=test ORGANIZATIONAL_UNIT=test ./makeCert.sh server takserver
sudo -u tak env STATE=XX CITY=XX ORGANIZATION=test ORGANIZATIONAL_UNIT=test ./makeCert.sh client admin
```

Start the server and wait about 90 seconds:

```
sudo systemctl daemon-reload
sudo systemctl start takserver
```

Check that it answers, then make the admin certificate an administrator:

```
sudo curl -sk --cert /opt/tak/certs/files/admin.pem --key /opt/tak/certs/files/admin.key \
  --pass atakatak https://localhost:8443/Marti/api/version
sudo java -jar /opt/tak/utils/UserManager.jar certmod -A /opt/tak/certs/files/admin.pem
```

The first command prints the version followed by the branch it was built from:
`5.7-RELEASE-14-ubuntu-postgresql-15-to-18`. `atakatak` is the default password
on every certificate these scripts make.

Everything after this point is the same as upstream and was not tested for this
fork: importing `admin.p12` into a browser to open the admin page on port 8443,
making a certificate for each phone, and connecting ATAK, iTAK or WinTAK on port
8089. `/opt/tak/docs/TAK_Server_Configuration_Guide.pdf` (installed by the
package, also in `src/docs`) covers those steps.

## Optional: test in a throwaway container

If you have Podman and about 8 GB of free memory, `ubuntu-fork/test-install.sh`
runs those install steps in a fresh systemd container (about 10 minutes), sends
one position report through to the database, and prints `RESULT: PASS` or
`RESULT: FAIL`:

```
ubuntu-fork/test-install.sh 26.04 src/takserver-package/takserver/build/distributions/takserver_5.7-RELEASE14_all.deb
```

Use `24.04` for the other release.

To reproduce the original upstream failure, revert the four changed files under
`src/`, rebuild, and run the test on that package:

```
git checkout origin/main -- src/takserver-package src/takserver-schemamanager/scripts/takserver-setup-db.sh
ubuntu-fork/build-deb.sh
```

It fails at the `apt` step on plain 24.04/26.04, and passes on PostgreSQL 15
when `pgdg` is passed as a third argument to `test-install.sh`. Run
`git checkout HEAD -- src && ubuntu-fork/build-deb.sh` afterward to restore the
fork and its `.deb`.

## The change

Four files under `src/`:

- `src/takserver-package/build.gradle`, `src/takserver-package/takserver/build.gradle`
  and `src/takserver-package/database/build.gradle`: the `.deb` dependency accepts
  `postgresql-18-postgis-3 | postgresql-17-postgis-3 | postgresql-16-postgis-3 | postgresql-15-postgis-3`
  (each PostGIS package pulls in its matching `postgresql-N`).
- `src/takserver-schemamanager/scripts/takserver-setup-db.sh`: on a Debian or
  Ubuntu host the script sets up the PostgreSQL cluster on port 5432, stops with
  a clear error if no cluster is on that port, if the version is older than 15,
  if matching PostGIS is missing, or if migrations fail. The RPM and Docker
  paths are unchanged.

## What was tested

Each row is a fresh container running systemd, checked by `ubuntu-fork/test-install.sh`.

| Package | Ubuntu | PostgreSQL / PostGIS | Result |
| --- | --- | --- | --- |
| This fork | 24.04 | 16.15 / 3.4 | pass |
| This fork | 26.04 | 18.6 / 3.6 | pass |
| Upstream + apt.postgresql.org | 24.04 | 15.20 / 3.7 | pass |
| Upstream + apt.postgresql.org | 26.04 | 15.20 / 3.7 | pass |
| Upstream, no extra repository | 24.04, 26.04 | none | does not install |

Not tested: PostgreSQL 17, upgrading an existing PostgreSQL 15 database to a
newer version, a real ATAK, iTAK or WinTAK client, WebTAK, data packages,
missions, federation, and the RPM and Docker builds. On PostgreSQL 16 and 18 the
bundled Flyway warns that the database is newer than it was tested against; all
94 migrations applied.

## Build notes

`ubuntu-fork/build-deb.sh` works around three things that stop a plain
`./gradlew buildDeb` from a fresh clone. None is related to Ubuntu:

1. The build reads its version from `git describe`, which only sees annotated
   tags. Upstream's release tags are lightweight, so the script makes a local
   annotated `5.7-RELEASE-14` tag on the upstream release commit.
2. The protobuf step calls `patch`, which the `eclipse-temurin:17-jdk-jammy`
   image does not include.
3. The web admin page fails its lint step on a dependency that has drifted since
   the release. The script sets `DISABLE_ESLINT_PLUGIN=true`.
