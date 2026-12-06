# TAK Server on Ubuntu 24.04 and 26.04

Makes TAK Server `.deb` packages install from Ubuntu's own repositories on
Ubuntu 24.04 and 26.04 — either by patching an official **5.7 / 5.8 / 5.9**
`.deb` downloaded from `tak.gov` in ~20 seconds, or by building **5.7-RELEASE-14**
(the newest release on public GitHub) from source.

Unofficial fork; not affiliated with the TAK Product Center.

## The problem

Upstream `.deb` packages hardcode a single PostgreSQL major version in both
`DEBIAN/control` and `/opt/tak/db-utils/takserver-setup-db.sh`:

| Ubuntu LTS | PostgreSQL in Ubuntu | Official 5.7 `.deb` (pins PG 15) | Official 5.8 / 5.9 `.deb` (pins PG 18) |
| --- | --- | --- | --- |
| 22.04 | 14 | fails without `apt.postgresql.org` | fails without `apt.postgresql.org` |
| 24.04 | 16 | fails (`postgresql-15 not installable`) | fails (`postgresql-18 not installable`) |
| 26.04 | 18 | fails (`postgresql-15 not installable`) | works (26.04 ships 18) |

*(Why this repo's source code is 5.7: TAK Product Center's public GitHub
repository currently stops at `5.7-RELEASE-14`; 5.8 and 5.9 are distributed on
`tak.gov`.)*

## 1. Get a patched `.deb`

### Option A: Patch an official 5.7, 5.8, or 5.9 `.deb` from `tak.gov` (~20 seconds)

Needs only `python3` and `gzip` (standard on Ubuntu — no root, Docker, or repo
clone needed). Download `takserver_*_all.deb` from `tak.gov`, then run:

```
curl -fsSLO https://raw.githubusercontent.com/owogawc/TAK-Server/ubuntu-postgresql-15-to-18/ubuntu-fork/patch-deb.sh
chmod +x patch-deb.sh
./patch-deb.sh takserver_5.9-RELEASE24_all.deb
```

This writes `takserver_5.9-RELEASE24+ubuntu1_all.deb` (preserving `tak:tak`
ownerships inside the archive). Pass any `5.7`, `5.8`, or `5.9` `.deb` filename.

### Option B: Build 5.7-RELEASE-14 from public GitHub source (10 to 15 minutes)

If you do not have a `tak.gov` `.deb`, build 5.7 from this branch using `git`
and Docker (about 6 GB of disk):

```
git clone -b ubuntu-postgresql-15-to-18 https://github.com/owogawc/TAK-Server.git
cd TAK-Server
ubuntu-fork/build-deb.sh
```

Produces `src/takserver-package/takserver/build/distributions/takserver_5.7-RELEASE14_all.deb`.

## 2. Install it on Ubuntu 24.04 or 26.04

For a machine with at least 4 cores and 8 GB of memory. Copy the `.deb` to it
first if you patched or built on another machine:

```
sudo apt update
sudo apt install ./takserver_5.9-RELEASE24+ubuntu1_all.deb
```

*(Substitute your `.deb` filename if installing another version; Ubuntu 24.04
and 26.04 both ship `openjdk-25-jdk` for 5.9 and `openjdk-17-jdk` for 5.7.)*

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

`atakatak` is the default password on every certificate these scripts make.
`/opt/tak/docs/TAK_Server_Configuration_Guide.pdf` covers importing `admin.p12`
into a browser for port 8443 and creating client certificates for ATAK, iTAK, or
WinTAK on port 8089.

## Optional: test in a throwaway container

If you have Podman and about 8 GB of free memory, `ubuntu-fork/test-install.sh`
installs a `.deb` in a fresh systemd container, generates certificates, starts
the server, sends one CoT position report over TLS to PostGIS, and prints
`RESULT: PASS` or `RESULT: FAIL`:

```
ubuntu-fork/test-install.sh 24.04 ./takserver_5.9-RELEASE24+ubuntu1_all.deb
ubuntu-fork/test-install.sh 26.04 ./takserver_5.9-RELEASE24+ubuntu1_all.deb
```

## What changes in the package

Both `ubuntu-fork/patch-deb.sh` (for `tak.gov` `.deb`s) and the four changed
files under `src/` (for 5.7 source builds) make the same two changes:

- **`.deb` dependency:** replaces hardcoded `postgresql-15` / `postgresql-18`
  with `postgresql-18-postgis-3 | postgresql-17-postgis-3 | postgresql-16-postgis-3 | postgresql-15-postgis-3`
  (each PostGIS package pulls in its matching `postgresql-N`).
- **`takserver-setup-db.sh`:** on Debian/Ubuntu, configures whichever PostgreSQL
  cluster (>= 15) owns port 5432, and stops with a clear error if no cluster is
  on 5432, if the version is older than 15, if matching PostGIS is missing, or
  if schema migrations fail. RPM and Docker paths are unchanged.

## What was tested

Each row is a fresh systemd container checked by `ubuntu-fork/test-install.sh`:

| Package | Ubuntu | PostgreSQL / PostGIS | Migrations | Result |
| --- | --- | --- | --- | --- |
| `5.9-RELEASE24` + `patch-deb.sh` | 24.04 | 16.15 / 3.4 | 104 | pass |
| `5.9-RELEASE24` + `patch-deb.sh` | 26.04 | 18.6 / 3.6 | 104 | pass |
| `5.9-RELEASE24` unmodified | 24.04 | none | — | does not install (`postgresql-18`) |
| `5.7-RELEASE14` (this fork) | 24.04 | 16.15 / 3.4 | 94 | pass |
| `5.7-RELEASE14` (this fork) | 26.04 | 18.6 / 3.6 | 94 | pass |
| `5.7-RELEASE14` unmodified | 24.04, 26.04 | none | — | does not install (`postgresql-15`) |
| `5.7-RELEASE14` unmodified + `apt.postgresql.org` | 24.04, 26.04 | 15.20 / 3.7 | 94 | pass |

Not tested: PostgreSQL 17, upgrading an existing PostgreSQL 15 database to a
newer version, a real ATAK, iTAK or WinTAK client, WebTAK, data packages,
missions, federation, and RPM/Docker builds.
