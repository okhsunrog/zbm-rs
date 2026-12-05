# Development and the VM harness

The workspace contains the boot-domain library (`crates/core`), the executable
and terminal interface (`crates/tui`) and image/VM tooling (`xtask`). Runtime and
ownership boundaries are described in [the architecture](architecture.md).

## Local checks and preview

Enter `nix develop` for the pinned Rust toolchain and native dependencies,
including OpenSSL and pkg-config. This keeps C compilation and dependency
discovery within the same Nix environment on non-NixOS hosts.

```sh
cargo fmt --all --check
cargo test --workspace --all-features --locked
cargo clippy --workspace --all-targets --all-features --locked -- -D warnings
cargo run -p zbm-rs -- --manager --preview
cargo xtask smoke --run target/vm/smoke-001
cargo xtask smoke --run target/vm/lifecycle-001 --lifecycle
```

Build `result-test` first using [the test image profile](build.md#efi-images). Every run uses a fresh folder and its own disposable disk.
Smoke owns and reaps QEMU even on failure/interruption. Add `--failures` to
exercise isolated mount/Bootspec failures, Shell during a blocked mount,
operation timeout/restart reconciliation, and Power off during a blocked mount.
The lifecycle variant
also checks abort/panic/SIGSEGV, actual terminal damage/restoration, manager
restart, PID-1 signal forwarding, adopted-child reaping, CLOEXEC, deliberately
leaked descriptors and failed-kexec classification. The separate `boot-smoke`
scenario proves successful handoff into the selected installed generation.

The explicit host-only SCSI fixture exercises the disk frontend omitted by a
controller-only hardware manifest:

```sh
nix build .#zbm-rs-efi-test-host-only-scsi --out-link result-scsi
cargo xtask smoke --image result-scsi --run target/vm/scsi-new --port 2231 --scsi
```

Interactive boot stays in a tracked foreground terminal/session. Other controls
run from another terminal:

```sh
cargo xtask vm --run target/vm/dev-001 boot
cargo xtask vm --run target/vm/dev-001 status
cargo xtask vm --run target/vm/dev-001 screen
cargo xtask vm --run target/vm/dev-001 screen --text
cargo xtask vm --run target/vm/dev-001 key r
cargo xtask vm --run target/vm/dev-001 screenshot target/vm/dev-001/screen.png
cargo xtask vm --run target/vm/dev-001 logs
cargo xtask vm --run target/vm/dev-001 ssh 'cat /run/zbm-rs/supervisor.log'
cargo xtask vm --run target/vm/dev-001 stop
```

Boot defaults to KVM/OVMF, with matched firmware paths on Arch/Debian/Ubuntu.
Use --tcg without KVM, --direct to skip EFI during Linux iteration, --image to
select another Nix result, and --port to change the loopback SSH port (2228).
SSH commands have a 30-second guest and 35-second host deadline.

## Installed-OS boot acceptance

The NixOS fixture contains two real generations. The harness installs their
closures from a read-only fixture disk onto a fresh disposable ZFS disk, selects
an older generation through the real keyboard and requires its exact system
closure, root dataset and a new boot ID before clean poweroff.

```sh
nix build .#zbm-rs-efi-test --out-link result-test
nix build .#zbm-rs-boot-fixture --out-link result-fixture
cargo xtask boot-smoke --image result-test --fixture result-fixture \
  --run target/vm/nixos-new --tcg
```

Specialisation acceptance selects a named child through the real menu after a
manager restart, then checks its exact closure and variant marker:

```sh
nix build .#zbm-rs-boot-fixture-specialisations --out-link result-specialisations
cargo xtask boot-smoke --specialisation --image result-test \
  --fixture result-specialisations --run target/vm/specialisation-new --port 2232
nix build .#checks.x86_64-linux.native-nixos
# Same fixture; verify that K initially selects current generation's Niri variant.
nix build .#zbm-rs-efi-test-preferred --out-link result-preferred
cargo xtask boot-smoke --specialisation --image result-preferred \
  --fixture result-specialisations --run target/vm/preferred-new --port 2233
```

The native NixOS check additionally signs and installs parent and child together
with disposable runtime keys, boots both
with different home datasets, and verifies restoration of prepared links when a
child-only runtime initrd secret is missing. Installer regression checks run with
`uv run --offline --no-project python nix/check-nixos-install.py`.

Snapshot acceptance needs a writable-import test profile. It verifies the clone
root and preserves the source dataset and snapshot:

```sh
nix build .#zbm-rs-efi-test-snapshot --out-link result-snapshot
cargo xtask boot-smoke --snapshot --image result-snapshot --fixture result-fixture \
  --run target/vm/snapshot-new
```

The Arch fixture uses a sanitized mkarchiso staging tree, a real ZFS-root
mkinitcpio image and a disposable disk. Build it from the matching
[archinstall_zfs](https://github.com/okhsunrog/archinstall_zfs) output:

```sh
uv run --no-project python xtask/fixtures/build_arch.py \
  /path/to/mkarchiso/workdir/x86_64/airootfs target/arch-fixture-new --sudo
cargo xtask arch-smoke --image result-snapshot --fixture target/arch-fixture-new \
  --run target/vm/arch-live-new --mode live
```

The ordinary smoke uses separate target, encrypted-keysource and unrelated pools.
It verifies unlock/discovery progress and refreshes only the two dependency pools,
then checks full rescan and manager restart. It includes demand-driven encrypted
keysource unlock and RAM-key
cleanup. Live Arch acceptance also checks countdown cancellation and then boots
the system directly from the environment menu. Add `--autoboot` to finish the
same live fixture through immediate boot instead. These are disposable initramfs
configuration changes; the harness never changes host loader settings.

Use fresh run directories with `--mode snapshot`, `rollback`, `clone` or `promote`
for the other Arch paths. This tests a staged boot environment, rather than the
installer wizard. Rollback checks cancellation, modified Enter, dependent-clone
protection and read-only policy before restoring data and booting the result.

Protected acceptance uses [the separate signing workflow](security-testing.md).

## Observing a VM

On systems without firmware under `/usr/share`, set `ZBM_OVMF_CODE` and
`ZBM_OVMF_VARS` to a matching OVMF CODE/VARS pair before invoking the harness.
The VARS template is copied into each fresh run directory; it is never modified.

Production keeps root-only supervisor and manager stderr logs under
`/run/zbm-rs/`, with a bounded event log at `events.jsonl`. Optional VM serial
mirroring is best effort; an absent or unusable UART must never terminate the
manager. Enforced recovery offers `L` + Enter for a read-only paged viewer.
RAM logs disappear after reboot. Enable `diagnostics.esp_partuuid` to retain a
bounded failure report on the explicitly selected ESP; see
[configuration](configuration.md). The lifecycle scenario hotplugs a disposable
GPT/FAT disk, injects errors, shuts the VM down, then reads the report from the
disk image on the host. It also verifies readiness with an unusable UART node.
Host tools `sfdisk`, `mkfs.fat`, `mtype` and `mcopy` are required for this scenario.

`screen` returns instrumented application state. `screen --text` reads the actual
virtual terminal through `/dev/vcs1`; PNG capture is a separate observation.
The screenshot command pauses a running guest while capturing stable frames and
then resumes it. Preserve logs and captures from failed runs for diagnosis.

## Working conventions

- Use Rust 2024 and add Rust dependencies with `cargo add`.
- Run Python tooling with `uv run`; manage its dependencies with `uv add`.
- Keep boot-domain models and policy in core, input/rendering in tui, and VM
  lifecycle/control in xtask. Reuse the published zfskit crate for ZFS operations.
- Validate new boot behavior in the persistent harness with disposable guest
  disks and explicit fixture inputs. Host disks, keys, caches and hostid stay out.
- Run QEMU as a tracked foreground process. Reap owned QEMU/swtpm children on
  success, interruption and failure; use a fresh directory for each scenario.
- Discovery reads state. Import, mount, key loading and destructive operations
  require an explicit action and policy.

The ordinary CI workflow builds Nix images and runs unsigned lifecycle/failure,
resume, SCSI, NixOS-root, native-NixOS, specialisation and snapshot scenarios. Protected-image tests use the separate
[owner signing and Secure Boot workflow](security-testing.md).

[Repository instructions](AGENTS.md) record the detailed maintenance rules.
