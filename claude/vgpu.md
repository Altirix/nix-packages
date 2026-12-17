# vGPU notes

Ported from vgpu4nixos fd1fe577e07e (December 2026) because it lagged nixpkgs twice in one week:
the Linux 6.12.120 irqbypass backport and nixpkgs' kmodigest module signing.

## What was tested

- `vgpu-module-host`, `vgpu-module-guest`, `vgpu-assertions` evaluate. Mutation check: removing the zip from
  `system.extraDependencies`, or setting `kmodigest = ""`, makes the host check fail with its message.
- The signing step, outside this repo: a small out-of-tree module copied with `cp` (as builder.sh does) and aggregated
  with the 6.12.120 kernel's modules fails with `cat: misc/hello.ko.cer: No such file or directory`; with
  `kmodigest <module>.ko` it builds.
- The irqbypass substitution was checked on the 19.6 host source in a sandboxed `runCommand` (nix-config #80).

## Not tested here

- The full driver build: the GRID zip is not public. It is first built on the lab's vGPU host.
- `gridd-unlock-patcher`: its GitLab host (git.collinwebdesigns.de) is blocked in the cloud sessions, and nixpkgs
  now has LIEF 1.0, upstream pinned 0.16.6. Build it before a guest sets `griddUnlock.rootCaFile`.
