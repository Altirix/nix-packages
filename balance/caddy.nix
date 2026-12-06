# The Caddy site for balance, cut from upstream's own config/Caddyfile and config/security-headers.caddy (installed in
# balance-server's share/balance), so the NixOS host and upstream's Docker image serve the same headers, CSP, body
# limits, SSE flush and cache rules. Only the placeholders change: the API address, the web root and the path of the
# header file, and with a proxy in front of Caddy (`behindProxy`) the line that sets X-Forwarded-For goes. The build
# fails when one of them is no longer in config/Caddyfile, so a change there can't silently drift from what the module
# serves.
#
# The result is a file with the body of the site block (no address line, no global options), for
# services.caddy.virtualHosts.<domain>.extraConfig = "import <file>". The global block of config/Caddyfile (admin off,
# ports 8080 and 8443) is for the container and is not used.
{ runCommand }:
{
  # Directory holding Caddyfile and security-headers.caddy (balance-server's share/balance).
  configDir,
  # host:port of the API.
  upstream,
  # The web app's static files.
  webRoot,
  # Another proxy sits in front of Caddy (module.nix, trustedProxies). config/Caddyfile always replaces
  # X-Forwarded-For with the address that connected, which behind a proxy is the proxy's for every client. Without
  # that line Caddy follows its own rule: it keeps the header a trusted proxy sent and adds that proxy's address, and
  # still replaces the header of anyone else.
  behindProxy ? false,
}:
runCommand "balance-site.caddy" { inherit configDir upstream webRoot behindProxy; } ''
  caddyfile=$configDir/Caddyfile
  headers=$configDir/security-headers.caddy
  forwardedFor='header_up X-Forwarded-For {remote_host}'
  for marker in '{$SITE_ADDRESS:localhost} {' 'import security-headers.caddy' '{$API_UPSTREAM:api:8787}' '{$WEB_ROOT:/srv/web}' "$forwardedFor"; do
    if ! grep -qF -- "$marker" "$caddyfile"; then
      echo "config/Caddyfile no longer has '$marker': update balance/caddy.nix of nix-packages" >&2
      exit 1
    fi
  done
  test -s "$headers"

  # The body of the site block: from the line after the address to the closing brace in column 0.
  awk '
    $0 == "{$SITE_ADDRESS:localhost} {" { inside = 1; next }
    inside && $0 == "}" { exit }
    inside { print }
  ' "$caddyfile" > body
  grep -q 'reverse_proxy' body

  {
    echo "# Generated from config/Caddyfile of balance by caddy.nix of nix-packages."
    sed \
      -e "s|import security-headers.caddy|import $headers|" \
      -e "s|{\$API_UPSTREAM:api:8787}|$upstream|" \
      -e "s|{\$WEB_ROOT:/srv/web}|$webRoot|" \
      ''${behindProxy:+-e "/$forwardedFor/d"} \
      body
  } > $out
  if [ -n "$behindProxy" ] && grep -q 'header_up X-Forwarded-For' $out; then
    echo "the site block still sets X-Forwarded-For behind a proxy:" >&2
    grep -n 'header_up X-Forwarded-For' $out >&2
    exit 1
  fi
  if grep -q '{\$' $out; then
    echo "an environment placeholder is left in the site block:" >&2
    grep -n '{\$' $out >&2
    exit 1
  fi
''
