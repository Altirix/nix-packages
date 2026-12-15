<!--
How to fill this in:
- Write short, active sentences. Use tables for facts and code blocks for commands.
- Keep every section. Write "None." when a section does not apply.
- Give secret names, files and commands. Never write a secret value here.
- Keep this repo generic: examples use example.com and 192.0.2.0/24, never a lab value.
- Delete these comments before you open the pull request.
-->

## Summary

<!-- What changes and why, in two to four sentences. Link the issue or the PR this follows. -->

## Changelog

<!-- One line for each change a reader of `git log` must know. Remove a heading that has no lines. -->

### Added

-

### Changed

-

### Removed

-

### Fixed

-

## Packages

<!-- Every package whose output changes. "Rebuild" is "heavy" for KiCad, Ghidra, REA and others that take long. -->

| Package | Old | New | Rebuild | Why |
|---|---|---|---|---|
| | | | | |

## Module options

<!--
Changes to a NixOS module (for example `services.balance`). A renamed or removed option, or a new default,
breaks users of this flake. Give the old and new option and what a user must change.
-->

| Option | Change | What a user must do |
|---|---|---|
| | | |

## Secrets

<!--
New or changed options that take a secret file path, and CI secrets or variables (ATTIC_TOKEN, ATTIC_PUBLIC_KEY).
Give the command that makes each secret. The value goes in the consumer's sops file, not here.
-->

| Where | Name | Action | Format | Generate |
|---|---|---|---|---|
| module option / CI secret / CI variable | | add / rotate / remove | | `<command>` |

## After merge in Altirix/nix-config

<!--
nix-config pins a commit of main. Its weekly lock update moves it, or bump it by hand.
Name the hosts that use the changed packages or module, and any nix-config change this needs
(new options to set, secrets to add). Write "None." when nix-config needs nothing.
-->

```sh
nix flake update nix-packages
nix flake check --no-build
homelab-deploy switch <host>
```

## Testing

<!-- What ran and what you checked. Tick only what ran. -->

- [ ] `nix build .#<package>`
- [ ] `nix flake check`
- [ ] Ran the program or the VM test: <!-- what you checked -->

## Checklist

- [ ] No lab value (domains, addresses, host names, Kanidm) in packages, modules or docs
- [ ] `upstream.toml` has an entry for a new package
- [ ] The `.nix` file says where the source comes from and how to bump it
- [ ] Docs changed with the code (README, the package's README)
- [ ] Notes for AI sessions are in `claude/`, and no human doc links to them
