# DMS (Dux Shell) integration

This document records the design decisions behind the DMS desktop shell
integration: package ownership, theme seeding, greeter wiring, and the
first-run contract. It replaced the former Noctalia integration wholesale;
there are no compatibility or migration paths.

## Package and repository ownership

| Component | Package | Repository |
| --- | --- | --- |
| Shell + CLI | `dms` (pulls `dms-cli`) | COPR `duxlabs/dms` (stable channel) |
| Qt runtime (shell UI, greeter) | `dux-qt-runtime` | COPR `duxlabs/dux-repo` |
| Theming engine | `matugen` | COPR `duxlabs/dux-repo` |
| Launcher file search | `dux-search` | COPR `duxlabs/dux-repo` |
| Audio visualizer | `cava` | Fedora / COPR `duxlabs/dux-repo` |
| Greeter | `dux-greeter` | COPR `duxlabs/dux-repo` |
| Qt6 theming | `qt6ct-kde` | COPR `duxlabs/dux-repo` |
| Terminal | `ghostty` | COPR `scottames/ghostty` |

DMS started as DankMaterialShell; 2.0 renamed it Dux Shell and moved the project
to Dux Labs. The command and the units keep their names (`dms`, `dsearch`,
`dgop`, `dms-greeter`, `dms.service`, `dsearch.service`). Config, state, cache,
and data live in `dms` directories, which is what ZZ seeds and links directly.
System metrics come from the library built into the daemon, so `dux-gop` (the
`dgop` TUI) is optional and not installed.

DMS embeds its QML UI in the `dms` binary; the old
`/usr/share/quickshell/dms` payload is not a packaging contract. At runtime
the CLI materializes the UI under `$XDG_RUNTIME_DIR/dms-shell/` and runs it
with `dms qs`, which loads `libdux-qt-runtime.so.0`. Since DMS 2.2 that
runtime replaces Quickshell for the shell and Dux Greeter: it keeps the
Quickshell QML API (`import Quickshell`, `Quickshell.Io`, ...), ships those
modules under `/usr/share/dux-qt-runtime/qml/`, and makes the `quickshell`
package unnecessary, so ZZ does not install it.
`dms_shell_dir` resolves the active revision from the structured
`dms doctor --json` result, which supplies both the `scripts/` appliers used
at first login and the `Common/settings` specs used by the seed-diff tool.

Package-ownership rules keep each package coming from its intended
repository. dnf otherwise takes the newest build any enabled repository
offers, on install and on every later update. Each rule is an `includepkgs`
or `excludepkgs` list on the source's own catalog TOML, compiled into
`sources.tsv`, and applied by `fedora_enable_sources` (`lib/fedora.sh`) to
the dnf repositories the source enables — so a COPR migration updates the
ownership rule together with the source definition:

- `catalog/sources/terra/terra.toml` is an allowlist: Terra rebuilds
  thousands of packages, including the DMS stack, Ghostty, Steam,
  and Discord, so only the ones ZZ installs from it (`includepkgs`) are
  visible. A repository `priority` would not do: it only settles names two
  enabled repositories share, and Terra would still take over a package
  installed from a vendor RPM. Catalog validation rejects a dnf step that
  names Terra without listing one of its packages there. Installing anything
  else from Terra takes a one-off
  `dnf install --setopt=terra.includepkgs= <package>`, and such a package
  gets no updates from a plain `dnf upgrade`.
- `catalog/sources/rpmfusion/nonfree.toml` excludes `discord`, which ZZ
  installs from the vendor's RPM.
- `catalog/sources/copr/duxlabs-dux-repo.toml` excludes
  `ghostty*,libghostty-vt*`, so the `scottames/ghostty` COPR always owns
  Ghostty.
- `base-dms` names `dux-qt-runtime` explicitly: the dms RPM depends on the
  boolean `(dux-qt-runtime or dux-qt-runtime-git)`, and naming the stable
  package keeps dnf from settling on the `-git` snapshot build.

DMS bundles its UI fonts (Inter Variable, FiraCode Nerd Font, Material
Symbols Rounded) through Qt FontLoader, so no font packages are required
for the shell itself. DMS's clipboard manager, screenshot flow, lock
screen, idle daemon, notification daemon, OSD, and polkit agent are all
native, replacing the usual cliphist/swaylock/swayidle/mako stack. The
`dms.service` user unit takes the `org.freedesktop.Notifications` bus name;
never install another notification daemon alongside it. `wl-clipboard`
stays in the base only as the `wl-copy` bridge the screenshot annotation
editor publishes through; the COPR `dms` package does not depend on it.

## Launch path

DMS starts through its packaged systemd user unit (`dms.service`), but it
is never `systemctl enable`d: its `[Install]` section hooks
`graphical-session.target`, which every desktop activates, so enabling it
on a machine that also has GNOME or KDE would launch DMS inside those
sessions where it fights the native shell for the
`org.freedesktop.Notifications` bus. The wiring is data: `base-dms`
declares `user_wants = ["niri.service/dms.service"]` (and
`user_services = ["dsearch.service"]`) in its catalog unit, the planner
compiles the declarations of every planned unit into
`services/user-enable.list` and `services/user-wants.tsv`, and the
user-service machinery applies upstream's recommended scoping:
`systemctl --user add-wants niri.service dms.service` at first-run
(starting the unit immediately when the Niri session is already live),
with a `--global add-wants` fallback for the root/installer-chroot path.
There is deliberately no `spawn-at-startup` fallback: two launch
mechanisms mean double shells. `dsearch.service` (the dux-search indexer
feeding the spotlight launcher's file search; `WantedBy=default.target`,
harmless in any session) stays a plain enable, matching upstream
dankinstall. Readiness grades the binding by the wants symlink the two
`add-wants` scopes create (`~/.config/systemd/user/niri.service.wants/`
or `/etc/systemd/user/niri.service.wants/`) at warn severity — a
system-scope `is-enabled` cannot see a user binding, and before the first
login the binding legitimately does not exist yet.

The niri entrypoint includes every fragment DMS regenerates under
`~/.config/niri/dms/` — `dms/colors.kdl` (matugen), plus optional
`dms/layout.kdl`, `dms/alttab.kdl`, `dms/animations.kdl`, `dms/binds.kdl`,
`dms/cursor.kdl`,
`dms/input.kdl`, `dms/outputs.kdl`, `dms/windowrules.kdl`, and
`dms/wpblur.kdl` — because
each Settings page gates itself on `dms config resolve-include` and goes
read-only when its fragment is not included. Fragment paths are written
without a `./` prefix: `KeybindsService` detects its own include with the
literal pattern `include.*"dms/binds.kdl"`, and the `./` form fails that
match, which makes DMS offer to "repair" the user-owned entrypoint by
backing it up and appending its own include line.

DMS generates `dms/input.kdl` from its mouse, touchpad, keyboard, and focus
settings. Those directives live only in the generated fragment: DMS represents
disabled boolean options by omitting their KDL nodes, so an earlier
product-owned `tap`, `natural-scroll`, `numlock`, or `focus-follows-mouse` would
prevent the Settings toggle from turning it off. `cfg/input.kdl` retains only
the behavior DMS does not model (`workspace-auto-back-and-forth`). The portable
seed pins `keyboardNumlock = true` and `focusFollowsMouse = 1`, so moving
ownership keeps ZZ's defaults; DMS writes the latter with
`max-scroll-amount="0%"`, so hover focus does not scroll the view.

`dms/animations.kdl` carries the Settings → Animations style. DMS leaves it
empty until a style is picked, so ZZ's `cfg/animation.kdl` applies by default;
the entrypoint includes it after `defaults.kdl`, so a picked style wins. DMS
2.2 dropped the separate version-dependent `dms/binds-next.kdl`: its binds live
in `dms/binds.kdl`, which ZZ seeds.

`dms/binds.kdl` is the *only* niri file the Settings → Keyboard Shortcuts page
reads. `dms keybinds show niri` parses that fragment alone, so binds kept
anywhere else — including a product-owned `cfg/keybinds.kdl` — are
invisible to the UI and the page renders empty. Including the fragment is
therefore necessary but not sufficient: the shipped keybinds have to live
*in* it.

So ZZ's keybind defaults are seeded into `~/.config/niri/dms/binds.kdl`
from `templates/niri/dms-binds.kdl`, and the niri defaults tree carries no
keybinds at all. DMS parses the seeded KDL directly, preserving
`hotkey-overlay-title`, `allow-when-locked`, `allow-inhibiting`, and
`cooldown-ms`, and sorts the binds into its own categories for display.

DMS's default-vs-override layering does not reach niri, so ZZ's seed
cannot act as a revertible default layer. The niri provider tags a bind
`dms-default` when it comes from `dms/binds.kdl` and `config` otherwise,
and never emits `dms` (`core/internal/keybinds/providers/niri.go`); the
Settings UI computes `isOverride` as `source === "dms"`
(`Services/KeybindsService.qml`). The Overrides filter is therefore always
empty on niri no matter what the seed contains or what the user changes.
Hyprland gets the two-layer model — `dms/binds.lua` for DMS defaults and
`dms/binds-user.lua` for overrides — and only its provider produces the
`dms` source. Consequently the per-bind "Reset to Default" action deletes
the bind on niri rather than restoring anything, despite prompt wording
that says the DMS default will re-apply. The supported revert is
whole-file: `zz refresh niri/dms/binds.kdl`. Revisit this if a DMS release
adds a niri user-override fragment.

This makes keybinds user-owned rather than product-owned, with two
consequences. Changed defaults no longer reach an existing install
automatically; `zz refresh niri/dms/binds.kdl` re-seeds them, backing up
the current file first. And the first edit made in the Settings UI
rewrites the whole fragment, discarding the seed's comments and section
grouping while keeping every bind — so the seed's layout is a
seed-time convenience, not a format DMS maintains.

The screenshot defaults use the DMS native CLI (`dms screenshot`) rather
than the legacy niri IPC shim. Print captures the focused output, Ctrl+Print
and Mod+Shift+S select a region, and Alt+Print captures the focused window.
This keeps the shipped binds on the path that supports 10-bit buffers,
cross-output selection, last-region geometry, cursor capture, and scroll
capture.

DMS has no annotation step of its own, so every screenshot bind pipes the capture
(`dms screenshot ... --stdout`) into satty, the annotation editor the
`base-screenshot-tools` unit installs, through the linked
`zz-screenshot-annotate` helper. The helper sizes the editor window itself:
satty's smart resize reads the monitor before niri has placed the window, so
GTK reports the first listed output and a full capture on a larger monitor
opened in a small window. The helper reads the PNG size and the focused
output's logical size and scale from niri, opens a capture at its on-screen
size plus satty's toolbars, and scales anything larger down to 90% of the
output; GTK keeps the window wide enough for the toolbars. With `--stdout` DMS writes neither a
file nor the clipboard nor a notification; satty owns all three through the
seeded `~/.config/satty/config.toml`: Enter copies, saves to the same
`~/Pictures/Screenshots` path niri uses, and closes; Escape only copies and
closes, so skipping annotation keeps the capture on the clipboard in every
mode; closing the window discards it. A
cancelled region selection produces no image, and the helper exits on the
empty input without opening a window. On niri the window capture is
also copied by the compositor itself, which DMS cannot disable; satty's copy
replaces it when the editor closes with Enter or Escape. niri also posts its own
"Screenshot captured" notification for that capture, which it cannot be told to
skip, so the DMS settings seed carries a notification rule that drops it
(app name `niri`, summary `Screenshot captured`, action `ignore`) and satty's
notification stays the only one. A seeded window rule floats
the satty window so a small region capture does not open as a tiled column.

Window rules are seeded into `dms/windowrules.kdl` the way keybinds are
seeded into `dms/binds.kdl`, and for the same reason: Settings → Window
Rules only lists rules it reaches by following `include` lines literally
from `config.kdl`, and the `~/.zz/...` include of the product defaults is
never tilde-expanded, so a `window-rule` in `cfg/rules.kdl` was applied by
niri but invisible to the UI. `cfg/rules.kdl` now carries layer rules only.
At first start DMS writes its own `dms-floating-windows` and `dms-window-opaque`
rules through the same path, which rewrites the fragment in its own layout: every
seeded rule survives, the seed's comments do not.
The generic corner-radius rule that used to live there was dead config as
well: DMS always emits its own `geometry-corner-radius` rule into
`dms/layout.kdl`, which loads later and wins.

Colors are DMS's alone: `dms/colors.kdl` loads after `cfg/layout.kdl`, so
any color set there is dead config.

Gaps are the opposite: DMS models its value as an *override* on top of the
niri config, so the product baseline belongs in `cfg/layout.kdl` rather than
being expressed as an override. Border widths look like the same case but are
not, and the difference decides where each value has to live:

- **Gaps.** Only `niriLayoutGapsOverride = -2`, the UI's "Off" mode, makes
  DMS omit its `gaps` line. `-1` ("Auto") is not a deferral — it writes
  `max(4, bar spacing)`, which is `4` under this bar. So the seed pins `-2`.
- **Border and focus-ring.** There is no equivalent off mode. DMS writes both
  widths unconditionally from `niriLayoutBorderSize`, falling back to `2` even
  when the UI's "Override Border Size" toggle is off, so a width in
  `cfg/layout.kdl` is always dead config. ZZ accepts the upstream `-1` default
  and therefore does not pin a redundant seed value. A different product
  width would have to be selected through the Settings UI or pinned in the
  seed.

DMS writes one width to both `border` and `focus-ring`, so the two cannot
differ once it is running.

Display configuration is DMS-owned through `dms/outputs.kdl` (Settings →
Displays); there is no separate manual display seed. When something must
beat the DMS-managed configuration, the user-owned `config.kdl`
entrypoint can declare an output block above the includes — niri uses the
first matching output section.

## Theme seeding

The default look is the official Catppuccin registry theme, mocha flavor
with the blue accent (latte + blue in light mode).

- Catppuccin is downloaded at first login through DMS's `themes.install`
  backend request, the same operation used by Settings → Browse Themes.
  ZZ does not bundle or product-link theme files. DMS owns the downloaded
  `~/.config/dms/themes/catppuccin/` directory, including previews.
  Registry updates and removal remain available in DMS Settings. The
  backend refuses to install over an existing theme directory, so a
  leftover one without a `theme.json` (only preview images or a broken
  link) is cleared first; one holding anything else stops the action with
  its path instead of being deleted. `zz refresh` of the DMS settings runs
  the same request when the theme is missing, since the first-run
  checkpoint does not repeat once it has succeeded.
- `~/.config/dms/settings.json` is seeded once
  (seed-if-missing) with the theme selection keys
  (`currentThemeCategory: "registry"`, `currentThemeName: "custom"`,
  `customThemeFile`, `registryThemeVariants.catppuccin`) and the managed mono
  font. Every other key falls back to the DMS
  defaults, and the Settings UI owns the file afterwards. The seed emitters
  and path/theme-fact helpers live in `lib/dms.sh`; the seeds, greeter
  staging, planner, first-run waits, and doctor checks all derive the DMS
  paths from it.
- The settings seed carries no `configVersion`, which DMS reads as a file written
  for the current format, so it migrates nothing: a key from an older schema is
  silently ignored rather than converted. Keep the seed in the current format.
  Bar widget options sit on the widget's entry in `barConfigs` (the launcher logo,
  the workspace index), dock options on `dockConfigs`, and the corners follow the
  Material shape scale (`radiusMode: "scale"` at the default strength).
  `scripts/dms-seed-diff.sh` names a seeded key the specs no longer know. The
  workspace switcher uses the `cards` style: while it shows index numbers, the
  `pills` size follows the bar font and its Compact option has no effect.
- `~/.local/state/dms/session.json` is seeded with the
  managed default wallpaper; dark mode and an empty pinned-app list inherit
  their upstream defaults and are not redundantly serialized.
- `dms_seed_state_files_if_missing` (`lib/dms.sh`) is the single writer
  for both seeds plus the `dms-colors.json` placeholder. The greeter
  action (module 30) runs before the post-actions seeding (module 80) and
  needs the files to exist for its cache symlinks, so it calls the same
  seeder — never a bare placeholder, which would block the real seeds
  behind the seed-if-missing guard.
- Static fallbacks bridge the gap until the shell first renders its matugen
  templates: `templates/ghostty/dankcolors` and
  `templates/niri/dms-colors.kdl` carry the same Catppuccin mocha/blue
  values as the generated `~/.config/ghostty/themes/dankcolors` and
  `~/.config/niri/dms/colors.kdl` that later overwrite them.
- qt6ct and kdeglobals point at the matugen-generated
  `~/.local/share/color-schemes/DankMatugen.colors` KColorScheme — the
  same wiring the Settings "Apply Qt Colors" button would write, so Qt
  apps follow the theme with no manual step. Their icon theme is Breeze
  Dark rather than Yaru: KDE's icon loader falls back to Breeze for the
  KDE icon names Yaru lacks (`go-previous`, `view-list-icons`) and only
  recolors those SVGs under a theme that declares `FollowsColorScheme`,
  and Yaru's own symbolic icons carry a fixed grey fill that only GTK
  recolors, so Yaru leaves Qt toolbars with dark glyphs on dark windows.
  This depends on the DMS icon setting staying at "System Default": DMS
  rewrites `qt5ct.conf` and `qt6ct.conf` on every shell start under any named
  theme, and has no option to leave Qt alone.
- T3 Code follows the theme through its published-theme API, wired by the
  `ai-t3code` unit. The `t3code-theme` component renders `~/.cache/dms/t3code-theme.json`
  and its post-hook renames a copy to `~/.t3/userdata/themes/dms.json`, which
  T3 Code watches. The file carries the mode as its single `appearance`, so the
  app changes between light and dark with DMS rather than with the portal
  color scheme. The `t3code-theme` action publishes a first copy, from the
  current palette or the `templates/t3code/dms.json` Catppuccin fallback, and
  runs `t3 theme set dms` only while no environment theme is set: clients
  reapply every `theme set`, so repeating it would undo a later choice in the app.
- Strata is the session file manager, installed by the `base-strata` unit.
  It follows the theme through its custom-theme directory. The `strata` component renders
  `~/.cache/dms/strata-theme.toml` and its post-hook renames a copy to
  `~/.config/strata/themes/dms.toml`, which Strata watches and rereads in every
  open window. The rename matters: a Strata that starts while the selected theme
  is missing or half-written swaps in its fallback theme and saves that choice.
  The theme has no mode key; Strata picks its light or dark base from the
  background. The `strata-theme` action publishes a first copy, from the
  current palette or the `templates/strata/dms.toml` Catppuccin fallback, and
  only then writes `~/.config/strata/settings.toml` selecting it, and only when
  Strata has no settings file yet, so an existing one keeps its theme.
  Strata's own Omarchy following is not used: it reads
  `~/.local/state/omarchy/`, which only an Omarchy install provides.
- Strata is drawn as glass like Ghostty, a translucent background with opaque
  text, rather than a whole-window niri opacity. The theme colors stay
  opaque: Strata paints them on popovers and dialogs too, which niri does not
  blur. Instead the settings seed turns on Strata's own surface transparency
  (`transparency_enabled`, with `background_transparency = 10` for the same
  0.9 as Ghostty), which scales only the background and chrome surfaces and
  leaves text, icons, and selection fills opaque. Strata 1.4 no longer reads
  a user `style.css` and shows a startup notice while one exists. The
  `zz-strata-blur` window rule adds niri's blur without an `opacity`.
- Strata also serves the portal file chooser, so Open and Save dialogs match the
  file manager. `niri-portals.conf` prefers `strata;gtk;`, and GTK takes over
  when Strata's `.portal` file is absent. The `strata-file-manager` component
  links that file and its D-Bus service into `~/.local/share`, the only place
  Strata looks when it decides whether its chooser is configured. The dialogs
  use their own app ID, `io.github.lgse.Strata.FileChooser`, which the
  `zz-strata-blur` rule also matches; niri floats them without a rule.
  Strata's chooser lists local files only, so unmounted GVfs locations such as
  `smb://` and `mtp://` are not offered in it. The portal reads its preferences
  at startup, so a changed default applies from the next login. Restore default
  in Strata's settings removes only the links, which the next ZZ update
  recreates; to keep another chooser, copy `/etc/xdg/xdg-desktop-portal/niri-portals.conf`
  to `~/.config/xdg-desktop-portal/niri-portals.conf` and change its
  `FileChooser` line.
- GTK/libadwaita apps follow the theme through the upstream one-time
  opt-in: the `dms-gtk-theme` first-run checkpoint runs the shell's own
  `scripts/gtk.sh apply` (what the Settings "Apply GTK Colors" button
  invokes) from the runtime-extracted shell payload. For GTK4 that imports
  the generated `dank-colors.css` from the user `gtk.css`; for GTK3 it
  copies adw-gtk3 into `~/.local/share/themes` and drops the global import,
  because the colors are appended to that copy by `gtk.sh patch`. The shell
  only runs `patch` after a matugen worker pass, and the worker does not run
  again at login while the theme is unchanged, so the checkpoint runs
  `patch` itself right after `apply` (plus the gtk-theme gsettings flip the
  shell uses to make running GTK3 apps reload). After that, DMS's automatic
  `patch`/regeneration passes keep GTK apps synchronized on every theme
  change.
- Flatpaks reach the same files through a global `flatpak override`
  applied at install time: `xdg-config/gtk-3.0` and `gtk-4.0` for the
  generated colors and the GTK4 import, `xdg-data/themes` so GTK3 apps find
  the patched adw-gtk3 copy ahead of the pristine `org.gtk.Gtk3theme`
  runtime extension, `xdg-config/qt6ct`, `xdg-config/kdeglobals`, and
  `xdg-data/color-schemes` for Qt. The host `QT_QPA_PLATFORMTHEME=qt6ct` is
  forwarded into sandboxes where no qt6ct plugin exists, so the override
  also sets `QT_QPA_PLATFORMTHEME=kde`: the KDE runtime's platform theme
  reads kdeglobals and the DankMatugen color scheme, giving Qt Flatpaks the
  palette host Qt apps use.
- The icon theme follows the accent automatically (ported from the
  previous shell's icon sync): a ZZ matugen drop-in
  (`~/.config/matugen/dms/configs/zz-icon-theme.toml` — DMS appends every
  `*.toml` in that directory, under its `configDir` of `~/.config`, to
  its merged matugen config) renders the primary color to
  `~/.cache/dms/icon-theme-accent`, and its post-hook runs
  `zz-sync-icon-theme`, which picks the hue-nearest Yaru variant and
  applies it to gsettings (and to an existing GTK `settings.ini` value,
  which the shell reads first); qt6ct and kdeglobals keep Breeze and are not
  touched. The shell reads the GTK icon theme when it starts, so it picks up an
  accent change at the next login. DMS itself covers the companion
  GNOME accent-color sync once its GTK theming is active.
- Editors select the matugen-generated themes by name: VS Code
  `Dynamic Base16 DankShell` (extension `danklinux.dms-theme`), Zed
  `DankShell Dark` / `DankShell Light`.
- Starship follows the theme through the same drop-in mechanism
  (`zz-starship.toml`): starship cannot include external files, so the
  palette renders to `~/.cache/dms/starship-palette.toml`
  and the post-hook `zz-sync-starship-palette` splices it into the
  marker-delimited `[palettes.zz]` block of the user-owned
  `starship.toml` (everything outside the markers is preserved; removing
  the markers opts out). The prompt uses a fixed Powerline layout with native
  Starship modules and direct DMS color mappings, without custom separator
  commands. Every theme uses DMS's generated colors directly. The helper
  derives `on_surface0`, `on_peach`, `on_green`, `on_teal`, `on_blue`, and
  `on_mauve` for segment text. All sections share exactly two theme shades,
  `text` (DMS `on_background`) and `base` (DMS `background`), choosing
  whichever has the higher contrast against each background. There are no per-section overrides or white/black fallbacks;
  achievable contrast depends on the theme's pair of shades.
  The language, Docker, and clock backgrounds use terminal slots 14, 4, and
  11 respectively. Backgrounds and separators keep the generated colors. Existing user-owned
  layouts adopt these foreground tokens through `zz refresh starship.toml`.
  The static palette in `templates/starship.toml` is only a pre-render fallback.
- btop has no upstream DMS template and its `TTY` builtin leans on the
  terminal ANSI palette, whose generated slots are not a classic ramp; a
  ZZ matugen drop-in (`zz-btop.toml`) renders the managed
  `templates/btop/dank.theme`-shaped theme to
  `~/.config/btop/themes/dank.theme` (seeded statically as a fallback)
  and the btop config selects it as `dank`.
- Firefox theming (optional `browsers-firefox-theme` unit) uses Pywalfox:
  the native host is pip-installed per user (Fedora does not package it;
  the unit installs `python3-pip`, which Fedora's `python3` does not
  bundle), and `~/.cache/wal/colors.json` symlinks to the DMS template
  output `~/.cache/wal/dank-pywalfox.json`, the upstream-documented
  bridge. A pre-existing regular `colors.json` (a standalone-pywal
  palette) is backed up before the link replaces it.
  The registered `zz-firefox-theme-host` adapter sends the current palette
  when the extension connects, then hands native messaging to Pywalfox.
  This initializes fresh profiles automatically: upstream Pywalfox's startup
  fetch otherwise runs only after the user has applied a theme once.
- Every other browser choice includes a `browser-theme:<choice>` action.
  Zen's native profile registry is read from `~/.config/zen/profiles.ini`
  or `~/.zen/profiles.ini`; before its first launch the action registers a
  default profile. Each registered profile enables user stylesheets and
  imports `~/.config/dms/zen.css` before personal CSS rules.
  This is the [upstream DMS Zen integration](https://github.com/duxlabs-dev/dux-docs/blob/master/docs/dms/application-themes.mdx),
  not Pywalfox. Fresh installs load the CSS on their first launch. An already
  running Zen needs a restart after setup or later palette changes; live
  palette updates are not supported by this integration.
- Chrome, Chromium, Brave, and Helium use Chromium's native
  `BrowserThemeColor` machine policy. The `browser-theme` configuration component
  installs a matugen drop-in that renders `colors.background.default.hex` to
  `~/.cache/dms/browser-theme.color`. Its post-hook writes the color
  policy and asks running browsers to reload it with
  `--refresh-platform-policy --no-startup-window`, without restarting them.
  Chromium derives its browser colors from this seed; it does not receive an
  exact copy of every DMS palette entry.
- The browser action enrolls the selected policy directory by creating
  `zz-theme.json`: `/etc/chromium/policies/managed` for Fedora Chromium and
  Helium, `/etc/opt/chrome/policies/managed` for Chrome, and
  `/etc/brave/policies/managed` for Brave. The first install uses the current DMS
  background when available, otherwise the shipped default's background until
  DMS first renders. Profile preferences and profile locks are not modified.
- `/usr/lib/zz/browser-theme-policy` is a root-owned script, updated as managed system configuration. A scoped
  sudoers rule allows wheel users to invoke that fixed script with `/usr/bin/bash`
  and pass exactly one six-digit hex color.
  The helper accepts no paths, verifies root ownership and non-writable parents,
  atomically replaces only enrolled `zz-theme.json` files, and leaves other
  policies alone. The unprivileged post-hook runs the browser reload commands
  only for browsers with a running default profile. No browser starts merely
  because the theme changed.
- These policies apply to every profile and make the browser report that its
  theme is managed. Chromium and Helium share their policy directory. As with
  other machine policies, multiple desktop users share the most recently applied
  color. Removing `zz-theme.json` opts that policy directory out of future sync.
- The integration sets the browsers' native managed policies. Only
  `BrowserThemeColor` is emitted: Helium 0.17.0.1 accepts it but reports the
  `BrowserColorScheme` policy as unknown. DMS's mode-aware background supplies
  the light/dark seed instead.

## Plugins

ZZ ships DMS plugins from the checkout rather than through the plugin
registry: each plugin lives under
`dotfiles/dms/.config/dms/plugins/<Name>/` and is
product-linked as a whole directory into
`~/.config/dms/plugins/<Name>`. DMS lists a symlinked plugin
directory like a real one, and linking the directory (not each file) means
files added later reach existing installs on the next `zz update zz` without
new managed-config rows. The system tier under
`/etc/xdg/quickshell/dms-plugins` is deliberately unused: `system-file` mode
copies single files, so updates would stop flowing, and the user tier would
shadow it anyway.

Enablement is data DMS keeps in
`~/.config/dms/plugin_settings.json`, keyed by plugin id. The
base `dms` component carries a `seed-if-missing` row for that file with no
source: it is rendered, like `settings.json`, by the DMS state seeding in
`lib/dms.sh` from `templates/dms/plugin-settings-seed.json`, which enables
every shipped plugin, minus the ids whose plugin component the plan left
out. One rendered seed on the base component is what lets two plugins share
the file (a managed-config path may appear only once) while a deselected
choice still seeds nothing for itself. DMS consults the flag only when it
discovers the plugin directory, which on a fresh install happens at first
login, after both the links and the seeds are in place.

Unlike the other seeds, plugin defaults are not one-shot: a plugin ZZ starts
shipping after an install is on by default there too. After the seeds,
post-actions runs `dms_apply_plugin_defaults` (`lib/dms.sh`), which adds the
planned ids the live `plugin_settings.json` lacks as enabled (every key the
user has set, disabled ones included, is kept), inserts each planned bar
widget into the live `settings.json` bar the way the seed places it (before
the first seed neighbor still in that section, else after the last
preceding one, else at the end, in the bar named `default`), and, when the
target user's shell answers IPC, asks it to rescan and enable the new ids so
they load without a re-login. A widget is placed once per plugin, recorded
in `~/.local/state/zz-fedora/dms-placed-widgets`, so a widget the user
removes afterwards stays removed; DMS watches both files, so a running
shell picks the edits up. The seed-diff tool does not cover plugin
settings, and `zz refresh` does not list the file (rendered seeds have no
source to restore from). A bar widget therefore needs its id in a
`barConfigs` section of `templates/dms/settings-seed.json` for both paths;
the settings emitter strips the ids of shipped plugins whose component is
not in the plan, because DMS lists an unresolved widget id as an
unavailable entry in the bar editor.

Shipped plugins:

- **ZZ menu** (`zzMenu`, base, component `dms`): the desktop's command
  menu, a composite plugin with a bar widget and a launcher surface. The
  bar button's popout is the menu proper (`ZzMenuPanel.qml`): groups open
  as submenus with a breadcrumb and a back arrow, the keyboard drives it
  (arrows, Enter, Backspace or Left to go up, Escape), and typing narrows
  the current group first and everything below it after that. Like the
  launcher it has two homes: the bar button drops it under the pill, and
  the Super+Z bind opens the same panel in a centered `DModal` over a
  dimmed background through the shell's widget IPC
  (`dms ipc call widget toggleWith zzMenu root`; `openWith zzMenu <group>`
  opens a group, a dotted id for a nested one). The root is organized by
  intent, not by `zz` command, and stays short: Add or remove apps, Update,
  Desktop (Niri chores the shell has no page for, and restarting the shell),
  Setup (AI agent, SSH, the .NET dev certificate, resetting the default apps
  or a config to the ZZ default), Troubleshoot (doctor, crashes, logs,
  plugin rescan, first-run, debug bundle), and Learn (the keyboard shortcut list
  and documentation links). The menu does not mirror the CLI: rarely needed
  variants (single .NET updaters, the log path) stay CLI-only, and it
  carries no shortcuts to apps the launcher already opens. The menu is data:
  `menu.json` in the plugin directory, an object keyed by dotted ids where
  the dots are the tree, overlaid entry by entry with
  `~/.config/zz-fedora/menu.json`. `scripts/zz-menu-inventory`
  (`/usr/bin/python3`, stdlib) merges the two, evaluates every `when` guard
  in one shell batch, expands the providers (`refresh` from `zz refresh
  --list`; `agent` from `zz agent list --json`, a launch row and a
  default-agent picker; `apps` from `zz app list --json`, an Install group
  of the absent choices and a Remove group of the installed ones, each by
  category, so the action is chosen before the app), and prints the groups
  (with their parent) and rows;
  `ZzMenuInventory.qml`, shared by both surfaces, runs it and the rows. The
  launcher surface behind the `zz` trigger is search only: the launcher
  closes after any plugin item executes and cannot hold a submenu open, so
  there each row carries its group path in the subtitle and as search
  words, and the top-level groups are the launcher's categories. A row
  marked `terminal` runs through `scripts/zz-menu-run`, which opens
  `xdg-terminal-exec` (falling back to `ghostty`) and holds the window
  until a key is pressed so output and sudo prompts stay visible, except
  after Ctrl-C; a row that also says `hold: false` (an editor,
  the AI agent) gets a window that closes when the program exits.
  Other rows run detached in a login shell. It is base because a ZZ desktop without its
  own menu is incomplete and it needs no wizard visibility; the doctor
  reads its manifest through the link. A test keeps every `zz` row naming
  a real command and update target.
- **Keyboard Shortcuts** (`zzKeybindings`, base, component `dms`): every Niri bind
  in one searchable list that runs the bind picked. A daemon
  plugin with no bar surface: the seeded Super+/ and Super+K binds call the shell's
  plugin IPC (`dms ipc call plugins toggle zzKeybindings`), which reaches
  the daemon's `toggle()`, and the daemon opens a centered `DModal`.
  `scripts/zz-keybindings` (`/usr/bin/python3`, stdlib) builds the rows on
  every open from `dms keybinds show niri`, the parser behind Settings >
  Keyboard Shortcuts, which reads the whole Niri config and not only the DMS
  fragment. Each row is the chord as keycaps (Mod resolved to the
  session's mod key, keys named as printed: `~`, `,`, `←`, `VOLUME UP`)
  and a name: the `hotkey-overlay-title`, else one derived from the media
  key or the action (`focus-workspace 3` reads "Switch to workspace 3").
  A second chord for the identical action under the same name joins the
  first's row while the pair fits the chord column; a bare hardware key
  never pairs with a modifier chord. Rows are ranked by rules over name and
  action (the terminal, the ZZ menu, the launcher, browser, and the other
  shell surfaces first; window, workspace, monitor, and sizing chords next;
  media keys, the list's own chords, the Niri overlay, and quit last), and
  binds hidden with `hotkey-overlay-title=null` stay hidden. The search is
  `fzf --filter` (base `shell-fzf` unit) over one line per row, so fzf
  ranks matches and its query syntax works; a chord typed out in full is
  lifted to the top, and ties keep the list's order. Unranked rows keep the
  order DMS prints them in: its categories alphabetically, config order
  within each. Enter or a
  click runs the row's bind through `niri msg action` (`spawn-sh` gets the
  command line verbatim; arguments follow `--`; action properties become
  long options) after the modal has closed, so it acts on the window that
  had focus. Ctrl+E opens Settings > Keyboard Shortcuts to edit binds. DMS
  ships its own read-only cheat sheet (`dms ipc call keybinds toggle
  niri`), and Niri has its hotkey overlay; this list replaces both because
  it shows every bind either does and also ranks, names, merges, and runs
  them. Niri's overlay therefore has no bind of its own (it already skips
  its startup showing): the seeded binds and the ZZ menu row fall back to
  it when the plugin IPC does not answer `TOGGLE_SUCCESS` (the IPC exits 0
  either way), so a missing or failed plugin still leaves a reference on
  the key. Super+K opens the list too, which takes the up key out of the
  seeded H/J/K/L focus set; Super+Up still focuses the window above and
  Super+Ctrl+K still moves it up. A `spawn` argument holding a space runs
  split in two, because DMS prints arguments unquoted (`sh -c`, `bash -c`,
  and `spawn-sh` are exact); binds `niri msg action` cannot run
  (recent-windows actions such as `next-window`, the list read from the
  installed `niri msg action --help`) stay listed but only work from the
  keyboard.
  It is base because the seeded binds and the ZZ menu's Learn row call it;
  the doctor reads its manifest through the link and warns when the bind
  is missing from an older `binds.kdl`.
- **Agent usage** (`agentUsage`, unit `ai-agent-usage`, component
  `dms-plugin-agent-usage`): a bar pill plus a one-page popout with a section
  per Claude Code, Codex, and OpenCode subscription: each limit window's meter
  and reset countdown, a sign-in link when one lapsed, a launch button, a
  summary line over the token counts, and the Claude Code and Codex mascots,
  whose moods follow the running sessions (`scripts/session-state`, polled only
  while the popout is open; the Codex artwork is found at runtime by
  `scripts/codex-pet`, never committed). The widget only displays records:
  `scripts/update-usage` inside the plugin runs one stdlib-Python collector
  per agent (`/usr/bin/python3`, the unit's package; `rg`, when installed, reads pi and omp sessions) and writes
  `~/.local/state/zz-fedora/agent-usage/<agent>.json`, which the QML watches
  through `FileView`. Claude limits come from Anthropic's OAuth usage
  endpoint with the signed-in CLI's token; Codex limits from the Codex
  app-server RPC; OpenCode Go limits from OpenCode's usage endpoint. Tokens
  count once, under the provider that bills them, wherever a session ran. Each
  credential keeps its last answer under `~/.cache/zz-fedora/agent-usage/` so a
  popout opened twice in a row does not probe twice and a failed probe keeps
  the last known numbers, with their age on hover and elapsed windows back at
  zero. The pill collapses out of the bar until a record carries usage, which
  is why it sits in the default bar layout. Optional multi-device aggregation
  merges JSON snapshots from a user-chosen synced folder; rate limits are never
  merged.

- **GitHub** (`github`, unit `dev-github`, component `dms-plugin-github`):
  the GitHub mark in the bar with a popout for notifications, pull
  requests, issues, and Actions runs, pages that act on them, and pages
  for the repositories, commits, releases, files, and profiles they link
  to; the plugin's README is the feature and `gh` command reference.
  Integration points:
  - It is a composite plugin: a `daemon` surface (`GitHubDaemon.qml`) owns
    the data, the background polls, the desktop notifications, and the
    pop-out windows once, and each bar's `widget` surface reads it through
    `pluginService.pluginDaemonInstances`, so extra monitors add marks,
    not requests; a panel on screen polls what it shows.
  - It talks to GitHub only through `gh` (GraphQL query files under
    `queries/`, `gh api` for notifications and job logs, `gh run`, and the
    matching `gh` subcommand for a change), so it never handles a token: a
    signed-out CLI dims the mark and the popout offers `gh auth login` in a
    terminal. The only other network access is images: the signed URLs in
    GitHub's rendered HTML, a public repository's README pictures and
    picture files on `raw.githubusercontent.com`, and the public avatars on
    `avatars.githubusercontent.com`, none carrying a credential.
    Subscribing to a page needs the `notifications` scope, which the bell
    offers through `gh auth refresh -s notifications`.
  - With nothing on screen it polls only the bar's counts (on the refresh
    interval, 5 minutes by default; the same answer tells which account
    `gh` is on, so `gh auth switch` shows up) and conditional notification
    requests
    (a 304 is free), and announces new threads through `notify-send`
    (`libnotify`, which the unit installs; `gh` is base through `shell-gh`,
    and the unit names it anyway). What was announced is plugin state per
    account. The same new threads run the user's automations (a reason,
    a subject type, and a repository picked in the settings, and a command, run through `sh -c` with the
    thread in `GITHUB_NOTIFICATION_*` variables, never on its command
    line).
  - Sizes, the popout's scope, the recent repositories, and the announce
    record are plugin state
    (`~/.local/state/dms/plugins/github_state.json`), not
    settings, so they stay per machine. Windows are DMS windows (app id
    `dev.duxlabs.shell`, which the seeded window rules open floating).
  - The seeds enable it and place it before the agent usage pill.
    `tests/github_plugin.bats` tests its logic library (`GitHubLogic.js`)
    directly under Node, and its data layer (`GitHubData.qml`) in a
    headless `dms qs` runtime with `gh` scripted (`tests/support/github_data`,
    skipped where `dms` is not installed).

- **Proton manager** (`protonManager`, unit
  `gaming-proton-manager`, component `dms-plugin-proton-manager`)
  replaces the optional external Proton manager in the gaming catalog. Selected
  installs enable its daemon through the plan-filtered plugin seed and link
  `dotfiles/dms/.config/dms/plugins/ProtonManager/proton-manager.desktop`
  into the user application directory. **Proton Manager** appears under **Apps**
  in the DMS launcher; its desktop entry calls the daemon through plugin IPC to
  open a normal `DFloatingWindow`, like System Monitor, with move/resize
  controls and normal focus switching. Closing unloads the UI once idle; read-only
  requests are cancelled, while explicit mutations finish before unloading. It has no bar widget or launcher-plugin results. Its product-linked
  directory is
  `dotfiles/dms/.config/dms/plugins/ProtonManager/`.
  The themed manager discovers native and Flatpak Steam, Heroic, Lutris, Bottles
  and WineZGUI destinations. Source pickers offer multiple Proton forks, Wine
  variants and launcher-supported DXVK/VKD3D components, with CPU filtering,
  release notes and progress. Steam offers game search and numeric App IDs,
  active and per-game selections. Missing or incompatible selected builds fail with a clear launch error.
  Fedora Python 3 performs the work outside the QML event loop. An authenticated
  `gh` CLI is used opportunistically for GitHub metadata, with anonymous HTTPS as
  the fallback. Persistent page caching and rate-limit cooldowns reduce API traffic. No Steam config
  files are rewritten. First use registers **Proton Manager** and requires one Steam
  restart plus opt-in in each game's Compatibility settings; subsequent changes
  route the next launch through a fixed Steam runtime contract. Builds needing
  another runtime must be selected directly in Steam. The wrapper executes
  installed builds in place, preserves launch arguments, and verifies the
  runtime contract again at launch. JSON changes are atomic and mutations are
  serialized per launcher destination. Downloads verify published SHA-512/SHA-256
  checksums or asset digests; older assets without checksums are labelled HTTPS only.
  Downloads reject unsafe archive paths/links and publish only after safe extraction;
  cancellation cleans staging. Removal is restricted to unreferenced plugin-installed
  builds while Steam and games are closed. Other launchers also require closing
  the launcher and clearing references in its settings before removal. Non-Steam
  runner selection stays in the owning launcher; Wine prefixes are not modified.
  See the plugin's README for supported sources, first use,
  storage, download limits and offline behavior.

## Greeter

`dms-greeter` (greetd), packaged as `dux-greeter` and maintained in the standalone
`duxlabs-dev/dux-greeter` repository, replaces the previous
shell-specific greeter. The
RPM scriptlets own the system heavy lifting (greeter user, SELinux
contexts, `/etc/pam.d/greetd`, greetd config creation/repair,
graphical.target). The `dms-greeter` action (`lib/actions/dms-greeter.sh`)
adds only what the package cannot know:

- installs the package pinned to the `duxlabs/dux-repo` COPR and re-asserts the
  greetd session config when a foreign config survived the scriptlet;
- replicates the root-side plumbing of upstream `dms-greeter enable`/`sync`
  for the target user (the upstream commands act on the *invoking* user, so
  they cannot be called from the root install path): `greeter` group
  membership, `g:greeter:rX` ACLs on the home traversal path and the DMS
  state dirs, the 2770 greeter-owned `/var/cache/dms-greeter{,/users}`
  cache, and the `settings.json`/`session.json`/`colors.json` symlinks into
  the user's live DMS state;
- rewrites the `system-auth` auth include in `/etc/pam.d/greetd` to
  `password-auth`. Fedora's default authselect profile enables
  `with-fingerprint`, which puts `pam_fprintd` ahead of `pam_unix` in
  `system-auth`; a fingerprint login gives `pam_gnome_keyring` no password,
  so the login keyring stays locked and the first Secret Service client
  (for example `gh` behind the GitHub widget) raises an unlock prompt.
  `dms-greeter sync` manages only its own block in that file and leaves an
  included `pam_fprintd` to authselect, so the greeter's "Enable
  fingerprint at login" toggle cannot turn it off. `password-auth` is the
  authselect stack without `pam_fprintd`: sudo and polkit keep fingerprint
  auth, and the greeter toggle again decides whether login offers a
  fingerprint (through its own managed block);
- enables greetd as the fallback graphical login, skipping (with a recorded
  skip) when another display manager is already enabled.

The `greeter-gpu-wait` managed-config component (selected by
`base-login-manager`) installs a greetd drop-in,
`/usr/lib/systemd/system/greetd.service.d/50-zz-gpu-ready.conf`, that runs
`/usr/lib/zz/greeter-wait-for-gpu` before the greeter starts. niri picks its
primary GPU once at startup (smithay's `udev::primary_gpu`: the `boot_vga`
card, whether or not udev has processed it) and never picks again. Fedora's
NVIDIA driver packages leave their modules out of the initramfs, so the driver
loads from the real root while greetd is starting. A greeter started in that
window either takes the firmware `simpledrm` card, whose parent is the boot
GPU and which the real driver removes moments later, or opens the new card
before udev has applied its SELinux label and permissions. Either way it
renders a black screen.

The helper only waits; it never loads a driver. It runs
`udevadm wait --initialized=yes` on every PCI display controller (class
`0x03`), then on the card and render nodes found under them. In systemd 255
and later that wait also covers a device's `RUN` steps (`ID_PROCESSING`), and
udev's driver load (`RUN{builtin}+="kmod load"` in `80-drivers.rules`, which
honors blacklists) is one of them. `nvidia_drm` registers its DRM devices from
module init, so its nodes exist once the controller's event completes. udev
applies node permissions and SELinux labels before it marks a device
initialized, so the node wait covers both. akmods, which builds and loads a
missing module at boot, already orders itself before `display-manager.service`.
A GPU without a driver (none installed, blacklisted, or `vfio-pci`) has no
nodes, so the helper returns as soon as udev has handled its event. GDM does
the equivalent before starting its login display: it ignores `simpledrm`
cards and waits up to 10 seconds for the boot GPU's card. Both waits share
one 30-second deadline, well inside greetd's 90-second start timeout, and the
helper always exits 0. It covers PCI GPUs from any vendor and is installed
with `base-login-manager` on every system, where the drop-in stays inert
unless greetd is the enabled display manager. GPUs off the PCI bus (SoC
platform GPUs, USB displays) are not waited on; their drivers either load
from the initramfs or are not the boot display. A display controller whose
udev event hangs holds the greeter for the full deadline, after which it
starts as it would have without the helper. Installing or changing a managed
file under a systemd system unit directory reloads systemd once at the end of
the managed-configuration pass, so a later restart uses the new drop-in.

The sudo-free per-user preview slot (`dms-greeter sync --profile`) runs as
a first-run checkpoint once the user's shell state exists. The capability
probe remains as protection against an incomplete or independently packaged
greeter; without the command, the checkpoint completes and the greeter still
follows the theme through the cache symlinks.

## First-run contract

`modules/85-first-run.sh` keeps the independent-checkpoint model:

- `dms-registry-theme` installs Catppuccin through the running DMS backend
  when the seeded default is still selected and its file is missing. It
  verifies the downloaded theme and restarts DMS once to load it. A failed
  request leaves the checkpoint pending; already installed themes and user
  theme selections are left alone. The theme-generation checkpoint runs
  only after registry installation succeeds.
- `dms-theme` waits for the shell socket (`dms ipc call wallpaper get`) and
  then for the generated theme artifacts this install consumes (Ghostty
  `dankcolors`, `DankMatugen.colors`). There is no explicit "apply" IPC —
  DMS regenerates templates at startup and on theme changes — so artifact
  content is the completion signal: the Ghostty artifact is pre-seeded at
  the same path, so it only counts once its content diverges from the
  seed. Timeouts warn and retry at next login, bounded at three failed
  logins — after that the checkpoint completes with a warning instead of
  taxing every login, and the doctor checks surface the missing artifacts.
- `dms-gtk-theme` resolves the embedded shell's runtime payload and runs its
  `gtk.sh apply` followed by `gtk.sh patch` once the generated GTK colors
  exist, applying the same one-time GTK opt-in as the Settings button plus
  the GTK3 color patch the shell would otherwise defer to the next theme
  change, so GTK theming is automatic from the first login.
- `dms-greeter-profile` runs `dms-greeter sync --profile` unless the
  greeter action (or its user sync) was skip-recorded.

## Verification surface

- `tests/dms_theme.bats` and `tests/support/dms_registry_theme.py` cover
  registry requests, downloaded-file verification, retries, and idempotency.
- `tests/dms_plugins.bats` + `tests/support/dms_plugin.py` validate the
  shipped plugin manifests against the upstream schema, the catalog wiring,
  the enablement seed, and the collectors against fixture transcripts.
- `tests/packages_orchestration.bats` covers the greeter action;
  `tests/post_actions.bats` covers the seeds and first-run checkpoints;
  `tests/fedora_sources.bats` covers the COPR/Terra ownership rules.
- `dms doctor` runs best-effort in `zz doctor` diagnostics.
