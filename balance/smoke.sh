# End-to-end smoke test of the built packages, run in the Nix build sandbox (no VM, no KVM needed): a throw-away
# Postgres on a unix socket with peer authentication (as the module sets it up), the migration job, the API, Caddy with
# the site the module generates, balance-admin and the worker. Run by smoke.nix, which sets the variables.
# shellcheck shell=bash disable=SC2154 # site, backup, share, web, groupCreation, demo and out come from the derivation.
set -euo pipefail

work=$TMPDIR/balance
mkdir -p "$work/sock" "$work/files"
export HOME=$work

pids=()
cleanup() {
  for p in "${pids[@]}"; do kill "$p" 2>/dev/null || true; done
  if [ -d "$work/pg" ]; then pg_ctl -D "$work/pg" -m immediate stop >/dev/null 2>&1 || true; fi
}
trap cleanup EXIT

step() { echo "== $*"; }

wait_for() {
  local what=$1 tries=$2
  shift 2
  for _ in $(seq 1 "$tries"); do
    if "$@" >/dev/null 2>&1; then return 0; fi
    sleep 1
  done
  echo "timed out waiting for $what" >&2
  return 1
}

step "Postgres on a unix socket, peer authentication, no TCP"
initdb -D "$work/pg" --auth-local=peer --auth-host=reject -E UTF8 >/dev/null
pg_ctl -D "$work/pg" -o "-k $work/sock -c listen_addresses=" -l "$work/pg.log" -w start >/dev/null
user=$(id -un)
createdb -h "$work/sock" balance
# The URL form the module writes: no password, the socket folder in `host`.
export DATABASE_URL="postgresql://$user@localhost/balance?host=$work/sock"

step "balance-migrate, with a dump before it and none when nothing is pending"
backup() { PGHOST=$work/sock DATABASE=balance BACKUP_DIR=$work/dumps KEEP_DAYS=14 bash -euo pipefail "$backup"; }
mkdir "$work/dumps"
backup
[ "$(find "$work/dumps" -name 'balance-*.dump' | wc -l)" = 1 ]
balance-migrate
sleep 1
backup
[ "$(find "$work/dumps" -type f | wc -l)" = 1 ]
tables=$(psql -h "$work/sock" -d balance -Atc "select count(*) from information_schema.tables where table_schema = 'public'")
echo "tables after migrations: $tables"
[ "$tables" -ge 5 ]

export NODE_ENV=production
export LOG_LEVEL=info
export LIMITS_FILE=$limits
export OBJECT_STORAGE_DRIVER=filesystem
export OBJECT_STORAGE_PATH=$work/files
# The API, balance-admin and the worker read the same switch, as the module sets it.
export DEMO_GROUP=$demo

step "balance-api (GROUP_CREATION=$groupCreation)"
API_ENV=production API_HOST=127.0.0.1 API_PORT=18787 TRUSTED_PROXY_HOPS=1 GROUP_CREATION=$groupCreation \
  balance-api > "$work/api.log" 2>&1 &
pids+=($!)
wait_for "the API" 90 curl -fsS http://127.0.0.1:18787/v1/healthz
cat "$work/api.log"

step "Caddy with the site generated from config/Caddyfile"
cat > "$work/Caddyfile" <<EOF
{
	admin off
	auto_https off
	http_port 18080
	storage file_system $work/caddy
}
http://localhost:18080 {
	import $site
}
EOF
caddy validate --config "$work/Caddyfile" --adapter caddyfile
caddy run --config "$work/Caddyfile" --adapter caddyfile > "$work/caddy.log" 2>&1 &
pids+=($!)
wait_for "Caddy" 30 curl -fsS http://localhost:18080/v1/healthz

health=$(curl -fsS http://localhost:18080/v1/healthz)
echo "health through Caddy: $health"
[ "$(jq -r .status <<<"$health")" = ok ]

curl -fsS -D "$work/index.headers" -o "$work/index.html" http://localhost:18080/
grep -qi '<div id="root"' "$work/index.html" || grep -qi '<script' "$work/index.html"
csp=$(grep -i '^content-security-policy:' "$work/index.headers" | tr -d '\r')
echo "$csp"
expected=$(grep -o "Content-Security-Policy \"[^\"]*\"" "$share/security-headers.caddy" | sed 's/^Content-Security-Policy "//; s/"$//')
[ "$csp" = "Content-Security-Policy: $expected" ] || [ "$csp" = "content-security-policy: $expected" ]
grep -qi '^permissions-policy: .*camera=(self)' "$work/index.headers"
grep -qi '^cache-control: no-cache' "$work/index.headers"
# Cross-origin isolation (COOP and COEP) lets the receipt reader use threads. Caddy sends what upstream's headers file says.
coep=$(grep -o 'Cross-Origin-Embedder-Policy "[^"]*"' "$share/security-headers.caddy" | sed 's/^[^"]*"//; s/"$//')
[ -n "$coep" ]
grep -qi "^cross-origin-embedder-policy: $coep" "$work/index.headers"
# The on-device reader files (PaddleOCR) under /ocr/ are versioned, so they are cached for a year and carry the same headers.
for f in det.onnx rec-en.onnx ort-wasm-simd-threaded.wasm ort.wasm.bundle.min.mjs; do
  rel=$(cd "$web" && find ocr -name "$f" -print -quit)
  [ -n "$rel" ] || { echo "missing /ocr/ file $f" >&2; exit 1; }
  curl -fsS -D "$work/ocr.headers" -o "$work/ocr.body" "http://localhost:18080/$rel"
  cmp -s "$work/ocr.body" "$web/$rel"
  grep -qi '^cache-control: public, max-age=31536000, immutable' "$work/ocr.headers"
  grep -i '^content-security-policy:' "$work/ocr.headers" | tr -d '\r' | grep -qiF "$expected"
  grep -qi '^cross-origin-opener-policy: same-origin' "$work/ocr.headers"
  grep -qi "^cross-origin-embedder-policy: $coep" "$work/ocr.headers"
  echo "/$rel ok"
done
# A client route falls back to index.html and is never cached.
curl -fsS -D "$work/g.headers" -o /dev/null http://localhost:18080/g
grep -qi '^cache-control: no-store' "$work/g.headers"
# The body limit of /v1: 3 MB.
head -c 3500000 /dev/zero > "$work/big"
code=$(curl -s -o /dev/null -w '%{http_code}' -X POST --data-binary "@$work/big" http://localhost:18080/v1/groups)
echo "POST of 3.5 MB to /v1/groups: $code"
[ "$code" = 413 ]

instance=$(curl -fsS http://localhost:18080/v1/instance)
echo "instance: $instance"
[ "$(jq -r .group_creation <<<"$instance")" = "$groupCreation" ]
if [ "$groupCreation" = operator ]; then
  code=$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' \
    -H 'Authorization: Bearer AAAAAAAAAAAAAAAAAAAAAA' --data '{}' http://localhost:18080/v1/groups)
  echo "public group create on a closed server: $code"
  [ "$code" = 403 ]
fi

if [ "$demo" = on ]; then
  step "the public demo group: GET /v1/demo, then a join with its link"
  demo_link=$(curl -fsS http://localhost:18080/v1/demo)
  demo_group=$(jq -er .group_id <<<"$demo_link")
  demo_token=$(jq -er .token <<<"$demo_link")
  curl -fsS -H "Authorization: Bearer $demo_token" "http://localhost:18080/v1/groups/$demo_group" > /dev/null
  echo "joined the demo group $demo_group"
else
  code=$(curl -s -o /dev/null -w '%{http_code}' http://localhost:18080/v1/demo)
  echo "GET /v1/demo with the demo off: $code"
  [ "$code" = 404 ]
fi

if command -v balance-admin >/dev/null; then
  step "balance-admin groups create, then a join through the API"
  created=$(GROUP_CREATION=$groupCreation balance-admin groups create --name 'Smoke test' --currency EUR \
    --member Alice --member Bob --base-url http://localhost:18080)
  echo "${created//t=*&/t=<token>&}"
  link=$(grep -o 'http://localhost:18080/g#[^ ]*' <<<"$created")
  fragment=${link#*#}
  token=$(tr '&' '\n' <<<"$fragment" | sed -n 's/^t=//p')
  group=$(tr '&' '\n' <<<"$fragment" | sed -n 's/^g=//p')
  joined=$(curl -fsS -H "Authorization: Bearer $token" "http://localhost:18080/v1/groups/$group")
  [ "$(jq -r .name <<<"$joined")" = 'Smoke test' ]
  echo "joined group $group through Caddy and the API"
  code=$(curl -s -o /dev/null -w '%{http_code}' -H 'Authorization: Bearer AAAAAAAAAAAAAAAAAAAAAA' \
    "http://localhost:18080/v1/groups/$group")
  [ "$code" = 401 ]
  balance-admin stats
  status=$(balance-admin demo status --json)
  echo "demo status: $status"
  [ "$(jq -r .demo_group <<<"$status")" = "$demo" ]
  if [ "$demo" = on ]; then
    [ "$(jq -r .group_id <<<"$status")" = "$demo_group" ]
    balance-admin demo reset
    [ "$(curl -fsS http://localhost:18080/v1/demo | jq -r .group_id)" != "$demo_group" ]
    echo "balance-admin demo reset made a new demo group"
  fi
else
  echo "== balance-admin is not in this build: skipped"
fi

step "balance-worker: one tick, health file written"
WORKER_ENV=production WORKER_TICK_SECONDS=10 WORKER_HEALTH_FILE=$work/worker-alive RATES_ENABLED=false \
  balance-worker > "$work/worker.log" 2>&1 &
pids+=($!)
wait_for "the worker's health file" 60 test -e "$work/worker-alive"
cat "$work/worker.log"

touch "$out"
echo "== all smoke checks passed"
