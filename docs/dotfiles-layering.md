# Configuration ownership and layering

ZZ keeps the product checkout at `~/.zz`. Git owns that tree, and
`zz update zz` fast-forwards that checkout, rebuilds the current plan from
saved selections, and applies its required and configuration work in update
mode. Optional software installation is skipped, except for catalog defaults
added since the selections were saved, which get a focused install of their
own (see `docs/zz-cli.md`). User configuration lives
outside the checkout and is never silently replaced; ZZ-managed links into
`~/.zz` see updated defaults immediately, and newly declared links are created
when the refreshed plan is applied.

GNU Stow is not part of this model. The catalog selects named configuration
components, and `modules/60-user-config.sh` applies the paths declared in
`config/managed-config.tsv`.

## Ownership modes

Each manifest row has seven tab-separated fields:

`component`, `path`, `mode`, `conflict`, `source`, `required-command`, and
`description`.

| Mode | Owner | Update behavior |
| --- | --- | --- |
| `product-link` | ZZ | The target is a symlink into `~/.zz`. Git updates take effect immediately. A conflicting target is backed up before the link is created. |
| `system-file` | ZZ | The installer copies the repository source to `/etc` or `/usr/lib` and replaces changed content through the normal installer backup path. |
| `seed-if-missing` | User | The installer copies the default only when the target does not exist, or is still byte-identical to its `/etc/skel` copy (account creation copies Fedora's skeleton files, such as `~/.bashrc`, before ZZ runs); that untouched copy is backed up first. Later ZZ updates preserve it. |
| `directory` | User | The installer ensures an override directory exists without managing its contents. |
| `first-run` | Installer/session | A later first-login step creates or updates the path. |
| `generated` | Installer | Installer logic renders or installs the path. |

Repository defaults and product assets live under `dotfiles/`. Despite the
historical directory name, these files are not Stow packages. Seed sources
that exist only to initialize a user-owned file live under `templates/`.

Catalog units select components with their top-level `config` array. The
planner expands those components into
`files/config-deployments.tsv`, reports their ownership policy, and applies
them during the User Configuration step.

## Native application layers

The entrypoint for each configurable application is user-owned. It loads the
live ZZ defaults first and a user override last:

| Surface | User-owned entrypoint or override | ZZ-managed default |
| --- | --- | --- |
| Niri | `~/.config/niri/config.kdl`, plus optional `~/.config/niri/local.kdl` | `dotfiles/niri/.config/niri/defaults.kdl` and its `cfg/` includes |
| Niri keybinds | `~/.config/niri/dms/binds.kdl` (seeded once, then owned by DMS Settings → Keyboard Shortcuts) | `templates/niri/dms-binds.kdl` |
| Niri window rules | `~/.config/niri/dms/windowrules.kdl` (seeded once, then owned by DMS Settings → Window Rules) | `templates/niri/dms-windowrules.kdl` |
| DMS | `~/.config/dms/settings.json` and `~/.config/dms/plugin_settings.json` (seeded once, then owned by the Settings UI; a newly shipped plugin is still enabled and placed in the bar once, as it arrives) | Catppuccin is downloaded by DMS at first login and is user-owned; the plugin directories under `dotfiles/dms/.config/dms/plugins/`, each linked whole into `~/.config/dms/plugins/`; session state stays under `~/.local/state/dms/` |
| Ghostty | `~/.config/ghostty/config` and optional `~/.config/ghostty/local` | `dotfiles/ghostty/.config/ghostty/config`, linked as `~/.config/ghostty/zz-defaults` |
| Strata | `~/.config/strata/settings.toml` (written once, selecting the DMS theme and turning on surface transparency, when Strata has none) | the DMS palette drop-in and `zz-sync-strata-theme`; `dotfiles/strata/.local/share/dbus-1/services/io.github.lgse.Strata.FileManager1.service`, linked so Strata answers "Show in folder", plus the `strata.portal` and D-Bus service links that make it the portal file chooser (the `strata-file-manager` component, skipped on the minimal desktop profile so an existing desktop keeps its own providers) |
| Screenshot annotation | `~/.config/satty/config.toml` (seeded once, then user-owned; the shipped screenshot keybinds pipe every capture into this editor) | `templates/satty/config.toml`; `dotfiles/screenshot-tools/.local/bin/zz-screenshot-annotate`, linked as `~/.local/bin/zz-screenshot-annotate`, opens the editor sized to the capture |
| Bash | `~/.bashrc`, `~/.profile`, and `~/.shellrc.d/` | `dotfiles/shell/.bashrc`; `dotfiles/shell/.bash_profile`, linked as `~/.bash_profile`, loads the product profile, `~/.profile`, and then `~/.bashrc` for the login shell; selected product integrations are linked under `~/.config/zz-fedora/shell.d/` |
| Zsh | `~/.zshrc`, `~/.shellrc.d/`, and `~/.zshrc.d/` | `dotfiles/zsh/.zshrc` and the same selected product integration links |
| npm | `~/.npmrc` (user overrides such as a different `prefix`) | `dotfiles/npm/npmrc`, installed as `/etc/npmrc`: global packages go to each user's `~/.local` (`~/.local/lib/node_modules`, commands in `~/.local/bin`), so `npm install -g` needs no root and CLI self-updaters work; ZZ's own npm actions, `zz app remove`, and `zz update npm` run as the user against that prefix |
| Claude Code | `~/.claude/settings.json` (seeded once with commit and pull request attribution off, then owned by the user and Claude Code's own menus) | `templates/claude/settings.json` |
| Assistant skills | none; the links are product-owned | `dotfiles/agent-skills/.agents/skills/zz/`, linked as `~/.agents/skills/zz`, `~/.claude/skills/zz`, `~/.codex/skills/zz`, and `~/.pi/agent/skills/zz` |

Bash is the login shell: `SHELL` and the passwd entry name `/bin/bash`, so
`niri-session`, coding agents, editors, and anything else that runs "the
user's shell" non-interactively get Bash semantics. Zsh is only the
interactive shell Ghostty starts, through `command = /usr/bin/zsh` in the
Ghostty defaults; a personal `command` in `~/.config/ghostty/local` overrides
it. Because `niri-session` re-executes itself through the Bash login shell,
the product `~/.bash_profile` must load the product profile itself, or
`/etc/profile` would reset session defaults such as `EDITOR`; a user-owned
`~/.profile` cannot be relied on for that, since other installers create it
too. `~/.zprofile` covers an explicit `zsh -l` by loading only the product
profile.

Every login shell in that chain re-imports the environment.d `PATH`, which
prepends to the `PATH` it inherits. The product profile, the product bashrc, and
`~/.bash_profile` (after the user files) therefore finish by sourcing
`dotfiles/shell/path-dedupe.sh`, which keeps the first occurrence of each
entry, and the zsh entrypoints set `typeset -U path`, so
every shell context ends with the same duplicate-free `PATH` and Homebrew
stays behind `/usr/bin`.

This split lets Git update the product defaults without merging or overwriting
personal changes. Optional shell integrations remain tied to their catalog
selections: the installer links only selected fragments into the product
integration directory, and each fragment also checks for its corresponding
command before enabling anything.

Hardware-specific and generated values stay in user or state files. For
example, Niri display settings live in the DMS-managed
`~/.config/niri/dms/outputs.kdl`, and DMS-generated monitor and widget
state stays out of the repository.

Niri keybinds are seeded rather than linked because DMS both reads and
writes `~/.config/niri/dms/binds.kdl`: it is the only niri file
Settings → Keyboard Shortcuts parses, so binds kept in the product `cfg/` tree
would not appear in the UI at all. The trade is that updated keybind
defaults reach an existing install only through
`zz refresh niri/dms/binds.kdl`.

Niri window rules follow the same model in
`~/.config/niri/dms/windowrules.kdl`. Settings → Window Rules lists the
rules it reaches by following `include` lines from `config.kdl` literally,
and it never expands the `~/.zz/...` include of the product defaults, so a
`window-rule` in the product `cfg/` tree is applied by niri but invisible to
the UI. Each seeded rule carries the `// @id=... @name=...` line DMS
round-trips; the `dms-floating-windows` id is DMS's own, so its Floating
Windows toggle finds the seeded rule instead of adding a duplicate. Layer
rules without DMS controls stay in the product tree, and the
default corner-radius rule is generated by DMS into `dms/layout.kdl`.

`templates/niri/dms-layout.kdl` seeds only the Xray preferences, with Xray
and Dank Bar Xray off. DMS reads `xray false` and the `// bar-xray off`
marker from this file before regenerating its layout; these preferences are
not JSON settings. The file is seeded once, then owned by DMS. Its generated
geometry and other layout defaults are not copied into the seed.

The DMS settings seed enables compact notifications, the timeout progress
bar, and running the default action when clicking a notification body.
Global, popout, modal, and notification animations inherit DMS's Short
default, with component animation synchronization also inheriting the enabled default.

The launcher button uses Fedora's packaged SVG at
`/usr/share/icons/hicolor/scalable/apps/start-here.svg`, with the Surface color
override and a -2% size offset. The GTK appearance base unit installs
`fedora-logos` so this system-wide asset is available on fresh installs.

The System Update bar widget sits between Notification Center and Control
Center. DMS checks for updates at startup and once a day; its update action
runs `zz update all` in the automatically selected terminal. The widget hides
when no updates are available; Flatpak inclusion inherits the DMS default.

## Assistant skills

Two kinds of assistant skills exist and they never mix:

- **Shipped end-user skills** live under `dotfiles/agent-skills/.agents/skills/<name>/`.
  Each is a directory with a hub `SKILL.md` and topic guides beside it. The
  always-on `agent-skills` component product-links every such directory into
  each assistant's global skills directory: `~/.agents/skills/<name>` (the
  shared Agent Skills location), `~/.claude/skills/<name>`,
  `~/.codex/skills/<name>`, and `~/.pi/agent/skills/<name>`. The skill is
  therefore available from the first install, and `zz update zz` refreshes it
  through the links like any other product default. The rows stay explicit in
  `config/managed-config.tsv`, and `tests/agent_skills.bats` fails when a
  shipped skill directory lacks a row for any assistant, so a new skill cannot
  be half-linked.
- **Repository task guides** live under `agents/skills/<name>/` and are
  indexed from `AGENTS.md`, which `CLAUDE.md` links to. They are read from the
  checkout and never linked into a home directory.

The shipped `zz` skill covers customizing an installed desktop from
`~/.config` and the `zz` commands; it excludes ZZ source development. The
shipped `diagnose-crash` skill is the method behind `zz crash diagnose`: the
crash notification hands the agent the facts and points at the skill, so the
investigation is edited in one place and works with whichever agent is the
default. The shipped `create-dms-plugin` skill is for a plugin the user writes
for their own desktop: it points the agent at the installed shell's own plugin
guide, schema, and examples in the shell source the `dms` binary unpacks under
`$XDG_RUNTIME_DIR/dms-shell/`, adds the
ZZ-specific conventions, and stops short of shipping the plugin with ZZ, which
stays in the repository task guide. All three are always linked; only the
watcher service behind the crash notifications is an optional choice.

## Resetting a user-owned file

Seeded files do not change automatically. To intentionally replace one with
the latest shipped default:

```bash
zz refresh --list
zz refresh niri/config.kdl
```

If the current file differs, `zz refresh` first creates an adjacent
`<filename>.bak.<timestamp>` copy, installs the current default, and prints
the diff. ZZ-managed links are intentionally excluded from this command
because updating `~/.zz` already refreshes them.

Seeded rows without a template source are refreshable when `zz refresh`
maps them to a renderer: the DMS settings, session, and plugin enablement
seeds come from the `lib/dms.sh` emitters the installer seeds with, so a
refresh matches a fresh install. `zz refresh dms` refreshes all three, and
refreshing any of them restarts a running `dms.service`. For a per-key reset
during seed work, use `scripts/dms-seed-diff.sh --reset` below.

## Adding configuration

1. Put live product defaults or assets under the appropriate directory in
   `dotfiles/`; put a user seed under `templates/`.
2. Add a row to `config/managed-config.tsv` with explicit ownership and
   conflict behavior.
3. Add the component to the owning catalog unit's `config` array.
4. For an application with native includes, keep the user entrypoint thin:
   load the product default, then the user override.
5. Add focused planner and apply tests for preservation, backup, and link
   behavior.

## Promoting a DMS Settings change into the baseline

The portable seed values live in `templates/dms/settings-seed.json` and
`templates/dms/session-seed.json`. `lib/dms.sh` overlays the keys that render
to absolute paths (`customThemeFile` and `wallpaperPath`) from `dms_theme_file`
and `dms_default_wallpaper`, which remain the single source for those facts.

Change something in the DMS Settings UI, then:

```bash
scripts/dms-seed-diff.sh                 # list what moved
scripts/dms-seed-diff.sh --apply         # live -> seed, keep it as a default
scripts/dms-seed-diff.sh --reset         # seed -> live, throw the change away
scripts/dms-seed-diff.sh --apply fixedRadius popupTransparency
```

`--apply` and `--reset` are the two directions of the same report and cannot
be combined. `--reset` writes the live DMS files, so it backs each one up as
`<file>.bak.<epoch>` and then restarts `dms.service`. That restart is required
rather than cosmetic: DMS holds its settings in memory and rewrites the file
on any later change, so an unrestarted shell would quietly undo the reset. The
`dms ipc call settings set` path is not usable here — it rejects objects and
arrays outright, and it assigns without running the `onChange` hooks, so
compositor fragments such as `dms/layout.kdl` would not be regenerated. Pass
`--no-restart` when DMS is not the running session and `--yes` to skip the
confirmation prompt.

A key the report lists as `not in the seed, changed from the DMS default`
resets to the DMS default, not to a ZZ value. Keys the report does not mention
are never touched in either direction.

Changing the theme file or the wallpaper is reported too, but as a key
`lib/dms.sh` renders rather than one a seed file holds: the report names the
helper to edit (`dms_default_wallpaper`, `dms_theme_file`)
and `--apply` never writes an absolute host path into a seed.
Other DMS file selectors, such as custom logo (including the launcher widget's
option in the bar), keymap, lock-screen, per-mode wallpaper, and wallpaper-cycling
paths, are excluded from automatic promotion.
Add an intentional product asset under the managed defaults and wire it into
the seed or helper explicitly instead of capturing a live home-directory path.

Keybinds are compared too, against `templates/niri/dms-binds.kdl`. Both sides
are parsed by `dms keybinds show` rather than diffed as text, because DMS
rewrites the fragment on the first UI edit — re-sorting binds and dropping the
seed's comments — so a textual diff would report churn forever. Only the
changed binds are spliced, line by line, so the seed keeps its comments,
grouping, and ordering — promoting one rebind must not reflow the file into
DMS's sorted, comment-free layout. `--reset` needs no shell restart for
keybinds, as niri watches its own config.

DMS persists sparse state: a key absent from `settings.json` or
`session.json` inherits its specification default. The script resolves the
runtime-extracted shell through `dms doctor --json`, reads that revision's own
`Common/settings/*Spec.js` with the shared `DCommon` specs they merge, and compares the effective live value rather than
calling an omitted default-valued key stale. It also compares structured
settings field by field so promoting one bar property does not freeze the
whole backfilled bar schema into the seed. Machine-specific and runtime keys —
monitor layouts, GPU and device identity, location data, transient idle state,
launcher history, and sidebar state — are excluded and can never be promoted;
see `EXCLUDED` in `lib/dms_seed_diff.py`. Keys whose default DMS computes in
JavaScript (`dockConfigs` and the lock screen and greeter widget lists) have no
literal to compare with, so the report covers only the fields the seed pins and
says so; add another field of those keys to the seed by hand.

It exits non-zero while differences remain, so it can gate a check.
