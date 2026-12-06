#!/usr/bin/env bash
# Install a takserver .deb in a fresh, throwaway Ubuntu container and check that
# the server works. Nothing is installed on the host.
#
# Needs on the host: Podman (rootless is fine) and about 8 GB of free memory.
# Takes about 10 minutes.
#
# Usage: ubuntu-fork/test-install.sh <24.04|26.04> <path-to-takserver.deb> [pgdg]
#
#   pgdg   add the PostgreSQL project's apt repository (apt.postgresql.org)
#          first. Use this to test the unmodified upstream package, which needs
#          PostgreSQL 15.
#
# What it checks, in order:
#   1. apt installs the package from the container's repositories
#   2. the package creates the database and applies its migrations
#   3. certificates can be generated and the server starts
#   4. the API answers on port 8443 with the admin certificate
#   5. a position report sent to the TLS streaming port (8089) with a client
#      certificate is stored in the database with the right coordinates
#
# Prints PASS or FAIL. Logs go to ./takserver-test-results/<container-name>/.
# The container is left running so you can look around in it.
set -u

if [ $# -lt 2 ]; then sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; exit 2; fi
VER=$1; DEB=$2; MODE=${3:-}
[ -f "$DEB" ] || { echo "No such file: $DEB" >&2; exit 2; }

IMAGE="takserver-test:$VER"
NAME="takserver-test-${VER//./}${MODE:+-$MODE}"
OUT="$PWD/takserver-test-results/$NAME"
mkdir -p "$OUT"
: > "$OUT/summary.txt"
FAILED=0
say()  { echo "$*" | tee -a "$OUT/summary.txt"; }
check() { # check <description> <actual> <expected-regex>
  if echo "$2" | grep -Eq "$3"; then say "ok    $1: $2"; else say "FAIL  $1: $2"; FAILED=1; fi
}
x() { podman exec "$NAME" bash -lc "$1"; }
sql() { x "su - postgres -c \"psql -d cot -AXqtc \\\"$1\\\"\" 2>&1 | head -1"; }

# A container image with systemd, so the package's install scripts behave as
# they do on a real machine.
if ! podman image exists "$IMAGE"; then
  echo "Building the $IMAGE container image..."
  podman build -q -t "$IMAGE" - <<EOF || { echo "image build failed" >&2; exit 1; }
FROM docker.io/library/ubuntu:$VER
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq systemd systemd-sysv sudo locales curl ca-certificates iproute2 >/dev/null && apt-get clean
STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]
EOF
fi

podman rm -f "$NAME" >/dev/null 2>&1
# --pids-limit -1: the server's five Java processes need more threads than
# Podman's default limit of 2048 allows on a machine with many cores.
podman run -d --name "$NAME" --systemd=always --pids-limit -1 "$IMAGE" >/dev/null || { echo "container start failed" >&2; exit 1; }
sleep 5
podman cp "$DEB" "$NAME:/root/takserver.deb"
say "Ubuntu: $(x '. /etc/os-release; echo $PRETTY_NAME')"
say "Package: $(x 'dpkg-deb -f /root/takserver.deb Version Depends' | tr '\n' ' ')"

if [ "$MODE" = pgdg ]; then
  echo "Adding apt.postgresql.org..."
  x 'install -d /usr/share/postgresql-common/pgdg && curl -fsSL -o /usr/share/postgresql-common/pgdg/apt.postgresql.org.asc https://www.postgresql.org/media/keys/ACCC4CF8.asc && . /etc/os-release && echo "deb [signed-by=/usr/share/postgresql-common/pgdg/apt.postgresql.org.asc] https://apt.postgresql.org/pub/repos/apt $VERSION_CODENAME-pgdg main" > /etc/apt/sources.list.d/pgdg.list' >"$OUT/pgdg.log" 2>&1
fi

echo "Installing the package (several minutes; log in $OUT/apt-install.log)..."
x 'apt-get update -qq; DEBIAN_FRONTEND=noninteractive apt-get install -y /root/takserver.deb' >"$OUT/apt-install.log" 2>&1
check "apt install exit code" "$?" '^0$'
if [ $FAILED = 1 ]; then
  grep -A6 -E 'unmet dependencies|Unsatisfied dependencies' "$OUT/apt-install.log" | tee -a "$OUT/summary.txt"
  say "RESULT: FAIL (the package did not install)"; exit 1
fi
check "PostgreSQL on port 5432" "$(x "pg_lsclusters --no-header | awk '\$3 == 5432 {print \$1, \$4}'")" '^1[5-9] online$'
say   "      PostGIS: $(sql 'select postgis_version()')"
check "migrations" "$(grep -o 'Successfully applied [0-9]* update(s)' "$OUT/apt-install.log" | tail -1)" 'Successfully applied [1-9][0-9]* update'
check "tables in the cot database" "$(sql "select count(*) from information_schema.tables where table_schema='public'")" '^[1-9][0-9]+$'

echo "Generating certificates..."
x 'set -e; cd /opt/tak/certs && E="env STATE=XX CITY=XX ORGANIZATION=test ORGANIZATIONAL_UNIT=test" && sudo -u tak $E ./makeRootCa.sh --ca-name takserver-ca && for c in "server takserver" "client admin" "client user1"; do sudo -u tak $E ./makeCert.sh $c; done && ls files/ca.pem files/takserver.jks files/truststore-root.jks files/admin.pem files/user1.pem' >"$OUT/certs.log" 2>&1
check "certificate generation exit code" "$?" '^0$'

echo "Starting the server (about 90 seconds)..."
x 'systemctl daemon-reload; systemctl start takserver' >"$OUT/start.log" 2>&1
check "systemctl start exit code" "$?" '^0$'
code=000
for i in $(seq 1 36); do
  code=$(x 'curl -sk -o /tmp/version.txt -w "%{http_code}" --cert /opt/tak/certs/files/admin.pem --key /opt/tak/certs/files/admin.key --pass atakatak https://localhost:8443/Marti/api/version' 2>/dev/null)
  [ "$code" = 200 ] && break
  sleep 10
done
check "API on port 8443 (HTTP status)" "$code" '^200$'
[ "$code" = 200 ] && say "      server version: $(x 'cat /tmp/version.txt')"

if [ "$code" = 200 ]; then
  x 'java -jar /opt/tak/utils/UserManager.jar certmod -A /opt/tak/certs/files/admin.pem' >"$OUT/usermanager.log" 2>&1
  check "admin certificate registration exit code" "$?" '^0$'
  echo "Sending one position report over TLS..."
  NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ); STALE=$(date -u -d '+10 min' +%Y-%m-%dT%H:%M:%SZ)
  COT="<event version=\"2.0\" uid=\"INSTALL-TEST-1\" type=\"a-f-G-U-C\" time=\"$NOW\" start=\"$NOW\" stale=\"$STALE\" how=\"m-g\"><point lat=\"45.0\" lon=\"-122.0\" hae=\"100\" ce=\"10\" le=\"10\"/><detail><contact callsign=\"INSTALLTEST\"/></detail></event>"
  x "(echo '$COT'; sleep 8) | timeout 20 openssl s_client -quiet -connect localhost:8089 -cert /opt/tak/certs/files/user1.pem -key /opt/tak/certs/files/user1.key -pass pass:atakatak -CAfile /opt/tak/certs/files/ca.pem" >"$OUT/cot-send.log" 2>&1
  sleep 20
  check "position report stored" "$(sql "select ST_AsText(event_pt) from cot_router where uid='INSTALL-TEST-1' limit 1")" '^POINT\(-122 45\)$'
fi

x 'grep -h -E "SQLException|PSQLException" /opt/tak/logs/takserver-config.log /opt/tak/logs/takserver-messaging.log /opt/tak/logs/takserver-api.log /opt/tak/logs/takserver-plugins.log /opt/tak/logs/takserver-retention.log 2>/dev/null | cut -c1-300 | sort | uniq -c | sort -rn | head -20' >"$OUT/database-errors.txt" 2>&1
check "database errors in the server logs" "$(wc -l < "$OUT/database-errors.txt")" '^0$'

echo
if [ $FAILED = 0 ]; then say "RESULT: PASS"; else say "RESULT: FAIL"; fi
echo "Logs: $OUT"
echo "The container is still running. Shell: podman exec -it $NAME bash    Remove: podman rm -f $NAME"
exit $FAILED
