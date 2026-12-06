# TAK Server on Ubuntu 24.04 and 26.04

This branch is TAK Server 5.7-RELEASE-14 with one change: the Ubuntu package
installs from Ubuntu's own repositories on 24.04 and 26.04. It is an unofficial
fork and is not affiliated with the TAK Product Center.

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

## Try it

There is no download; you build the package from this branch. You need git and
Docker for the build, and Podman for the automated test. Neither step installs
anything else on your machine.

### 1. Build the package (10 to 15 minutes the first time)

```
git clone -b ubuntu-postgresql-15-to-18 https://github.com/owogawc/TAK-Server.git
cd TAK-Server
ubuntu-fork/build-deb.sh
```

The last lines name the package, about 580 MB:
`src/takserver-package/takserver/build/distributions/takserver_5.7-RELEASE14_all.deb`

### 2. Test it in a throwaway container (about 10 minutes)

```
ubuntu-fork/test-install.sh 26.04 src/takserver-package/takserver/build/distributions/takserver_5.7-RELEASE14_all.deb
```

Use `24.04` for the other release. The script starts a fresh Ubuntu container,
installs the package with `apt`, generates certificates, starts the server,
calls its API and sends one position report through to the database. It prints
one line per check and ends with `RESULT: PASS` or `RESULT: FAIL`.

To see the original problem, put the four changed files back to upstream's
version, rebuild, and run the test on that package:

```
git checkout main -- src/takserver-package src/takserver-schemamanager/scripts/takserver-setup-db.sh
ubuntu-fork/build-deb.sh
```

It fails at the first check. With `pgdg` as a third argument it passes on
PostgreSQL 15 from apt.postgresql.org. `git checkout HEAD -- src` restores the fork.

### 3. Install it on a real Ubuntu 24.04 or 26.04 machine

These are the commands the test runs, for a machine with at least 4 cores and
8 GB of memory. Copy the `.deb` to it first.

```
sudo apt update
sudo apt install ./takserver_5.7-RELEASE14_all.deb
```

The install creates the `cot` database on whichever PostgreSQL Ubuntu ships.
Then make a certificate authority, a server certificate and an admin
certificate. Replace the state, city, organization and unit with your own:

```
cd /opt/tak/certs
sudo -u tak env STATE=XX CITY=XX ORGANIZATION=test ORGANIZATIONAL_UNIT=test ./makeRootCa.sh --ca-name myCA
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
8089. The upstream configuration guide in `src/docs` covers those steps.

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
missions, federation, and the RPM and Docker builds. On PostgreSQL 18 the bundled
Flyway warns that the database is newer than it was tested against; all 94
migrations applied.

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
