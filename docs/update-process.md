# Omarchy update process

This document describes the supported product and desktop-overlay update paths. `omarchy-installation-type` selects exactly one from the root-owned descriptor at `/etc/omarchy/installation.conf`; product packages provide a compatibility fallback for systems installed before that descriptor existed. Conflicting, malformed, or unregistered checkout-only states fail closed with a targeted repair instead of guessing which updater should run.

It covers the blessed update path plus what happens when a product user attempts to bypass it:

1. `omarchy update` — the blessed interactive Omarchy update flow.
2. `sudo pacman -Syu` — guarded by Omarchy and aborted with instructions unless
   the user explicitly bypasses the guard.

The design goal is:

- `omarchy update` owns the visible update pipeline: package transaction,
  migrations, post-update hooks, update-state refresh, and restart checks.
- Migrations run per-user after pacman finishes, because they may need `$HOME`,
  DBus/session state, a graphical session, sudo, or user interaction.
- Users who bypass `omarchy update` are nudged back by the pacman guard; if they
  explicitly bypass it, their session is notified when migrations are pending.

## State and coordination files

| Path | Owner | Purpose |
| --- | --- | --- |
| `${XDG_RUNTIME_DIR}/omarchy-update.lock` | user | Prevent overlapping update runs. Owned by `omarchy-update-lock`; compatibility wrappers inherit/respect it. If no runtime directory is available, the helper uses the validated mode-0700 `/tmp/omarchy-$UID/` fallback. |
| `${XDG_RUNTIME_DIR}/omarchy-update-stay-awake/` | user | Private mode-0700 inhibitor coordination state. If no runtime directory is available, the helper uses the validated mode-0700 `/tmp/omarchy-$UID/` fallback. |
| `/tmp/omarchy-update.log` | user | Transcript of `omarchy update`, used by `omarchy-update-analyze-logs`. |
| `/etc/omarchy/installation.conf` | root | Installation type and, for a desktop overlay, its owning user and canonical stage ledger. Written as `KEY=value` with bare literal values — it is parsed, never sourced, so quoted shell assignments are rejected. |
| `~/.local/state/omarchy/current/` | user | Generated active theme, selected theme name, and current background symlink. |
| `~/.local/state/omarchy/migrations/` | user | Per-user migration markers. |
| `~/.local/state/omarchy/desktop-overlay-migrations/` | user | Per-user baseline sentinel and markers for the independent desktop-overlay migration stream. |
| `~/.local/state/omarchy/reboot-required` | user | Optional reboot marker checked by `omarchy-update-restart`. |
| `~/.local/state/omarchy/restart-*-required` | user | Optional service/app restart markers checked by `omarchy-update-restart`. The shell needs no marker: it is restarted unconditionally after every update. |

## Migration layout

See [`migrations.md`](../agents/skills/migrations.md) for the full migration model, authoring
guidelines, and troubleshooting notes.

Migrations live in:

```text
migrations/*.sh
```

They run as the current user through:

```bash
omarchy-migrate
```

Completion state is per-user:

```text
~/.local/state/omarchy/migrations/<migration filename>
```

Every user gets a chance to run every migration. Migrations run as the user;
privileged work should invoke the appropriate helper or privilege prompt.
Migrations must be idempotent; if one user already applied a machine-wide repair,
the migration should no-op for other users.

When invoked by the update, migrations share its single sudo authorization. The standalone migration runner has its own security changes in the migration-boundary PR; this update change does not establish that standalone boundary. Historical migrations remain strictly ordered.

For watchers and diagnostics, `omarchy-migrate --pending` prints pending
migration names and exits `0` when any are pending. When no migrations are
pending, it prints nothing and exits non-zero.

`omarchy-overlay-migrate --pending` reports the same way but separates the two non-zero cases, so a watcher cannot read a broken overlay as a healthy one: `0` when migrations are pending, `1` when none are, and `2` when the query could not be answered at all (a missing baseline sentinel, a non-overlay installation, an unreadable descriptor, or a failure propagated by `omarchy-installation-type` or `omarchy-overlay-stages`). Both commands accept `--check` as an alias for `--pending`.

## Product raw pacman guard

The `omarchy` package installs an ALPM pre-transaction hook alongside its guard
binary:

```text
/usr/share/libalpm/hooks/00-omarchy-update-guard.hook
/usr/bin/omarchy-update-pacman-guard
```

It triggers on package upgrades and runs:

```bash
omarchy-update-pacman-guard
```

The guard detects direct pacman system-upgrade commands like `pacman -Syu` or
`pacman --sync --refresh --sysupgrade`. If the upgrade was not launched by an
Omarchy update command, the hook exits non-zero with `AbortOnFail`, which stops
the transaction before packages are changed.

`omarchy-update-system-pkgs`, `omarchy-refresh-pacman`, `omarchy-reinstall-pkgs`,
and `omarchy-channel-set` run pacman through the hidden `omarchy-update-pacman`
helper (the v4 upgrader sets `OMARCHY_UPDATE_PACMAN=1` directly):

```bash
sudo env OMARCHY_UPDATE_PACMAN=1 systemd-run --scope --quiet --collect pacman ...
```

so the guard allows Omarchy-owned update flows. The `systemd-run --scope`
wrapper registers the transaction as a PID 1 scope: upgrading systemd reexecs
the system and user managers mid-transaction, and a pacman left inside a
user-session scope can be SIGKILLed by that reexec. On unbooted systems (such
as the installer chroot) the helper runs pacman directly. A user can intentionally bypass
the guard with:

```bash
sudo env OMARCHY_ALLOW_DIRECT_PACMAN=1 pacman -Syu
```

The guard does not start `omarchy update` itself because pacman is already in a
transaction setup path; it only aborts with instructions.

The `omarchy` package also installs ALPM hooks for `omarchy-settings` / `omarchy-settings-dev` installs and upgrades. The pre-transaction hook runs `omarchy-hyprland-reload-guard pause` to disable live Hyprland config reloads while `/usr/share/omarchy/default/hypr/**` is replaced. The post-transaction hook runs `omarchy-hyprland-reload-guard resume`, forces one `hyprctl reload`, and restores the session's previous `misc.disable_autoreload` and `debug.suppress_errors` values. A session whose Hyprland binary the same transaction replaced is left paused with errors hidden instead: it predates the new config, and both settings go away when it restarts on the new binary.

## Path 1: `omarchy update`

High-level flow:

```text
omarchy-update
  ├─ ensure transcript logging through script(1) → /tmp/omarchy-update.log
  ├─ omarchy-update-lock
  │    └─ acquire the update lock and run omarchy-update inside it
  ├─ omarchy-installation-type
  ├─ product
  │    ├─ omarchy-update-requires-free-space
  │    ├─ confirmation, cache prune, and snapshot
  │    ├─ product checkout/package update, product migrations, hooks, AUR, mise, and orphan handling
  │    └─ log analysis, status refresh, and restart handling
  └─ desktop_overlay
       └─ omarchy-update-overlay
```

The product path retains this flow:

```text
omarchy-update (product)
  ├─ omarchy-update-requires-free-space
  │    ├─ abort below the configured free-space threshold on /
  │    └─ on LVM/XFS, fail closed at 80% thin-pool data or 70% metadata usage
  ├─ confirm unless -y
  ├─ authorize sudo once, then keep the timestamp fresh in the background
  ├─ omarchy-update-pkg-prune
  │    └─ trim the pacman cache to two versions per package, deliberately
  │       before the snapshot since the cache lives on the snapshotted subvolume
  ├─ create snapper snapshot (skipped silently without snapper; snapper
  │  installed but unconfigured fails the snapshot loudly, pointing at
  │  install/config/snapper.sh, and the update continues without one)
  ├─ omarchy-update-stay-awake start
  ├─ run system-package updates
  ├─ pair Apple Silicon graphics packages with linux-aurora 7.3 or later
  ├─ restart the shell when migrations are pending, so they reach current code
  ├─ run migrations
  ├─ automatically remove orphan packages and run log analysis
  ├─ clear the shell update indicator: the update just installed what it showed
  ├─ restart marked services and the shell
  ├─ run the post-update hook, then update mise tools (a failed tool update
  │  warns and the update continues)
  ├─ update AUR packages (a failed AUR update warns and the update continues)
  ├─ omarchy-update-boot, then stop the keepalive
  │    └─ the platform's boot package proves the boot files boot the updated system
  ├─ omarchy-update-stay-awake stop
  │    └─ release the sleep inhibitor and restore shell idle state, if changed
  └─ offer the unprivileged reboot prompt, only when the boot files were verified
```

Important behavior:

- `omarchy update`, `omarchy-refresh-pacman` and `omarchy-channel-set` are ordinary scripts that run with the caller's environment, so hooks and mise see the user's own PATH. They gain no privilege of their own beyond the `sudo` calls they make.
- In dev-link mode, `omarchy update` fast-forwards the active checkout from its configured upstream before changing system packages or running migrations.
- Sudo behaves as it does everywhere else: one password is good for 10 minutes in the same terminal (`etc/sudoers.d/omarchy-sudo-timeout`), and no Omarchy command invalidates it. The update asks once right after confirmation (it runs inside `script`'s own pseudo-terminal, so a password typed in the calling terminal does not carry in), then a background keepalive refreshes the timestamp every minute so long downloads, migrations, hooks, AUR builds, and mise never outlast it. If the keepalive cannot refresh (for example after an NTP clock step or a revoked temporary passwordless sudo grant invalidates sudo's timestamp), it warns, sends a critical sticky desktop notification, and records the loss so the next privileged step boundary re-authenticates before starting work, clearing the notification once re-authenticated or when the update exits. Failed re-authentication stops a required step. If authorization fails for AUR updates, the updater skips them and continues to boot verification. Every step shares that authorization, and the keepalive stops after the boot check. The authorization runs a command rather than `sudo -v`, so passwordless sudo still needs no prompt. Stay-awake reuses a cached authorization non-interactively when it has no terminal, rather than asking through polkit.
- AUR packages build against the upgraded system, so they run after it, under the same authorization as everything else.
- Sleep inhibition authenticates before detaching, drops the held command back to the caller, and closes both update lock descriptors before the persistent process starts. Cleanup accepts only caller-owned, mode-0600, single-link state and revalidates the recorded PID, process start time, owner, and random token immediately before every signal.
- Channel switching swaps the `omarchy`/`omarchy-dev` pair with a direct `pacman -S`, since the refresh before it can already have installed an older release without this tree's helpers, then hands off to the destination's own `omarchy update`.
- `-y` exports `OMARCHY_UPDATE_UNATTENDED=1` and suppresses Omarchy confirmation prompts. Conflict handoff reports and skips instead of blocking. Orphan packages are automatically removed during every update. Privileged commands still require the one sudo authorization.
- The storage preflight runs before confirmation, package-cache pruning, and snapshot creation. Btrfs systems use only the 10 GiB filesystem free-space check. An LVM/XFS system also queries its configured root thin pool through `sudo lvs` under the C locale and fails closed if the pool cannot be queried or parsed. `OMARCHY_UPDATE_FORCE=1` remains the explicit emergency bypass for both checks.
- The LVM/XFS data gate blocks at 80% because the installed `omarchy-thin` profile asks dmeventd to autoextend at that point. Healthy monitored pools should grow first and fall to roughly 67%; seeing 80% during update preflight means the VG reserve is exhausted, autoextension failed, or monitoring is not working. A benign race while dmeventd extends can block once, so the command asks the user to retry in a minute. At the spike's approximately 50 GiB pool size, a 20% extension is approximately 10 GiB, intentionally matching the filesystem free-space margin.
- The metadata gate blocks earlier at 70% because thin metadata exhaustion has a more difficult and potentially unrepairable recovery path, while metadata consumption follows mappings and fragmentation rather than filesystem bytes and is therefore harder to forecast.
- The free-space requirement uses a 10 GiB threshold and stops the update before
  confirmation when it is not met. If free space cannot be determined, the
  check is silently skipped. Set `OMARCHY_UPDATE_FORCE=1` to bypass the check.
- `omarchy update` checks/runs migrations in the same visible terminal via
  `omarchy-migrate` after pacman finishes.
- A failure should leave enough output in `/tmp/omarchy-update.log` and the
  terminal transcript to debug.
- The boot check is the [lifecycle dispatch](lifecycle-dispatch.md) operation `update-verify`, a no-op on platforms whose boot chain needs no handling of its own, x86 included: nothing runs and nothing asks for root. It is the last sudo-capable step, after AUR packages, so it also covers the initramfs rebuilds they trigger. When it fails, the update finishes its remaining steps, then exits non-zero without the reboot prompt: the update is not finished. A machine without its platform's boot package at all predates it: the update warns that its boot files were not verified and finishes. There is no check before the packages change: where `omarchy-hw-platform` can't tell the platform, the update installs its packages, and the update then fails verification, without the reboot prompt.

### Desktop-overlay path

A desktop overlay is a checkout-backed Omarchy desktop installed without the `omarchy`, `omarchy-dev`, `omarchy-settings`, or `omarchy-settings-dev` product packages. `omarchy overlay setup` records successful stages in `/etc/omarchy/installation.conf`; `omarchy overlay register` adopts an existing overlay only after every named stage passes its read-only probe. Adopting `display-manager` additionally requires the original active rollback transaction, so registration cannot manufacture a meaningless post-install baseline from Omarchy's own login-screen files. Artifact reconciliation requires that same transaction, and setup refuses an already-configured Omarchy greeter when its original transaction is missing. Setup tells that greeter by any file only this stage creates being there, or by greetd's configuration running it, not by the installed files matching the checkout, so a login screen an older release installed, or one partly cleaned away, is recognized too. When it cannot tell, because greetd's configuration or a directory on the way cannot be read, it stops. The stage's sudoers grant, which only root can look for, is looked for as root before a new transaction records anything. The descriptor also records the owning user, and overlay updates refuse to run as another user.

An existing checkout-backed desktop can be adopted directly from its checkout before its commands are on `PATH`:

```bash
./bin/omarchy-overlay-register core link config audio files connectivity capture power lock session-entry display-manager
```

Omit any stage that is not installed, then add it later with `omarchy overlay setup <stage>...`. A stale, malformed, or obsolete product descriptor can be replaced explicitly with `./bin/omarchy-overlay-register --repair <stage>...`; repair runs the same stage probes before writing the replacement and never guesses from the old descriptor. A desktop overlay registered to another user must be managed as that user; repair does not transfer ownership or relocate their state. Migration baselining is independent of the descriptor: if the per-user `.baseline-established` sentinel is present, repair preserves pending migrations; if the sentinel and markers were removed together, repair establishes a fresh baseline before writing the descriptor.

The `display-manager` stage runs upstream's greetd login screen ([`boot-splash.md`](boot-splash.md#the-login-screen)) without the product tree it expects at `/usr/share/omarchy/default/splash`. Root and greetd's `greeter` user never run or read the user-writable checkout, so the stage renders root-owned copies, with that path rewritten, of what the login screen needs:

- `/usr/local/share/omarchy-overlay/splash`: `greeter`, `greeter.lua`, `layouts`, `login-session`, `login-session.env`, and `ui/`. The rest of `default/splash` is the boot splash, which stays the host's along with the rest of its boot chain. A source that names any other path under `/usr/share/omarchy` or `/usr/bin/omarchy-*` is refused before anything is written. `splash` is a link to one complete release in `splash.d/`: setup and update-time artifacts install a new release beside the running one and check every file and its mode. They then record the switch as `splash.d/pending`, point `splash.d/previous` at the running release, and switch the `splash` link, each in a single rename, and finally drop the record. An interrupted or failed publication leaves greetd on a complete release, and the next run finishes a recorded switch before anything else, so `previous` always names the release last replaced, the last one that worked. Releases are never deleted: they are small, and older ones, or partial ones an interrupted publication left, accumulate in `splash.d/` until removed by hand. Remove them only while no overlay setup or update is running and no switch is pending: if `splash.d/pending` exists, first finish that switch with `omarchy overlay setup artifacts display-manager` (or `omarchy update`). Then any release that neither `splash`, `splash.d/previous`, nor `splash.d/pending` names can be removed with `sudo rm -rf /usr/local/share/omarchy-overlay/splash.d/<id>`. The transaction's baseline for these paths is still the state from before greetd, and rollback removes `splash.d` whole.
- `/usr/local/share/omarchy-overlay/login-recover` and `/usr/local/share/omarchy-overlay/wait-drm`: copies of `omarchy-system-login-recover` and `omarchy-system-wait-drm`, run by root-owned drop-ins named `10-omarchy-overlay-login-recover.conf` for `systemd-suspend`, `systemd-hibernate`, `systemd-hybrid-sleep`, and `systemd-suspend-then-hibernate`, and `10-omarchy-overlay-wait-drm.conf` for `greetd`, rendered from upstream's drop-ins with the helper path rewritten ([`boot-splash.md`](boot-splash.md#the-login-screen)). Before a changed drop-in is written, `/usr/local/share/omarchy-overlay/daemon-reload-pending` records that systemd owes a reload; it is removed only after `systemctl daemon-reload` succeeds, so a failed reload, or a run stopped after the drop-ins were written, is reloaded by the next run. Until then, and while a switch is pending, status reports the login screen's update as unfinished.
- `/etc/pam.d/omarchy-login`, the sessions' PAM service that `omarchy-settings` ships on a packaged install, reading the copy's `login-session.env`.
- `/etc/pam.d/greetd-greeter`, the PAM service greetd runs the greeter itself under when the file exists. Without it greetd falls back to the sessions' service for the greeter too, and that stack's keyring module fails for the `greeter` user at every boot. It is upstream's file unchanged; its cleanup of the product boot splash's progress files does nothing on an overlay.
- `/etc/greetd/config.toml`, written by `omarchy-system-login --from-sddm` running as the user on a scratch tree, then installed by root. It signs in the user SDDM autologged in, keeping that autologin, or else SDDM's last user; where SDDM named nobody, the overlay's owner without autologin. `omarchy-system-login` names the overlay's copy wherever `/usr/share/omarchy/default/splash/greeter` is absent and the copy exists, so running it directly on an overlay keeps working. Once the file runs this login screen, who it signs in and autologin are the host's: setup and update-time artifacts write it again only if it stops naming the overlay's greeter.
- `/usr/local/share/omarchy-overlay/login-colors` and `/etc/sudoers.d/omarchy-overlay-login-colors`: a writer for `/var/lib/omarchy/login/colors` alone, and a passwordless rule for the overlay's owner, that writer, and exactly four six-digit hex arguments, the overlay's equivalent of `etc/sudoers.d/omarchy-theme-splash`. `omarchy-theme-set-splash` uses it on every theme change, and on an overlay without it does nothing rather than ask for a password. An overlay has no boot splash credential or shutdown icon to write. The rule is checked with `visudo` before it is installed; a user name sudoers cannot take literally gets no rule, and the login screen keeps its default colors.

Each of these single files, the session entry `/usr/local/share/wayland-sessions/omarchy.desktop`, and the stage ledger `/etc/omarchy/installation.conf` are replaced in one rename, so greetd, PAM, sudo, systemd, and the overlay's own commands never read a partial one.

Every write and state change of the stage is durable in order, so a crash or power loss leaves the same state as an interruption at that point, and every failure stops before the next step that depends on it:

- A single file's temporary copy is flushed before its rename, and its directory and that directory's parent after it.
- A release's files and directories, then `splash.d` and its parents, are flushed before `pending` names it; `splash.d` after the `pending` and `previous` renames and after `pending` is removed; the link's directory after the live link switches.
- The reload marker, and its directory, are flushed before the first drop-in changes, and the directory again after the marker is removed.
- After setup enables greetd, disables SDDM, or sets the default target, the filesystem holding `/etc/systemd/system` is flushed (`sync -f`) before the ledger records the stage.
- The overlay's migration markers are flushed before the `.baseline-established` sentinel is written, and the sentinel after.
- Package installation is pacman's own transaction, with pacman's guarantees.
- Flushes use coreutils `sync` on the named paths: as root for root-owned files and the transaction's backups, as the user for the user's own transaction records and migration markers. Listings that feed a flush are checked; a listing or flush that fails stops the run.
- A single file that fails before its rename leaves the old file in place, and says so. One whose directory flush fails after the rename leaves the complete new file in place, not yet known to be on disk, and says to run the same command again to finish.
- Every check that decides what is written, captured, or removed distinguishes yes, no, and could not tell: root-side existence and type checks run as one root shell that prints yes or no, `systemctl is-enabled` must name a known state (a `linked` unit is on the search path, not enabled; the display-manager alias is checked separately), and `systemctl get-default` must succeed and name `graphical.target` or `multi-user.target` before setup or rollback acts on it. A check that cannot tell stops the run before it records, creates, or removes anything, and is never taken as absence or as disabled. Overlay-owned files under `/usr/local/share/omarchy-overlay` that the user can read are compared as the user; one that cannot be read is only republished.
- Functions that callers test, which turns Bash's errexit off inside them, check every step themselves; a ledger that does not render completely is never published.

The login-colors writer flushes its temporary file before its rename and the directory after.

Setup enables `greetd.service` with `--force`, taking the `display-manager.service` alias, then disables `sddm.service` if it was enabled; it refuses any other display manager, including a greetd already enabled or owning the alias that this stage did not set up (its rollback could not put that configuration back before removing this one's greeter), and neither daemon is started or stopped, so the change takes effect at the next boot. SDDM's own configuration is left in place for a rollback to use.

Display-manager rollback transactions remain under `~/.local/state/omarchy/dev-setup-desktop/display-manager` for compatibility with the original setup command. Each records the enabled state of SDDM and greetd and the default target before setup changes them. Each new transaction carries a versioned destination inventory. Legacy records, from the SDDM release, use a frozen historical index mapping. A new transaction is built under a `.<id>.partial` directory that nothing reads, flushed, and renamed to its id only once complete; the next new transaction removes any partial one an earlier attempt left. Its `active` pointer is then written to a temporary file, flushed, and renamed. Rerunning setup or update-time artifacts on a greetd transaction captures newly managed paths before modifying them and extends its inventory; an unchanged inventory is left as it is. A new inventory, and every record it names, are flushed before it replaces the one in use, so a failure before that rename keeps the old inventory and changes nothing else; a failure after it leaves the complete new inventory, and a rerun continues from it. Rollback follows the recorded inventory, including retired files, rather than the current managed-path order.

Rollback never leaves the next boot without the login the transaction recorded, which is always SDDM or no display manager. It first brings back that display manager: SDDM, if it was enabled before, takes the `display-manager.service` alias with `--force` and must be confirmed enabled and owning the alias; then greetd, if it was disabled before, is disabled and must be confirmed not enabled. A greetd that is no longer installed counts as disabled. Then the default target is restored and the filesystem holding `/etc/systemd/system` flushed, before anything greetd runs from is removed. Each recorded path is restored through a flushed copy renamed into place, or removed if it was absent; a directory is removed just before its complete copy is renamed in, and existing parent directories keep their modes. Then systemd is reloaded. If the needed manager cannot be confirmed, rollback stops before removing anything greetd runs from, leaves the transaction active and the stage ledger unchanged, exits non-zero, and says how to retry.

Rollback closes in an order a retry can always continue: once the services, files, and reload are restored, it writes and flushes `rolled-back-at` in the transaction; it then publishes the stage ledger without display-manager, and that publication's rename and directory flush must both succeed; only then does it remove `active` and flush that removal. A retry finds one of three states. An active transaction without `rolled-back-at` is restored again, every step being safe to repeat. An active transaction with `rolled-back-at` is only closed: the ledger is published again, rename and flush, so one whose flush failed is made durable, and then `active` goes. No active transaction, with a ledger read and confirmed not to record display-manager (or no ledger at all), leaves only the state directory to flush, and the command says there is nothing to roll back. A failure before `active` is removed keeps it; a failure flushing its removal is completed by that last kind of retry.

Closing needs the ledger read and validated. One that cannot be read, or is invalid, keeps the restored transaction open and the command fails, saying so; it is never taken as a ledger without the stage, and the same holds when no active transaction is left. Repair it with `omarchy overlay register --repair <stage>...` (omitting display-manager) or `./bin/omarchy-overlay-setup core --repair`, which, alone among setup operations, are allowed while a restored transaction is open; then run `display-manager-rollback` again to close it. Until a restored transaction is closed, every other setup operation refuses, and status reports it. Rollback only ever acts on the active transaction; nothing records or reactivates another.

An overlay that set up SDDM through an earlier release of this stage keeps that login: its files are root-owned copies that no longer depend on the checkout. Update-time package and artifact reconciliation leave it as it is, without installing greetd, and print how to switch, and status reports it as `SDDM login from an earlier release, still in use`. `omarchy overlay setup display-manager` refuses while that SDDM transaction is active, before changing anything: `omarchy overlay setup display-manager-rollback` first undoes the SDDM stage as that release did, and greetd is then set up from the state before it. Registration cannot adopt such an SDDM login as `display-manager`; register without it, roll it back, then run the setup stage.

The shared path validator permits `/etc/greetd/config.toml`, `/etc/pam.d/omarchy-login`, `/etc/pam.d/greetd-greeter`, `/etc/sudoers.d/omarchy-overlay-login-colors`, `/usr/local/share/omarchy-overlay/{splash,splash.d,login-colors,login-recover,wait-drm,daemon-reload-pending}`, the five `10-omarchy-overlay-*.conf` drop-ins above, `/usr/local/share/wayland-sessions/omarchy.desktop`, and `/var/lib/omarchy/login/colors`, plus, for rolling back the SDDM release, direct `.conf` files under `/etc/sddm.conf.d/` (names beginning with a letter, digit, underscore, or hyphen, followed by those characters or dots), `/usr/share/sddm/hyprland.lua`, `/usr/share/sddm/themes/omarchy`, and `/var/lib/sddm/state.conf`. Preflight, inventory reads, and inventory writes all enforce this scope and reject empty or duplicate path lists. Managing anything outside it requires a deliberate validator change and compatibility tests for existing transactions. Retired destinations must remain supported for rollback. Status reporting `display-manager: configured and enabled (greetd login screen)` describes the installed files, greetd's configuration, and the service state; it cannot read the sudoers rule without root, and it does not certify that autologin is off or that every login requires authentication.

The `tpm-access` stage is an explicit opt-in for upstream's TPM-held SSH keys (Setup > Security > SSH). It installs `ssh-tpm-agent` from its own manifest group and upstream's `etc/udev/rules.d/71-omarchy-tpm-uaccess.rules`, unchanged, at the same path under `/etc`, replaced in one rename like the files above. The rule tags `/dev/tpmrm0` `uaccess`: while an account is logged in at the computer's active seat, systemd gives that account access to the TPM's resource manager, from any of its processes, SSH sessions included; a login only over SSH earns none, and the raw `/dev/tpm0` stays with `tss`. Setup refuses a computer without `/dev/tpmrm0`, then reloads udev and triggers a change event on the device so the access applies without a reboot; an update does that only when the rule changed. That activation is owed, in `~/.local/state/omarchy/desktop-overlay/tpm-access-activation-owed`, from before the rule changes until udev has reloaded and triggered, so a run that stops in between is finished by the next, even though the rule then already matches. Unlike the product's migration, the stage never makes the TPM agent the SSH agent: `omarchy security ssh agent` and the SSH menu do that when the owner chooses.

Enrollment does not install `/etc/profile.d/omarchy.sh`. Outside the UWSM session, use the checkout's explicit command paths, for example `~/omarchy/bin/omarchy-overlay-status` or `~/omarchy/bin/omarchy-overlay-setup`, for diagnosis and repair. The default package source is `pkgs.omarchy.org/stable`, independently of the maintained Git branch. Maintainers must qualify checkout updates against those package versions, including Quickshell, before advancing the branch used by clients.

If setup finds an existing runtime link to the same checkout but no descriptor, `setup core` refuses before changing packages or writing a core-only ledger. This is the legacy checkout-desktop shape. Adopt its already-installed stages with the single `./bin/omarchy-overlay-register ...` command above, or use `omarchy overlay setup core link` when completing a genuinely partial new installation.

If an invalid descriptor and missing core packages prevent those probes, run `./bin/omarchy-overlay-setup core --repair`. It restores the absent repository stanza and pinned package key, installs and verifies the core stage, copies the invalid descriptor to a timestamped backup (flushed), and then replaces it with a core-only overlay ledger in one flushed rename; until then the invalid descriptor stays in place. It never records core before its package transaction succeeds. Run again after a failure that followed that rename, it finishes the same repair. A registration likewise finishes when rerun with the same stages after a failure that followed writing its ledger; a different existing ledger still needs setup stages or `--repair`.

The keyboard top-row setup command can report the current mode on an overlay, but refuses changes because its module options and initramfs rebuild belong to the host. Configure those through the host distribution instead.

The user-facing `omarchy dev link` and `omarchy dev unlink` commands refuse registered overlays. Overlay setup uses their shared low-level runtime-link writer so `omarchy overlay setup link` remains the supported repair for `/etc/omarchy.conf` without exposing the product development-link lifecycle.

The update sequence is deliberately narrower than the product path:

```text
omarchy-update-overlay
  ├─ ensure transcript logging and acquire the shared update lock when invoked directly
  ├─ validate the overlay descriptor and stage ledger
  ├─ require no tracked checkout changes, an attached branch, and a configured upstream
  ├─ require the per-user overlay migration baseline sentinel
  ├─ preflight every recorded static artifact against the current checkout and host state
  ├─ free-space preflight and confirmation unless -y
  ├─ fetch without credential prompts and with a 30-second bound; allow equal or locally-ahead history; refuse divergence
  ├─ when behind, verify the plain overlay-dispatch marker from the upstream ref before changing HEAD
  ├─ fast-forward and re-exec omarchy-update once from the new revision
  ├─ omarchy-overlay-setup packages <recorded package stages>
  │    └─ one sudo pacman -Syu --needed --noconfirm transaction using the desktop manifest
  ├─ omarchy-overlay-setup artifacts <recorded static stages>
  │    └─ reapply lock, tpm-access, session-entry, and display-manager files without another package transaction; preserve the enabled display manager, the target, and greetd's login user and autologin; leave an earlier release's SDDM login as it is
  ├─ omarchy-overlay-migrate
  ├─ omarchy-hook post-update
  ├─ print manual refresh commands for changed config defaults and the copied icon font
  ├─ update-indicator refresh; failure warns without invalidating completed package work
  └─ run normal restart checks
```

The overlay updater never creates a snapshot, invokes product migrations, uses the product package conflict/quarantine updater, refreshes user configuration automatically, or reapplies the `files` stage's MIME preference. It also omits the product-only sleep inhibitor, log analysis, standalone keyring bootstrap, AUR update, mise update, and orphan cleanup steps. `omarchy-keyring` belongs to the overlay core package group and is reconciled in the single system package transaction; core reconciliation first restores an absent repository stanza and pinned signing key, while leaving an existing customized stanza unchanged. Foreign AUR packages such as `brave-origin-bin` remain the user's responsibility. Package reconciliation is noninteractive after the update's single confirmation; a package conflict stops safely for manual repair rather than prompting halfway through the pipeline.

If the recorded display-manager stage no longer owns the system display-manager alias or its rollback transaction is invalid, host artifact preflight stops before confirmation or checkout fetch. The error prints the exact repair command with `display-manager` omitted. Repairing that ledger changes neither the current greeter nor the stored rollback files; after the host state is repaired, `omarchy overlay setup display-manager` re-adopts the stage.

The overlay-dispatch marker is a compatibility contract, not an incidental comment. Before fast-forwarding, `omarchy-update-overlay` reads the upstream blob of `bin/omarchy-update` and requires the literal line `# Desktop-overlay update dispatch is supported.`. An upstream that drops or rewords it stalls enrolled machines at their current revision until a later upstream commit restores the marker, at which point the existing updater proceeds on its next fetch. `test/shell.d/overlay-update-test.sh` asserts the marker is present in the real dispatcher so the contract cannot be broken by an unrelated cleanup.

The maintained overlay branch is append-only from the clients' perspective. Upstream changes are integrated centrally with signed merge commits, the maintained branch is never rebased or force-pushed, and enrolled machines consume only fast-forwards. A locally-ahead checkout remains usable. Tracked modifications, a detached branch, or divergent history must be repaired before system packages change. Untracked files are allowed because they do not alter tracked update code; if an incoming fast-forward collides with one, Git refuses the merge before package reconciliation.

Changed files under `config/` are reported instead of copied because those paths are user-owned after initial setup. The update prints one `omarchy refresh config <relative-path>` command per changed default so the user can inspect and opt into each refresh.

Copied user assets also remain manual in this phase. When a checkout update changes `default/fonts/omarchy/omarchy.ttf`, the updater prints commands to copy it to `~/.local/share/fonts/omarchy.ttf`, run `fc-cache -f`, and restart the shell. Review any local font customization before running them. Unchanged fonts and font documentation changes do not trigger the notice; a removed source produces a review notice instead of an unusable copy command. The updater never copies or removes the user's font itself. Do not use the product's legacy-font retirement migration on an overlay: there is no packaged replacement under `/usr/share/fonts/omarchy/`. The input-device state format transition, in contrast, has an overlay migration calling the same user-only repair helper as the product, so an existing touchpad or touchscreen disable survives the new data-only loader.

## Path 2: direct `sudo pacman -Syu` attempt

High-level flow:

```text
sudo pacman -Syu
  ├─ pre-transaction guard aborts and tells the user to run omarchy update
  └─ if explicitly bypassed, upgrades omarchy and related packages
  └─ at that user's next login
       ├─ graphical-session.target starts
       ├─ omarchy-migrate-notify.service starts after it
       ├─ omarchy-migrate-notify checks omarchy-migrate --pending
       ├─ if this user has missing migration state, show notification
       └─ click opens terminal: omarchy-migrate
```

Login is deliberately the only trigger. A watcher on the packaged migration
directory cannot distinguish a bypassed `pacman -Syu` from the package
transaction inside a normal `omarchy update`, so it fired notifications for
migrations that `omarchy-migrate` was about to apply in the visible update
terminal. The retired unit was `omarchy-update-user-notify.path`.

Retiring that watcher through a migration cannot come in time for the update
that retires it: pacman writes the migration directory, the watcher fires, and
only then does `omarchy-migrate` reach the migration that stops it. So the
notifier also refuses to run while `omarchy update` holds its
`$XDG_RUNTIME_DIR/omarchy-update.lock`, which covers the stale watcher and any
trigger added later — during an update, every pending migration is by
definition already being applied a step away. It checks again after waiting for
the notification server, since that wait is long enough for an update to start
underneath it.

The notifier reads only its own user's runtime directory. When `XDG_RUNTIME_DIR` is unset, `omarchy-update-lock` falls back to `/tmp/omarchy-$UID/omarchy-update.lock` in a validated mode-0700 directory; the notifier does not probe that fallback. An update started without a runtime directory can therefore leave a redundant migration toast, while never trusting a shared `/tmp` lock.

Suppression is why `omarchy-update-stay-awake` starts its sleep inhibitor with
the lock descriptor closed. That inhibitor outlives the step that starts it, so
an update killed before cleanup would otherwise leave it holding the flock
indefinitely — blocking later updates and, now that the notifier reads the same
lock, silencing migration notifications at every login.

Fallbacks:

- `omarchy-provision-first-run` enables `omarchy-migrate-notify.service`, which also
  covers users created after install: their per-user migration markers are
  missing, so their first login prompts them to run every shipped migration.
- The package ships `omarchy-update-user-notify.service` as a symlink onto
  `omarchy-migrate-notify.service`. Users set up before the rename hold an
  absolute `graphical-session.target.wants` symlink to the old path, and the
  migration that repoints it only runs for users who run an update — the
  opposite of who the notifier is for. The alias can be dropped once installs
  have run migration `1785095882`.
- The notifier is ordered after `graphical-session.target`, so an action that
  launches through `uwsm-app` cannot block the target that gates UWSM's app
  daemon.
- The notifier waits for a live notification server before sending, because
  `graphical-session.target` can be reached before the shell claims
  `org.freedesktop.Notifications`.
- The notifier is only a prompt. It does not run migrations in the background.
- A session that is already open when another user updates is not re-checked;
  it picks the migrations up at its next login, or whenever that user runs
  `omarchy-migrate` or `omarchy update`.
- Direct pacman updates do not run `omarchy-hook post-update` unless the user
  explicitly runs that hook; without a package-update marker, the only pending
  state we can derive is missing per-user migration markers.

## Shell update indicator

The bar widget `omarchy.system-update` runs:

```bash
omarchy-update-available
```

`omarchy-update-available` uses the same installation detector as the dispatcher and checks only the sources relevant to that type:

- desktop overlays: new upstream commits for the registered checkout only
- product dev links: new upstream commits for the active checkout plus the installed product package
- package-backed products: `omarchy-dev`, when installed, otherwise `omarchy`
- products, before this user's first `omarchy update`: any repository package, until that first update has upgraded the system (the `first-update` done marker). A machine installed from older media needs that first update even when Omarchy's own package is current, so this is how first boot prompts for it instead of a toast.

The checkout check fetches the configured upstream before comparing it with `HEAD`. Desktop overlays also require the same clean, attached, non-divergent state as the updater. A failed fetch is quiet and falls back to the existing remote-tracking state.

Exit codes:

- `0` — Omarchy updates are available; stdout is the update list.
- `1` — no Omarchy updates are available; stdout says Omarchy is up to date.
- `2` — installation or checkout state is invalid or cannot be classified; the shell leaves the existing indicator unchanged.

The widget runs this check on shell startup and every six hours. Clicking the
update icon launches `omarchy-update` in a floating terminal.

## Channels and versions

Product updates install whatever the active channel points at. `omarchy-channel-set
<stable|rc|edge|dev>` switches channels: the three package channels select
which pacman repo the mirrorlist points at (and swap between the `omarchy` and
`omarchy-dev` packages through a guard-allowed pacman run), while `dev` links
the runtime to a git checkout via the dev-link mechanism, after which
`omarchy update` fast-forwards that checkout instead of upgrading a package.
The refresh before that swap ignores `omarchy-dev` and `omarchy-settings-dev` on stable and rc, so an old build of them still listed in those repositories can't replace an edge machine's tree before the swap installs the release.
Channel switching runs the `pre-refresh-pacman` hook once, during its refresh
step, after the package config is re-synced and before the refresh transaction. It does not run if the switch fails earlier.

Desktop overlays do not have a package channel; they follow the maintained upstream branch configured on their checkout, channel changes are refused before any system mutation, and the product channel submenu is hidden for them. The submenu remains available on a successfully classified product even when a custom mirror makes its current channel `unknown`, so it can be used to return to a supported channel; detector failures still hide it.

Every platform has its own pacman.conf and mirrorlist for each channel it offers (x86_64 and aarch64 stable, rc and edge; Apple Silicon too, below), and a channel change or install finalization copies them into place whole, the same way on every platform (`install/helpers/pacman.sh`); a channel change backs up the old pair first. x86_64's are `default/pacman/pacman-<channel>.conf` and `mirrorlist-<channel>`; Snapdragon and other aarch64 machines use `default/pacman/aarch64/`, the same files with Arch Linux ARM's repositories and Omarchy's mirror of them for that channel (`arm-mirror.omarchy.org`, `arm-rc-mirror.omarchy.org`, `arm-stable-mirror.omarchy.org`), Omarchy's repository ahead of Arch Linux ARM's, as x86_64 puts it ahead of Arch's (migration 1791403252 reorders existing machines the same way, and a refresh can then move a package Omarchy also publishes to Omarchy's build, downgrading it if that build is older); Apple Silicon uses `default/pacman/aarch64-apple/`, which puts Omarchy ahead of Arch Linux ARM. Apple Silicon has stable, rc and edge templates (its rc and stable use `pkgs.omarchy.org/<channel>` and `arm-<channel>-mirror.omarchy.org`); its packages reach rc by promotion from edge, and stable by promotion from rc. A channel change refuses a channel without both files for the platform before anything changes. On aarch64, `omarchy-channel-set` refuses to link a dev checkout without `bin/omarchy-hw-platform` and `install/helpers/pacman.sh`, whose own refresh would write the x86_64 templates. `omarchy-reinstall-pkgs` resets to the platform's default channel (`omarchy_pacman_default_channel`: stable, or edge on Apple Silicon) and installs its default packages; install finalization does the same when the install's channel has no templates for the platform.

There is no version file at runtime. `omarchy-version` derives a product version from `pacman -Q`, reports `dev (<hash>)` for a product dev link or an unregistered checkout during its adoption window, and reports `desktop overlay (<hash>)` for an overlay. `omarchy-version-channel` reports `desktop-overlay` for an overlay, `dev` for an unregistered checkout, and otherwise derives the product package channel from the mirrorlist and `pacman.conf`. These read-only labels validate the installation classification but do not require the current user to own the overlay ledger; ownership remains mandatory for setup, migration, and updates.

## Update-related binaries

This inventory is intentionally opinionated. Some commands are useful as stable
leaf commands; others exist mostly because the old update flow accreted small
scripts.

| Binary | Current purpose | Keep? / Question |
| --- | --- | --- |
| `omarchy-update` | Public user command. Adds transcript logging and locking, then dispatches to the product or desktop-overlay pipeline. | **Keep.** This is the blessed entry point and preserves the product's confirmation, snapshot, and restart behavior. |
| `omarchy-installation-type` | Read-only installation detector used by update, indicator, version, channel, and checkout commands. | **Keep internal/hidden.** It is the single fail-closed dispatcher boundary. |
| `omarchy-update-overlay` | Stage-aware update pipeline for registered desktop overlays. | **Keep internal/hidden.** It owns checkout fast-forward/re-exec and deliberately excludes product-only steps. |
| `omarchy-overlay-setup` | Public staged installer and reconciler for checkout-backed desktops. | **Keep.** Its manifest groups and root-owned ledger are the overlay package source of truth. |
| `omarchy-overlay-migrate` | Public runner for the separate desktop-overlay migration namespace. | **Keep.** Product and overlay migrations must never share markers or assumptions. |
| `omarchy-update-lock` | Hidden command wrapper that holds the per-user update lock while its child runs. | **Keep internal/hidden.** Isolates update concurrency and lock descriptor handling. |
| `omarchy-update-stay-awake` | Hidden helper that starts or stops update-owned sleep and idle inhibition, restoring only the state it changed. | **Keep internal/hidden.** Keeps inhibitor ownership and cleanup together. |
| `omarchy-update-status` | Hidden compatibility helper that clears the shell update indicator. `omarchy-update` clears it directly now; an update started by an older `omarchy-update` still calls this after its upgrade. | **Temporary.** Keep only for updates started before the change. |
| `omarchy-update-confirm` | Gum confirmation copy for `omarchy update`. | **Question.** Could be inlined into `omarchy-update`; separate file only helps keep copy isolated. |
| `omarchy-update-dev` | Fast-forwards the active dev-linked checkout from its configured upstream; no-ops for package-backed installs. | **Keep.** Runs before package updates so a checkout conflict stops the update before system mutation. |
| `omarchy-update-keyring` | Ensures Omarchy keyring and Arch keyring (and Arch Linux ARM keyring on aarch64, where installed) are current before the main transaction. | **Keep, but review.** It uses targeted `pacman -Sy` for keyring bootstrapping; acceptable for this special case but should remain tightly scoped. |
| `omarchy-update-system-pkgs` | Runs `omarchy-update-pacman -Syu --noconfirm` with `--overwrite '/usr/share/omarchy/*'`, capturing stderr to a report file; on failure it execs `omarchy-update-system-pkgs-when-conflicted`. | **Keep for now.** Small leaf command, clear/testable. |
| `omarchy-update-system-pkgs-when-conflicted` | Hidden conflict handler: quarantines unowned conflicting files under `/var/lib/omarchy/replaced`, retries the upgrade once, restores files the upgrade didn't claim, and hands package-vs-package conflicts to an interactive pacman run (never under `-y`). | **Keep internal/hidden.** Keeps conflict recovery out of the happy path. |
| `omarchy-update-pkg-prune` | Trims the pacman cache to two versions per package (`paccache -rk2`) before the snapshot, keeping the offline downgrade path while capping snapshot growth. | **Keep internal/hidden.** |
| `omarchy-update-requires-free-space` | Aborts below 10 GiB free on `/`; on LVM/XFS, also blocks at 80% root thin-pool data or 70% metadata usage and fails closed when pool health is unavailable; `OMARCHY_UPDATE_FORCE=1` bypasses. | **Keep internal/hidden.** |
| `omarchy-migrate` | Public migration command. Waits for pacman, then runs all pending migrations for the current user. Supports `--pending`. | **Keep.** This replaces the discarded `omarchy-update-user-finalize` name and no longer needs `--force`. |
| `omarchy-update-pacman-guard` | ALPM pre-transaction guard that aborts direct `pacman -Syu` style upgrades unless Omarchy set `OMARCHY_UPDATE_PACMAN=1` or the user explicitly set `OMARCHY_ALLOW_DIRECT_PACMAN=1`. | **Keep internal/hidden.** This is what nudges users back to `omarchy update`. |
| `omarchy-update-pacman` | Hidden helper that runs a guard-approved pacman transaction as a PID 1 scope (`systemd-run --scope`) so a mid-transaction systemd reexec cannot kill it; runs pacman directly when not booted under systemd. | **Keep internal/hidden.** Single place that owns how Omarchy invokes pacman for system mutation. |
| `omarchy-migrate-notify` | Internal login-time notification helper. Uses `omarchy-migrate --pending` and shows a notification only when this user has pending migrations. | **Keep internal/hidden.** Clear name now that the public command is `omarchy-migrate`. |
| `omarchy-update-user-notify` | Hidden compatibility wrapper for `omarchy-migrate-notify`. | **Temporary.** Keep only for old callers. |
| `omarchy-update-available` | Update checker for the shell widget. The update itself clears the widget instead of rechecking. | **Keep.** Could eventually be renamed `omarchy-update-check`, but current name matches widget semantics. |
| `omarchy-update-aur-pkgs` | Updates AUR packages with `yay -Sua` if foreign packages exist and AUR is reachable. | **Question.** Omarchy is package-backed now, but users may still install AUR packages. Keep for now. |
| `omarchy-update-mise` | Runs `MISE_MINIMUM_RELEASE_AGE=0 mise up` for mise-managed tools — the override of mise's release-age cooldown is the point. | **Keep.** Mise-managed tools are intentionally part of the blessed update path. |
| `omarchy-update-orphan-pkgs` | Lists orphans and prompts before removal unless passed `-y`, as the update pipeline does; standalone noninteractive mode only reports. | **Keep for now.** Automates cleanup during updates and supports standalone review. |
| `omarchy-update-analyze-logs` | Scans `/tmp/omarchy-update.log` for known failure patterns, currently initramfs generation. | **Keep/expand.** Useful safety net; should grow only for high-signal checks. |
| `omarchy-update-boot` | Hidden helper that runs the platform's `update-verify` lifecycle operation through `omarchy-lifecycle-dispatch`, with `sudo` only when the platform implements it. | **Keep internal/hidden.** Keeps platform boot checks out of the pipeline and stubbable in tests. |
| `omarchy-update-restart` | Restarts components selected by `restart-*-required` markers, always restarts the shell, and prompts for reboot after kernel/Hyprland updates. Internal phase flags let the update finish sudo-capable restarts before user hooks and defer only the unprivileged reboot prompt. | **Keep.** Important final step; may eventually include service-restart checks. |
| `omarchy-update-firmware` | Manual firmware update command using fwupd. Not part of the normal update pipeline. | **Keep separate.** Firmware is not a routine system update step. |
| `omarchy-update-time` | Restarts `systemd-timesyncd`. | **Question.** Not really an update command. Consider renaming/moving under system/time maintenance. |

## Closed decisions

1. **Migrations run per-user from the update pipeline**
   - `omarchy update` runs `omarchy-migrate` after pacman finishes.
   - Package-time migration runners do not apply migrations inside pacman.
   - Every user has per-user migration markers, and migrations must be
     idempotent when they repair machine-wide state.

2. **Migration notification naming**
   - The real helper is `omarchy-migrate-notify`, started by
     `omarchy-migrate-notify.service`.
   - `omarchy-update-user-notify` remains only as a hidden compatibility wrapper.

3. **Update pipeline ownership**
   - `omarchy-update` owns installation-type detection, transcript logging, locking, and dispatch. Each installation type owns its explicit pipeline after dispatch.

4. **Mise remains in the product update path**
   - `omarchy-update-mise` intentionally runs for product installations. Desktop overlays do not install or update mise.

5. **Orphan cleanup stays in the product update path for now**
   - It is prompt-only and never removes packages noninteractively. Desktop overlays leave host package cleanup to the user.

6. **Direct pacman user follow-up is based on actual migration state**
   - Direct `sudo pacman -Syu` no longer uses a fake user-update marker.
   - User notifications are shown only when `omarchy-migrate --pending` finds
     missing per-user migration state.

## Remaining concerns

1. **Pacman guard scope**
   - The guard detects direct pacman sysupgrade invocations and allows Omarchy
     commands that set `OMARCHY_UPDATE_PACMAN=1`.
   - We may regret blocking some legitimate package-manager frontends or
     maintenance flows. Keep an eye on what should be allowed versus redirected
     to `omarchy update`.

2. **Pacnew/pacsave handling is still missing**
   - Package-backed Omarchy should warn about or help process `.pacnew` and
     `.pacsave` files after updates.
