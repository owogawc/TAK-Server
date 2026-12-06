#!/usr/bin/env bash
# Patch an official tak.gov TAK Server .deb (5.7, 5.8, or 5.9) so it installs
# on Ubuntu 24.04 and 26.04 using whichever PostgreSQL (15 to 18) Ubuntu ships.
#
# Needs only python3 and gzip (standard on Ubuntu/Debian/macOS). Does not need
# root, fakeroot, or Docker, and preserves tak:tak file ownerships in the .deb.
#
# Usage: ubuntu-fork/patch-deb.sh <takserver_*.deb> [output.deb]
set -euo pipefail

if [ $# -lt 1 ] || [ $# -gt 2 ]; then
  sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'
  exit 2
fi

IN_DEB=$1
[ -f "$IN_DEB" ] || { echo "ERROR: file not found: $IN_DEB" >&2; exit 2; }

if [ $# -eq 2 ]; then
  OUT_DEB=$2
else
  base=$(basename "$IN_DEB" .deb)
  if [[ "$base" == *_all ]]; then
    OUT_DEB="$(dirname "$IN_DEB")/${base%_all}+ubuntu1_all.deb"
  else
    OUT_DEB="$(dirname "$IN_DEB")/${base}+ubuntu1.deb"
  fi
fi

python3 - "$IN_DEB" "$OUT_DEB" <<'PY'
import io
import os
import re
import subprocess
import sys
import tarfile

in_deb, out_deb = sys.argv[1], sys.argv[2]
AR_MAGIC = b"!<arch>\n"


def iter_ar_members(fp):
    magic = fp.read(len(AR_MAGIC))
    if magic != AR_MAGIC:
        raise RuntimeError(f"{in_deb} is not a valid .deb (ar) archive")
    while True:
        hdr = fp.read(60)
        if not hdr:
            break
        if len(hdr) != 60 or hdr[58:60] != b"`\n":
            raise RuntimeError("corrupt ar member header")
        name = hdr[0:16].decode("ascii", "replace").strip().rstrip("/")
        mtime = int(hdr[16:28].strip() or b"0")
        uid = int(hdr[28:34].strip() or b"0")
        gid = int(hdr[34:40].strip() or b"0")
        mode = int(hdr[40:48].strip() or b"100644", 8)
        size = int(hdr[48:58].strip())
        data_offset = fp.tell()
        fp.seek(size + (size % 2), os.SEEK_CUR)
        yield name, mtime, uid, gid, mode, data_offset, size


def write_ar_member(out_fp, name, mtime, uid, gid, mode, payload_path_or_bytes):
    if isinstance(payload_path_or_bytes, (bytes, bytearray)):
        size = len(payload_path_or_bytes)
    else:
        size = os.path.getsize(payload_path_or_bytes)
    hdr = (
        f"{name:<16}"
        f"{mtime:<12d}"
        f"{uid:<6d}"
        f"{gid:<6d}"
        f"{mode:<8o}"
        f"{size:<10d}"
        "`\n"
    ).encode("ascii")
    assert len(hdr) == 60
    out_fp.write(hdr)
    if isinstance(payload_path_or_bytes, (bytes, bytearray)):
        out_fp.write(payload_path_or_bytes)
    else:
        with open(payload_path_or_bytes, "rb") as src:
            while chunk := src.read(4 * 1024 * 1024):
                out_fp.write(chunk)
    if size % 2 == 1:
        out_fp.write(b"\n")


def patch_control(text: str) -> str:
    if "postgresql-18-postgis-3 | postgresql-17-postgis-3" in text:
        raise RuntimeError("input .deb already appears to be patched")
    new_dep = (
        "postgresql-18-postgis-3 | postgresql-17-postgis-3 | "
        "postgresql-16-postgis-3 | postgresql-15-postgis-3"
    )
    text, n = re.subn(
        r"(?m)^(Depends:.*?)postgresql-1[5-8],\s*postgresql-1[5-8]-postgis-3",
        rf"\1{new_dep}",
        text,
        count=1,
    )
    if n != 1:
        raise RuntimeError("could not find hardcoded postgresql-15..18 Depends in DEBIAN/control")
    text, vn = re.subn(r"(?m)^(Version:\s*\S+)$", r"\1+ubuntu1", text, count=1)
    if vn != 1:
        raise RuntimeError("could not update Version in DEBIAN/control")
    return text


def patch_postinst(text: str) -> str:
    # In 5.8/5.9, only defer to upgrade-db.sh when both PG 15 and PG 18 are installed.
    return text.replace(
        "if [ -x /usr/lib/postgresql/15/bin/pg_ctl ]; then",
        "if [ -x /usr/lib/postgresql/15/bin/pg_ctl ] && [ -x /usr/lib/postgresql/18/bin/pg_ctl ]; then",
    )


PG_DETECT_BLOCK = r"""# Patched for Ubuntu/Debian: use whichever PostgreSQL (>= 15) owns port 5432.
PG_MIN_VERSION=15
PG_PORT=5432
if [ "$IS_DEBIAN" = true ] && [ "$IS_DOCKER" = false ] && [ -x /usr/bin/pg_lsclusters ]; then
   echo "Looking for the PostgreSQL cluster on port $PG_PORT..."
   PG_CLUSTER_ROW=$(pg_lsclusters --no-header | awk -v port=$PG_PORT '$3 == port && $4 == "online" {print $1, $6; found=1; exit} $3 == port && !fallback {fallback=$1 " " $6} END {if (!found && fallback) print fallback}')
   PG_VERSION=${PG_CLUSTER_ROW%% *}
   if [ -z "$PG_VERSION" ]; then
      echo "ERROR: No PostgreSQL cluster is configured on port $PG_PORT. Clusters found:"
      pg_lsclusters
      echo "Install PostgreSQL $PG_MIN_VERSION or newer, or move a cluster to port $PG_PORT, then re-run this script (or sudo dpkg --configure -a)."
      exit 1
   fi
   if [ "${PG_VERSION%%.*}" -lt "$PG_MIN_VERSION" ]; then
      echo "ERROR: The PostgreSQL cluster on port $PG_PORT is version $PG_VERSION. TAK Server needs $PG_MIN_VERSION or newer."
      pg_lsclusters
      echo "Remove the older version, or move a newer cluster to port $PG_PORT, then re-run this script (or sudo dpkg --configure -a)."
      exit 1
   fi
   if [ ! -f "/usr/share/postgresql/$PG_VERSION/extension/postgis.control" ]; then
      echo "ERROR: PostgreSQL $PG_VERSION is on port $PG_PORT, but PostGIS for PostgreSQL $PG_VERSION is not installed."
      echo "Run: sudo apt install postgresql-$PG_VERSION-postgis-3"
      exit 1
   fi
   echo "Using PostgreSQL $PG_VERSION."
   PGBIN_NEW=/usr/lib/postgresql/$PG_VERSION/bin
   PGDATA_NEW=${PG_CLUSTER_ROW#* }
elif [ -x /usr/pgsql-\1/bin/postgresql-\1-setup ]; then"""


def patch_setup_db(text: str) -> str:
    text = text.replace(
        'su - postgres -c "psql -U postgres -d $DB_NAME -f /opt/tak/db-utils/setup.sql"',
        'su - postgres -c "psql -p ${PG_PORT:-5432} -U postgres -d $DB_NAME -f /opt/tak/db-utils/setup.sql" || exit 1',
    )
    text, n1 = re.subn(
        r"(?m)^(\s*java -jar (?:/opt/tak/db-utils/)?SchemaManager\.jar upgrade)\s*$",
        r"\1 || exit 1",
        text,
    )
    if n1 < 2:
        raise RuntimeError("could not patch SchemaManager.jar exit checks in takserver-setup-db.sh")

    text, n2 = re.subn(
        r'echo "Checking that postgresql (1[5-8]) is installed\.\.\."\s*\n'
        r'if \[ -x /usr/pgsql-\1/bin/postgresql-\1-setup \]; then',
        PG_DETECT_BLOCK,
        text,
        count=1,
    )
    if n2 != 1:
        raise RuntimeError("could not patch PostgreSQL version detection block in takserver-setup-db.sh")

    hba_old = (
        'PGHBA=$(su - postgres -c "psql -AXqtc \'SHOW hba_file\'")\n'
        '# Back up pg_hba.conf\n'
        'BACKUP_SUFFIX=`date --rfc-3339=\'seconds\' | sed \'s/ /-/\'' + '`\n'
        'HBA_BACKUP=$PGHBA.backup-$BACKUP_SUFFIX\n'
        'if [ -e /opt/tak/db-utils/pg_hba.conf ] || [ -e pg_hba.conf ]; then\n'
        '  if [ -e $PGHBA ]; then'
    )
    hba_new = (
        'PGHBA=$(su - postgres -c "psql -p $PG_PORT -AXqtc \'SHOW hba_file\'")\n'
        'if [ -z "$PGHBA" ]; then\n'
        '  echo "ERROR: PostgreSQL is not accepting connections on port $PG_PORT."\n'
        '  exit 1\n'
        'fi\n'
        '# Back up pg_hba.conf\n'
        'BACKUP_SUFFIX=`date --rfc-3339=\'seconds\' | sed \'s/ /-/\'' + '`\n'
        'HBA_BACKUP=$PGHBA.backup-$BACKUP_SUFFIX\n'
        'if [ -e /opt/tak/db-utils/pg_hba.conf ] || [ -e pg_hba.conf ]; then\n'
        '  if [ -e "$PGHBA" ]; then'
    )
    if hba_old not in text:
        raise RuntimeError("could not patch PGHBA check in takserver-setup-db.sh")
    text = text.replace(hba_old, hba_new, 1)

    cfg_old = (
        'PGCONFIG=$(su - postgres -c "psql -AXqtc \'SHOW config_file\'")\n'
        'CONF_BACKUP=$PGCONFIG.backup-$BACKUP_SUFFIX\n'
        'if [ -e /opt/tak/db-utils/postgresql.conf ] || [ -e postgresql.conf ];  then\n'
        '  PGIDENT=$(su - postgres -c "psql -AXqtc \'SHOW ident_file\'")\n\n'
        '  if [ -e $PGCONFIG ]; then'
    )
    cfg_new = (
        'PGCONFIG=$(su - postgres -c "psql -p $PG_PORT -AXqtc \'SHOW config_file\'")\n'
        'if [ -z "$PGCONFIG" ]; then\n'
        '  echo "ERROR: PostgreSQL is not accepting connections on port $PG_PORT."\n'
        '  exit 1\n'
        'fi\n'
        'CONF_BACKUP=$PGCONFIG.backup-$BACKUP_SUFFIX\n'
        'if [ -e /opt/tak/db-utils/postgresql.conf ] || [ -e postgresql.conf ];  then\n'
        '  PGIDENT=$(su - postgres -c "psql -p $PG_PORT -AXqtc \'SHOW ident_file\'")\n\n'
        '  if [ -e "$PGCONFIG" ]; then'
    )
    if cfg_old not in text:
        raise RuntimeError("could not patch PGCONFIG check in takserver-setup-db.sh")
    text = text.replace(cfg_old, cfg_new, 1)
    return text


def rewrite_tar_gz(in_fp, offset, size, replacements, out_gz_path):
    in_fp.seek(offset)
    # Stream through system gzip for speed on ~650 MB packages.
    gunzip = subprocess.Popen(
        ["gzip", "-dc"],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
    )
    gzip_out = open(out_gz_path, "wb")
    gzip_proc = subprocess.Popen(
        ["gzip", "-1"],
        stdin=subprocess.PIPE,
        stdout=gzip_out,
    )

    import threading

    def feed_input():
        remaining = size
        with open(in_deb, "rb") as reader:
            reader.seek(offset)
            while remaining > 0:
                chunk = reader.read(min(4 * 1024 * 1024, remaining))
                if not chunk:
                    break
                gunzip.stdin.write(chunk)
                remaining -= len(chunk)
        gunzip.stdin.close()

    feeder = threading.Thread(target=feed_input, daemon=True)
    feeder.start()

    seen = set()
    with tarfile.open(fileobj=gunzip.stdout, mode="r|*") as tin, tarfile.open(
        fileobj=gzip_proc.stdin, mode="w|"
    ) as tout:
        for member in tin:
            norm = member.name.lstrip("./")
            if norm in replacements and member.isfile():
                raw = tin.extractfile(member).read().decode("utf-8")
                patched = replacements[norm](raw).encode("utf-8")
                member.size = len(patched)
                tout.addfile(member, io.BytesIO(patched))
                seen.add(norm)
            elif member.isfile():
                tout.addfile(member, tin.extractfile(member))
            else:
                tout.addfile(member)

    gzip_proc.stdin.close()
    feeder.join()
    rc_in = gunzip.wait()
    rc_out = gzip_proc.wait()
    gzip_out.close()
    if rc_in != 0 or rc_out != 0:
        raise RuntimeError(f"gzip pipeline failed (gunzip={rc_in}, gzip={rc_out})")
    return seen


tmp_out = out_deb + ".tmp"
tmp_ctrl = out_deb + ".control.tar.gz.tmp"
tmp_data = out_deb + ".data.tar.gz.tmp"

try:
    with open(in_deb, "rb") as f, open(tmp_out, "wb") as out:
        out.write(AR_MAGIC)
        members = list(iter_ar_members(f))
        names = [m[0] for m in members]
        if "control.tar.gz" not in names or "data.tar.gz" not in names:
            raise RuntimeError(f"unexpected .deb member format (expected .tar.gz, got {names})")

        for name, mtime, uid, gid, mode, offset, size in members:
            if name == "_gpgorigin":
                # Drop detached signature since control/data are modified.
                continue
            elif name == "control.tar.gz":
                seen = rewrite_tar_gz(
                    f,
                    offset,
                    size,
                    {"control": patch_control, "postinst": patch_postinst},
                    tmp_ctrl,
                )
                if "control" not in seen:
                    raise RuntimeError("DEBIAN/control not found in control.tar.gz")
                write_ar_member(out, name, mtime, uid, gid, mode, tmp_ctrl)
            elif name == "data.tar.gz":
                seen = rewrite_tar_gz(
                    f,
                    offset,
                    size,
                    {"opt/tak/db-utils/takserver-setup-db.sh": patch_setup_db},
                    tmp_data,
                )
                if "opt/tak/db-utils/takserver-setup-db.sh" not in seen:
                    raise RuntimeError("takserver-setup-db.sh not found in data.tar.gz")
                write_ar_member(out, name, mtime, uid, gid, mode, tmp_data)
            else:
                f.seek(offset)
                write_ar_member(out, name, mtime, uid, gid, mode, f.read(size))

    os.replace(tmp_out, out_deb)
finally:
    for p in (tmp_out, tmp_ctrl, tmp_data):
        if os.path.exists(p):
            os.remove(p)
PY

echo "Patched package written to: $OUT_DEB"
