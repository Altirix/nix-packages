# A dump of the database, then the old dumps go (module.nix sets the variables). With --new-release it does nothing
# when the newest dump was made for the release that is starting: a restart needs none.
# shellcheck shell=bash
umask 077
if [ "${1:-}" = --new-release ] && [ "$(cat "$BACKUP_DIR/.release" 2>/dev/null)" = "$RELEASE" ]; then
  exit 0
fi

file="$BACKUP_DIR/finance-$(date -u +%Y%m%dT%H%M%SZ).dump"
pg_dump --format=custom --file="$file.partial" "$DATABASE"
# Only a dump that can be read counts.
pg_restore --list "$file.partial" > /dev/null
mv "$file.partial" "$file"
echo "$RELEASE" > "$BACKUP_DIR/.release"
echo "wrote $file"

# Only after a good dump, so the newest one always stays.
find "$BACKUP_DIR" -maxdepth 1 -name 'finance-*.dump*' -mtime "+$KEEP_DAYS" -delete
