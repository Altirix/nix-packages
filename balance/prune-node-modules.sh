# Prunes a pnpm node_modules tree to what the balance server runs: the `dependencies` of the given workspace packages,
# plus tsx (the TypeScript loader the API and the worker start with), and whatever those need. Dev dependencies, the
# root's tooling (eslint, vitest, typescript) and type packages go. Sourced by server.nix in the install phase, with
# the copied tree as the working directory and the workspace folders as arguments.
# shellcheck shell=bash
prune_node_modules() {
  local ws name dep target id sibling
  declare -A seen=()
  declare -A drop=()
  local -a queue=()

  # Names never followed: every dev dependency of the kept workspaces except tsx.
  for ws in "$@"; do
    while IFS= read -r name; do
      [ -n "$name" ] && [ "$name" != tsx ] && drop[$name]=1
    done < <(node -e 'for (const n of Object.keys(require(process.argv[1]).devDependencies ?? {})) console.log(n)' \
      "$PWD/$ws/package.json")
  done

  # Top-level entries of each workspace: keep its dependencies (and tsx in apps/), remove the rest.
  for ws in "$@"; do
    declare -A wanted=()
    while IFS= read -r name; do
      [ -n "$name" ] && wanted[$name]=1
    done < <(node -e 'for (const n of Object.keys(require(process.argv[1]).dependencies ?? {})) console.log(n)' \
      "$PWD/$ws/package.json")
    case "$ws" in apps/*) wanted[tsx]=1 ;; esac
    rm -rf "$ws/node_modules/.bin"
    for dep in "$ws"/node_modules/* "$ws"/node_modules/@*/*; do
      [ -L "$dep" ] || continue
      name=${dep#"$ws"/node_modules/}
      if [ -n "${wanted[$name]:-}" ]; then
        queue+=("$(readlink -f "$dep")")
      else
        rm "$dep"
      fi
    done
    unset wanted
  done

  # The root package's own entries are its dev tooling.
  find node_modules -mindepth 1 -maxdepth 1 ! -name .pnpm -exec rm -rf {} +

  # Walk the virtual store: a package in .pnpm/<id>/node_modules/<name> finds its dependencies as siblings there.
  while [ "${#queue[@]}" -gt 0 ]; do
    target=${queue[0]}
    queue=("${queue[@]:1}")
    case "$target" in */node_modules/.pnpm/*) ;; *) continue ;; esac
    id=${target#*/node_modules/.pnpm/}
    id=${id%%/*}
    [ -n "${seen[$id]:-}" ] && continue
    seen[$id]=1
    for sibling in node_modules/.pnpm/"$id"/node_modules/* node_modules/.pnpm/"$id"/node_modules/@*/*; do
      [ -L "$sibling" ] || continue
      name=${sibling#node_modules/.pnpm/"$id"/node_modules/}
      if [ -n "${drop[$name]:-}" ] || [[ "$name" == @types/* ]]; then
        rm "$sibling"
      else
        queue+=("$(readlink -f "$sibling")")
      fi
    done
  done

  for dep in node_modules/.pnpm/*; do
    id=${dep#node_modules/.pnpm/}
    [ "$id" = node_modules ] && continue
    [ -n "${seen[$id]:-}" ] || rm -rf "$dep"
  done
  # Links into removed packages (the hoisted fallback folder, .bin entries).
  find node_modules -xtype l -delete
  echo "kept ${#seen[@]} packages in node_modules/.pnpm"
}
