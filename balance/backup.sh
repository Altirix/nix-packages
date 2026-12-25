# A dump of the database before its migrations, then the old dumps go (module.nix sets the variables). Without a pending
# migration it does nothing.
# shellcheck shell=bash
umask 077
code=0
balance-migrate --status || code=$?
# 0: nothing to migrate. 3: migrations are pending. A status that failed says nothing about them, so it gets a dump too.
if [ "$code" = 0 ]; then
  exit 0
fi

file="$BACKUP_DIR/balance-$(date -u +%Y%m%dT%H%M%SZ).dump"
pg_dump --format=custom --file="$file.partial" "$DATABASE"
# Only a dump that can be read counts.
pg_restore --list "$file.partial" > /dev/null
mv "$file.partial" "$file"
echo "wrote $file"

# Only after a good dump, so the newest one always stays.
find "$BACKUP_DIR" -maxdepth 1 -name 'balance-*.dump*' -mtime "+$KEEP_DAYS" -delete
