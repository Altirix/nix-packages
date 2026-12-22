# Puts a dump of finance-backup back (module.nix sets the variables). It is read into a new database first, so a dump that
# cannot be read changes nothing, and the database it replaces is kept beside it.
# shellcheck shell=bash
if [ "$(id -u)" != 0 ] || [ $# != 1 ]; then
  echo "usage: sudo finance-restore <file>    (the dumps are in $BACKUP_DIR)" >&2
  exit 2
fi
new=${DATABASE}_restoring
old=${DATABASE}_replaced
# Opened by root: the dump may be somewhere the database user cannot read.
exec 3< "$1"

as_admin() { runuser -u postgres -- "$@"; }
sql() { as_admin psql -qAt -v ON_ERROR_STOP=1 -d postgres -c "$1"; }

cd /
as_admin dropdb --if-exists "$new"
as_admin createdb --owner="$DATABASE_USER" "$new"
runuser -u "$DATABASE_USER" -- \
  pg_restore --no-owner --exit-on-error --single-transaction --dbname="$new" <&3

systemctl stop finance-api.service
trap 'systemctl start finance-api.service' EXIT
as_admin dropdb --if-exists "$old"
sql "select pg_terminate_backend(pid) from pg_stat_activity where datname = '$DATABASE'" > /dev/null
sql "alter database \"$DATABASE\" rename to \"$old\""
sql "alter database \"$new\" rename to \"$DATABASE\""
echo "Restored $1. The database it replaced is kept as $old, until the next restore."
