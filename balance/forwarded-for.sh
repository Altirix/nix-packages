# What X-Forwarded-For Caddy sends to the API with the site caddy.nix generates, run in the Nix build sandbox by
# forwarded-for.nix. The API is replaced by a Caddy site that answers with the header it got. Clients differ by their
# loopback address: 127.0.0.2 stands for a proxy in front of Caddy, 127.0.0.3 for anyone else. Each of them sends a
# header of its own, as a proxy would and as a client that wants another address would.
# shellcheck shell=bash disable=SC2154 # direct, proxied and out come from the derivation.
set -euo pipefail

work=$TMPDIR/forwarded-for
mkdir -p "$work"
export HOME=$work

pids=()
cleanup() {
  for p in "${pids[@]}"; do kill "$p" 2>/dev/null || true; done
}
trap cleanup EXIT

# Starts a Caddy with one site on `port`, from the site file `site`, with `global` in its global options.
start_caddy() {
  local name=$1 port=$2 site=$3 global=$4
  cat > "$work/$name.Caddyfile" <<CADDY
{
	admin off
	auto_https off
	storage file_system $work/$name
	$global
}
http://127.0.0.1:$port {
	import $site
}
CADDY
  caddy validate --config "$work/$name.Caddyfile" --adapter caddyfile
  caddy run --config "$work/$name.Caddyfile" --adapter caddyfile > "$work/$name.log" 2>&1 &
  pids+=($!)
}

wait_for() {
  local url=$1
  for _ in $(seq 1 30); do
    if curl -fs -o /dev/null "$url"; then return 0; fi
    sleep 1
  done
  echo "timed out waiting for $url" >&2
  cat "$work"/*.log >&2
  return 1
}

# The header the API would get for a request from the loopback address `from` that sends `sent`.
seen() {
  local port=$1 from=$2 sent=$3
  curl -fsS --interface "$from" -H "X-Forwarded-For: $sent" "http://127.0.0.1:$port/v1/seen"
}

expect() {
  local what=$1 got=$2 want=$3
  echo "$what: '$got'"
  if [ "$got" != "$want" ]; then
    echo "expected '$want'" >&2
    exit 1
  fi
}

# In place of the API: answers with the X-Forwarded-For it got.
cat > "$work/echo.caddy" <<'CADDY'
respond "{header.X-Forwarded-For}"
CADDY
start_caddy echo 18787 "$work/echo.caddy" ""
wait_for http://127.0.0.1:18787/

# Clients connect to Caddy (trustedProxyHops = 1): the header is the client's address, whatever it sent.
start_caddy direct 18080 "$direct" ""
wait_for http://127.0.0.1:18080/v1/seen
expect "no proxy in front, a client that sends a header" "$(seen 18080 127.0.0.3 203.0.113.7)" 127.0.0.3

# A proxy in front (trustedProxies, trustedProxyHops = 2): the proxy's header stays and its address follows, so the
# second entry from the right is the client the proxy saw. Anyone else's header is still replaced: the API then finds
# fewer entries than hops and falls back to the address of Caddy, never to the one the client wrote.
start_caddy proxied 18081 "$proxied" "servers {
		trusted_proxies static 127.0.0.2
	}"
wait_for http://127.0.0.1:18081/v1/seen
expect "behind a proxy, from the proxy" "$(seen 18081 127.0.0.2 203.0.113.7)" "203.0.113.7, 127.0.0.2"
expect "behind a proxy, from anyone else" "$(seen 18081 127.0.0.3 203.0.113.7)" 127.0.0.3

touch "$out"
echo "== X-Forwarded-For is as the API expects"
