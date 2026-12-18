#!/usr/bin/env bats

load "helpers/common"

setup() {
  setup_test_env
  source_core
  source_modules
}

@test "skip user config preserves target-user files during post-actions" {
  build_test_plan
  SKIP_USER_CONFIG=1
  DRY_RUN=0
  mkdir -p "$TARGET_HOME/.config/niri" "$TARGET_HOME/.config/ghostty"
  printf 'personal niri\n' >"$TARGET_HOME/.config/niri/config.kdl"
  printf 'personal ghostty\n' >"$TARGET_HOME/.config/ghostty/config"

  run module_80_post_actions

  [ "$status" -eq 0 ]
  assert_contains "$output" "Skipping target-user configuration, assets, defaults, and services"
  assert_equal "personal niri" "$(cat "$TARGET_HOME/.config/niri/config.kdl")"
  assert_equal "personal ghostty" "$(cat "$TARGET_HOME/.config/ghostty/config")"
}

@test "post-actions registers the first-run hook and report before any failable seed" {
  for fn in install_zz_launcher configure_default_applications \
    install_bundled_wallpapers install_starship_config \
    install_ghostty_theme_seed_if_missing \
    install_niri_dms_colors_seed_if_missing install_niri_dms_binds_seed_if_missing \
    configure_flatpak_theme_access \
    enable_user_services register_first_run_hook write_managed_files_report \
    install_dms_state_seeds_if_missing; do
    eval "$fn() { printf '$fn\n' >>'$TEST_ROOT/order.log'; }"
  done
  install_qt_theme_config() {
    printf 'install_qt_theme_config\n' >>"$TEST_ROOT/order.log"
    die "Could not back up example before replacing it"
  }

  run module_80_post_actions

  [ "$status" -ne 0 ]
  assert_file_line "$TEST_ROOT/order.log" "register_first_run_hook"
  assert_file_line "$TEST_ROOT/order.log" "write_managed_files_report"
  hook_line="$(grep -n '^register_first_run_hook$' "$TEST_ROOT/order.log" | cut -d: -f1)"
  seed_line="$(grep -n '^install_qt_theme_config$' "$TEST_ROOT/order.log" | cut -d: -f1)"
  [ "$hook_line" -lt "$seed_line" ]
  # The DMS state seeds are a first-login correctness guarantee: they
  # must land before any failable seed can cut the step short.
  dms_seed_line="$(grep -n '^install_dms_state_seeds_if_missing$' "$TEST_ROOT/order.log" | cut -d: -f1)"
  first_failable_line="$(grep -n '^configure_default_applications$' "$TEST_ROOT/order.log" | cut -d: -f1)"
  [ "$dms_seed_line" -lt "$first_failable_line" ]
  # The die really cut the step short: nothing after the failing seed ran.
  refute_file_line "$TEST_ROOT/order.log" "configure_flatpak_theme_access"
  refute_file_line "$TEST_ROOT/order.log" "enable_user_services"
}

@test "default application setup applies selected MIME defaults" {
  build_test_plan "desktop=audio-player,text-editor,video-player"
  run_cmd_as_user() {
    local user="$1"
    shift
    printf '%s:%s\n' "$user" "$(printf '%q ' "$@")" >>"$TEST_ROOT/commands.log"
  }

  run_without_bats_debug_trap configure_default_applications

  assert_file_contains "$TEST_ROOT/commands.log" "xdg-mime default org.gnome.Showtime.desktop video/mp4"
  assert_file_contains "$TEST_ROOT/commands.log" "xdg-mime default org.gnome.Showtime.desktop video/x-matroska"
  assert_file_contains "$TEST_ROOT/commands.log" "xdg-mime default org.gnome.Decibels.desktop audio/mpeg"
  assert_file_contains "$TEST_ROOT/commands.log" "xdg-mime default org.gnome.TextEditor.desktop text/plain"
  assert_file_contains "$TEST_ROOT/commands.log" "xdg-mime default io.github.lgse.Strata.desktop inode/directory"
}

@test "update mode reapplies MIME defaults only for packages that remain installed" {
  build_test_plan "desktop=audio-player"
  UPDATE_MODE=1
  DRY_RUN=0
  fedora_package_installed() {
    [[ "$1" == "strata" ]]
  }
  desktop_file_installed_for_user() { return 0; }
  have_cmd() {
    return 1
  }
  run_cmd_as_user() {
    local user="$1"
    shift
    printf '%s:%s\n' "$user" "$(printf '%q ' "$@")" >>"$TEST_ROOT/commands.log"
  }

  run_without_bats_debug_trap configure_default_applications_from_tsv

  assert_file_contains "$TEST_ROOT/commands.log" "xdg-mime default io.github.lgse.Strata.desktop inode/directory"
  refute_file_contains "$TEST_ROOT/commands.log" "org.gnome.Decibels.desktop"
}

@test "MIME defaults ZZ already applied are left alone so a later user pick survives" {
  build_test_plan "desktop=text-editor"
  DRY_RUN=0
  ensure_state_dirs
  desktop_file_installed_for_user() { return 0; }
  run_cmd_as_user() {
    local user="$1"
    shift
    printf '%s:%s\n' "$user" "$(printf '%q ' "$@")" >>"$TEST_ROOT/commands.log"
  }

  run_without_bats_debug_trap configure_default_applications_from_tsv
  assert_file_contains "$TEST_ROOT/commands.log" "xdg-mime default org.gnome.TextEditor.desktop text/plain"
  assert_file_line "$(applied_defaults_file)" $'text/plain\torg.gnome.TextEditor.desktop'

  # An unchanged intent is not reasserted over whatever the user picked since.
  : >"$TEST_ROOT/commands.log"
  run run_without_bats_debug_trap configure_default_applications_from_tsv
  [ "$status" -eq 0 ]
  assert_contains "$output" "ZZ already applied them"
  refute_file_contains "$TEST_ROOT/commands.log" "xdg-mime default"

  # A changed intent (here, a different app recorded last time) is applied.
  sed -i 's|^text/plain\t.*|text/plain\tother.desktop|' "$(applied_defaults_file)"
  run_without_bats_debug_trap configure_default_applications_from_tsv
  assert_file_contains "$TEST_ROOT/commands.log" "xdg-mime default org.gnome.TextEditor.desktop text/plain"
  assert_file_line "$(applied_defaults_file)" $'text/plain\torg.gnome.TextEditor.desktop'

  # zz defaults reasserts every intent.
  : >"$TEST_ROOT/commands.log"
  REAPPLY_DEFAULTS=1
  run_without_bats_debug_trap configure_default_applications_from_tsv
  assert_file_contains "$TEST_ROOT/commands.log" "xdg-mime default org.gnome.TextEditor.desktop text/plain"
}

@test "a MIME default whose xdg-mime call failed is retried by the next run" {
  build_test_plan "desktop=text-editor"
  DRY_RUN=0
  ensure_state_dirs
  desktop_file_installed_for_user() { return 0; }
  run_cmd_as_user() { return 1; }

  run_without_bats_debug_trap configure_default_applications_from_tsv

  refute_file_contains "$(applied_defaults_file)" "text/plain"
}

@test "a MIME default is not set to a missing app and is applied again once the app returns" {
  build_test_plan "desktop=text-editor"
  DRY_RUN=0
  ensure_state_dirs
  run_cmd_as_user() {
    local user="$1"
    shift
    printf '%s:%s\n' "$user" "$(printf '%q ' "$@")" >>"$TEST_ROOT/commands.log"
  }
  desktop_file_installed_for_user() { return 0; }
  run_without_bats_debug_trap configure_default_applications_from_tsv
  assert_file_line "$(applied_defaults_file)" $'text/plain\torg.gnome.TextEditor.desktop'

  # The app is removed (or its install failed): no default names it, and the
  # record forgets it.
  : >"$TEST_ROOT/commands.log"
  desktop_file_installed_for_user() { [[ "$1" != "org.gnome.TextEditor.desktop" ]]; }
  run_without_bats_debug_trap configure_default_applications_from_tsv
  refute_file_contains "$TEST_ROOT/commands.log" "org.gnome.TextEditor.desktop"
  refute_file_contains "$(applied_defaults_file)" "org.gnome.TextEditor.desktop"

  # Installing it again makes it the default again.
  desktop_file_installed_for_user() { return 0; }
  run_without_bats_debug_trap configure_default_applications_from_tsv
  assert_file_contains "$TEST_ROOT/commands.log" "xdg-mime default org.gnome.TextEditor.desktop text/plain"
}

@test "applied defaults load from a record with a blank or partial last line" {
  DRY_RUN=0
  ensure_state_dirs
  printf 'text/plain\torg.gnome.TextEditor.desktop\nweb-browser\n' >"$(applied_defaults_file)"

  load_applied_defaults

  assert_equal "org.gnome.TextEditor.desktop" "${APPLIED_DEFAULTS[text/plain]}"
  [[ -z "${APPLIED_DEFAULTS[web-browser]:-}" ]]
}

@test "a dry run records no applied defaults" {
  build_test_plan "desktop=text-editor"
  ensure_state_dirs
  run_cmd_as_user() { :; }

  run_without_bats_debug_trap configure_default_applications_from_tsv

  [[ ! -e "$(applied_defaults_file)" ]]
}

@test "the default browser is set once per selected browser so a later user pick survives" {
  set_category_override browsers "zen,helium"
  PREFERRED_BROWSER="zen"
  TARGET_USER=test-user
  DRY_RUN=0
  ensure_state_dirs
  desktop_file_installed_for_user() { return 0; }
  run_cmd_as_user() {
    local user="$1"
    shift
    printf 'user:%s:%s\n' "$user" "$*" >>"$TEST_ROOT/browser-default-commands.log"
  }

  configure_selected_browser_default
  assert_file_contains "$TEST_ROOT/browser-default-commands.log" "xdg-settings set default-web-browser zen-browser.desktop"

  : >"$TEST_ROOT/browser-default-commands.log"
  run configure_selected_browser_default
  [ "$status" -eq 0 ]
  assert_contains "$output" "ZZ already set zen-browser.desktop"
  refute_file_contains "$TEST_ROOT/browser-default-commands.log" "default"

  # Selecting a different preferred browser in ZZ applies it.
  PREFERRED_BROWSER="helium"
  configure_selected_browser_default
  assert_file_contains "$TEST_ROOT/browser-default-commands.log" "xdg-settings set default-web-browser helium.desktop"

  : >"$TEST_ROOT/browser-default-commands.log"
  REAPPLY_DEFAULTS=1
  configure_selected_browser_default
  assert_file_contains "$TEST_ROOT/browser-default-commands.log" "xdg-settings set default-web-browser helium.desktop"

  # Deselecting the browser forgets it, so selecting it again applies it.
  REAPPLY_DEFAULTS=0
  set_category_override browsers ""
  PREFERRED_BROWSER=""
  configure_selected_browser_default
  refute_file_contains "$(applied_defaults_file)" "web-browser"
  set_category_override browsers "helium"
  : >"$TEST_ROOT/browser-default-commands.log"
  configure_selected_browser_default
  assert_file_contains "$TEST_ROOT/browser-default-commands.log" "xdg-settings set default-web-browser helium.desktop"
}

@test "a default browser whose MIME types did not all take is retried by the next run" {
  DRY_RUN=0
  TARGET_USER=test-user
  ensure_state_dirs
  run_cmd_as_user() {
    shift
    [[ "$*" != *"application/xhtml+xml"* ]]
  }

  run set_default_browser zen-browser.desktop
  [ "$status" -eq 0 ]

  [[ ! -e "$(applied_defaults_file)" ]] || refute_file_contains "$(applied_defaults_file)" "web-browser"
}

@test "terminal preference is a single desktop ID so the DMS default apps picker can read and rewrite it" {
  build_test_plan
  DRY_RUN=0
  ensure_state_dirs

  run_without_bats_debug_trap configure_xdg_terminal_defaults

  assert_equal "com.mitchellh.ghostty.desktop" "$(cat "$TARGET_HOME/.config/xdg-terminals.list")"
}

@test "minimal desktop app profile skips full desktop MIME defaults but keeps terminal defaults" {
  DESKTOP_APP_PROFILE=minimal
  build_test_plan

  run configure_default_applications

  [ "$status" -eq 0 ]
  assert_contains "$output" "xdg-terminals.list"
  refute_contains "$output" "xdg-mime default io.github.lgse.Strata.desktop"
  refute_contains "$output" "xdg-mime default org.gnome.Papers.desktop"
  refute_contains "$output" "xdg-mime default org.gnome.Showtime.desktop"
}

@test "selected browser default falls back to MIME when xdg-settings fails" {
  run_cmd_as_user() {
    local user="$1"
    shift
    printf 'user:%s:%s\n' "$user" "$*"
    [[ "$1" == "xdg-settings" ]] && return 1
    return 0
  }
  TARGET_USER=test-user

  run set_default_browser firefox.desktop

  [ "$status" -eq 0 ]
  assert_contains "$output" "user:test-user:xdg-mime default firefox.desktop text/html"
  assert_contains "$output" "user:test-user:xdg-mime default firefox.desktop x-scheme-handler/http"
  assert_contains "$output" "user:test-user:xdg-mime default firefox.desktop x-scheme-handler/https"
  refute_contains "$output" "Could not set default browser"
}

@test "selected browser default is skipped when no browser was selected" {
  set_category_override browsers ""
  PREFERRED_BROWSER=""
  run_cmd_as_user() {
    local user="$1"
    shift
    printf 'user:%s:%s\n' "$user" "$*" >>"$TEST_ROOT/browser-default-commands.log"
  }

  configure_selected_browser_default

  [[ ! -e "$TEST_ROOT/browser-default-commands.log" ]]
}

@test "single selected browser becomes the default browser" {
  set_category_override browsers "firefox"
  PREFERRED_BROWSER=""
  TARGET_USER=test-user
  desktop_file_installed_for_user() { [[ "$1" == "org.mozilla.firefox.desktop" ]]; }
  run_cmd_as_user() {
    local user="$1"
    shift
    printf 'user:%s:%s\n' "$user" "$*" >>"$TEST_ROOT/browser-default-commands.log"
  }

  configure_selected_browser_default

  assert_file_contains "$TEST_ROOT/browser-default-commands.log" "user:test-user:xdg-mime default org.mozilla.firefox.desktop text/html"
  assert_file_contains "$TEST_ROOT/browser-default-commands.log" "user:test-user:xdg-settings set default-web-browser org.mozilla.firefox.desktop"
}

@test "preferred browser controls default when multiple browsers are selected" {
  set_category_override browsers "firefox,brave"
  PREFERRED_BROWSER="brave"
  TARGET_USER=test-user
  desktop_file_installed_for_user() { [[ "$1" == "brave-browser.desktop" ]]; }
  run_cmd_as_user() {
    local user="$1"
    shift
    printf 'user:%s:%s\n' "$user" "$*" >>"$TEST_ROOT/browser-default-commands.log"
  }

  configure_selected_browser_default

  assert_file_contains "$TEST_ROOT/browser-default-commands.log" "user:test-user:xdg-mime default brave-browser.desktop text/html"
  refute_file_contains "$TEST_ROOT/browser-default-commands.log" "firefox.desktop"
}

@test "zen browser default names the desktop file the zen-browser package ships" {
  set_category_override browsers "zen"
  PREFERRED_BROWSER=""
  TARGET_USER=test-user
  desktop_file_installed_for_user() { [[ "$1" == "zen-browser.desktop" ]]; }
  run_cmd_as_user() {
    local user="$1"
    shift
    printf 'user:%s:%s\n' "$user" "$*" >>"$TEST_ROOT/browser-default-commands.log"
  }

  configure_selected_browser_default

  assert_file_contains "$TEST_ROOT/browser-default-commands.log" "user:test-user:xdg-mime default zen-browser.desktop x-scheme-handler/https"
  assert_file_contains "$TEST_ROOT/browser-default-commands.log" "user:test-user:xdg-settings set default-web-browser zen-browser.desktop"
}

@test "browser defaults are preserved when the selected browser is not installed" {
  set_category_override browsers "firefox"
  PREFERRED_BROWSER=""
  UPDATE_MODE=0
  DRY_RUN=0
  TARGET_USER=test-user
  TARGET_HOME="$TEST_ROOT/browser-home"
  mkdir -p "$TARGET_HOME"
  # The host running the suite may have Firefox installed system-wide.
  desktop_file_installed_for_user() { return 1; }
  run_cmd_as_user() {
    local user="$1"
    shift
    printf 'user:%s:%s\n' "$user" "$*" >>"$TEST_ROOT/browser-default-commands.log"
  }

  run configure_selected_browser_default

  [ "$status" -eq 0 ]
  assert_contains "$output" "selected browser is not installed: org.mozilla.firefox.desktop"
  [[ ! -e "$TEST_ROOT/browser-default-commands.log" ]]
}

@test "Starship seed includes fallback ZZ palette" {
  build_test_plan
  TARGET_USER="test-user"
  TARGET_HOME="$TEST_ROOT/starship-home"
  mkdir -p "$TARGET_HOME"
  DRY_RUN=0
  run_cmd_as_user() {
    local user="$1"
    shift
    HOME="$TARGET_HOME" USER="$user" LOGNAME="$user" "$@"
  }

  install_starship_config

  assert_file_contains "$TARGET_HOME/.config/starship.toml" 'palette = "zz"'
  assert_file_contains "$TARGET_HOME/.config/starship.toml" '# >>> ZZ STARSHIP PALETTE >>>'
  assert_file_contains "$TARGET_HOME/.config/starship.toml" '[palettes.zz]'
  assert_file_contains "$TARGET_HOME/.config/starship.toml" 'surface0 = "#313244"'
  assert_file_contains "$TARGET_HOME/.config/starship.toml" '# <<< ZZ STARSHIP PALETTE <<<'
}

@test "Starship rerun repairs existing ZZ palette reference" {
  build_test_plan
  TARGET_USER="test-user"
  TARGET_HOME="$TEST_ROOT/starship-existing-home"
  mkdir -p "$TARGET_HOME/.config"
  printf 'palette = "zz"\nformat = "$character"\n' >"$TARGET_HOME/.config/starship.toml"
  DRY_RUN=0
  run_cmd_as_user() {
    local user="$1"
    shift
    HOME="$TARGET_HOME" USER="$user" LOGNAME="$user" "$@"
  }

  install_starship_config

  assert_file_contains "$TARGET_HOME/.config/starship.toml" 'format = "$character"'
  assert_file_contains "$TARGET_HOME/.config/starship.toml" '# >>> ZZ STARSHIP PALETTE >>>'
  assert_file_contains "$TARGET_HOME/.config/starship.toml" '[palettes.zz]'
}

@test "Ghostty theme seed provides a valid fallback theme when absent" {
  build_test_plan
  TARGET_USER="test-user"
  TARGET_HOME="$TEST_ROOT/ghostty-theme-home"
  mkdir -p "$TARGET_HOME"
  DRY_RUN=0
  run_cmd_as_user() {
    local user="$1"
    shift
    HOME="$TARGET_HOME" USER="$user" LOGNAME="$user" "$@"
  }

  install_ghostty_theme_seed_if_missing

  assert_file_contains "$TARGET_HOME/.config/ghostty/themes/dankcolors" 'palette = 0=#11111b'
  assert_file_contains "$TARGET_HOME/.config/ghostty/themes/dankcolors" 'background = #1e1e2e'
  assert_file_contains "$TARGET_HOME/.config/ghostty/themes/dankcolors" 'selection-foreground = #cdd6f4'
}

@test "Ghostty theme seed preserves an existing user theme" {
  build_test_plan
  TARGET_USER="test-user"
  TARGET_HOME="$TEST_ROOT/ghostty-existing-theme-home"
  mkdir -p "$TARGET_HOME/.config/ghostty/themes"
  printf 'background = #000000\n' >"$TARGET_HOME/.config/ghostty/themes/dankcolors"
  DRY_RUN=0
  run_cmd_as_user() {
    local user="$1"
    shift
    HOME="$TARGET_HOME" USER="$user" LOGNAME="$user" "$@"
  }

  install_ghostty_theme_seed_if_missing

  assert_file_contains "$TARGET_HOME/.config/ghostty/themes/dankcolors" 'background = #000000'
  refute_file_contains "$TARGET_HOME/.config/ghostty/themes/dankcolors" 'palette = 0=#11111b'
}

@test "Niri keybinds seed lands in the only fragment the DMS UI reads" {
  build_test_plan
  TARGET_USER="test-user"
  TARGET_HOME="$TEST_ROOT/niri-binds-home"
  mkdir -p "$TARGET_HOME"
  DRY_RUN=0
  run_cmd_as_user() {
    local user="$1"
    shift
    HOME="$TARGET_HOME" USER="$user" LOGNAME="$user" "$@"
  }

  install_niri_dms_binds_seed_if_missing

  local binds="$TARGET_HOME/.config/niri/dms/binds.kdl"
  assert_file_contains "$binds" 'dms ipc call spotlight toggle'
  assert_file_contains "$binds" 'spawn "ghostty" "+new-window"'
  assert_file_contains "$binds" 'spawn "strata"'
  # Attributes DMS round-trips through its Settings UI.
  assert_file_contains "$binds" 'allow-when-locked=true'
  assert_file_contains "$binds" 'cooldown-ms=150'
  assert_file_contains "$binds" 'allow-inhibiting=false'
}

@test "Niri keybinds seed preserves binds the user changed in the DMS UI" {
  build_test_plan
  TARGET_USER="test-user"
  TARGET_HOME="$TEST_ROOT/niri-binds-existing-home"
  mkdir -p "$TARGET_HOME/.config/niri/dms"
  printf 'binds {\n    Mod+Return { spawn "kitty"; }\n}\n' \
    >"$TARGET_HOME/.config/niri/dms/binds.kdl"
  DRY_RUN=0
  run_cmd_as_user() {
    local user="$1"
    shift
    HOME="$TARGET_HOME" USER="$user" LOGNAME="$user" "$@"
  }

  install_niri_dms_binds_seed_if_missing

  assert_file_contains "$TARGET_HOME/.config/niri/dms/binds.kdl" 'spawn "kitty"'
  refute_file_contains "$TARGET_HOME/.config/niri/dms/binds.kdl" 'dms ipc call spotlight toggle'
}

@test "Niri window rules seed lands in the fragment the DMS UI edits" {
  build_test_plan
  TARGET_USER="test-user"
  TARGET_HOME="$TEST_ROOT/niri-windowrules-home"
  mkdir -p "$TARGET_HOME"
  DRY_RUN=0
  run_cmd_as_user() {
    local user="$1"
    shift
    HOME="$TARGET_HOME" USER="$user" LOGNAME="$user" "$@"
  }

  install_niri_dms_windowrules_seed_if_missing

  local rules="$TARGET_HOME/.config/niri/dms/windowrules.kdl"
  # DMS's own floating toggle adds and removes this exact id; seeding it
  # keeps Settings -> Floating Windows in sync from the first login.
  assert_file_contains "$rules" '// @id=dms-floating-windows @name=DMS Floating Windows'
  assert_file_contains "$rules" 'match app-id="^dev\\.duxlabs\\.shell$"'
  assert_file_contains "$rules" '// @id=zz-screenshot-editor-floating @name='
  assert_file_contains "$rules" 'match app-id="^(com\\.gabm\\.satty|satty)$"'
  assert_file_contains "$rules" 'match app-id="^(com\\.mitchellh\\.ghostty|ghostty)$"'
  assert_file_contains "$rules" 'exclude title="^[Ss]team$"'
  assert_file_contains "$rules" 'default-floating-position x=10 y=10 relative-to="bottom-right"'
  # DMS rewrites the file from parsed rules, so every rule needs the id line
  # it round-trips; a rule without one gets a positional id and loses its name.
  assert_equal "$(grep -c '^window-rule {' "$rules")" "$(grep -c '^// @id=' "$rules")"
}

@test "Niri window rules seed preserves rules the user changed in the DMS UI" {
  build_test_plan
  TARGET_USER="test-user"
  TARGET_HOME="$TEST_ROOT/niri-windowrules-existing-home"
  mkdir -p "$TARGET_HOME/.config/niri/dms"
  printf '// @id=mine @name=Mine\nwindow-rule {\n    match app-id="kitty"\n    open-floating true\n}\n' \
    >"$TARGET_HOME/.config/niri/dms/windowrules.kdl"
  DRY_RUN=0
  run_cmd_as_user() {
    local user="$1"
    shift
    HOME="$TARGET_HOME" USER="$user" LOGNAME="$user" "$@"
  }

  install_niri_dms_windowrules_seed_if_missing

  assert_file_contains "$TARGET_HOME/.config/niri/dms/windowrules.kdl" 'match app-id="kitty"'
  refute_file_contains "$TARGET_HOME/.config/niri/dms/windowrules.kdl" 'satty'
}

@test "product Niri tree ships no window rules so the DMS UI is the single window-rule surface" {
  # The DMS rules parser follows include lines literally and never expands the
  # "~/.zz/..." include of the product defaults, so a window-rule in the product
  # tree is applied by niri but invisible to Settings -> Window Rules. Layer
  # rules stay here: DMS has no UI for them.
  if grep -rl 'window-rule {' "$ROOT_DIR/dotfiles/niri" >"$TEST_ROOT/product-window-rules.txt" 2>&1; then
    printf 'window-rule blocks found in the product Niri tree:\n' >&2
    cat "$TEST_ROOT/product-window-rules.txt" >&2
    return 1
  fi
  assert_file_contains "$ROOT_DIR/dotfiles/niri/.config/niri/cfg/rules.kdl" 'layer-rule {'
  assert_file_contains "$ROOT_DIR/templates/niri/dms-windowrules.kdl" 'window-rule {'
}

@test "product Niri tree ships no binds so the DMS UI is the single keybind surface" {
  # DMS parses only ~/.config/niri/dms/binds.kdl. A binds block anywhere in the
  # product tree would be invisible to Settings -> Keyboard Shortcuts and would collide
  # with the seeded fragment, so this placement is a contract, not a detail.
  if grep -rl 'binds {' "$ROOT_DIR/dotfiles/niri" >"$TEST_ROOT/product-binds.txt" 2>&1; then
    printf 'binds blocks found in the product Niri tree:\n' >&2
    cat "$TEST_ROOT/product-binds.txt" >&2
    return 1
  fi
  assert_file_contains "$ROOT_DIR/templates/niri/dms-binds.kdl" 'binds {'
  # Every screenshot bind pipes the DMS capture into the annotation editor.
  assert_file_contains "$ROOT_DIR/templates/niri/dms-binds.kdl" \
    'Print hotkey-overlay-title="Screenshot: Full Screen + Annotate" { spawn-sh "dms screenshot full --stdout | zz-screenshot-annotate"; }'
  assert_file_contains "$ROOT_DIR/templates/niri/dms-binds.kdl" \
    'Ctrl+Print hotkey-overlay-title="Screenshot: Region + Annotate" { spawn-sh "dms screenshot --stdout | zz-screenshot-annotate"; }'
  assert_file_contains "$ROOT_DIR/templates/niri/dms-binds.kdl" \
    'Alt+Print hotkey-overlay-title="Screenshot: Window + Annotate" { spawn-sh "dms screenshot window --stdout | zz-screenshot-annotate"; }'
  assert_file_contains "$ROOT_DIR/templates/niri/dms-binds.kdl" \
    'Mod+Shift+S hotkey-overlay-title="Screenshot: Region + Annotate" { spawn-sh "dms screenshot --stdout | zz-screenshot-annotate"; }'
  refute_file_contains "$ROOT_DIR/templates/niri/dms-binds.kdl" \
    'dms ipc call niri screenshot'
  refute_file_contains "$ROOT_DIR/dotfiles/niri/.config/niri/defaults.kdl" 'keybinds.kdl'
}

@test "Niri entrypoint includes every DMS fragment in the form DMS detects" {
  local config="$ROOT_DIR/dotfiles/niri/.config/niri/config.kdl"
  # KeybindsService matches the literal pattern include.*"dms/binds.kdl", so a
  # "./dms/..." path fails detection and makes DMS rewrite the user entrypoint.
  assert_file_contains "$config" 'include optional=true "dms/binds.kdl"'
  refute_file_contains "$config" '"./dms/'
  local fragment
  for fragment in layout alttab animations binds cursor input outputs windowrules wpblur; do
    assert_file_contains "$config" "include optional=true \"dms/${fragment}.kdl\""
  done
  assert_file_contains "$config" 'include "dms/colors.kdl"'
  # An animation style picked in DMS Settings has to beat the product
  # animations in cfg/animation.kdl, which load through defaults.kdl.
  [ "$(grep -n 'defaults.kdl"' "$config" | cut -d: -f1)" -lt \
    "$(grep -n '"dms/animations.kdl"' "$config" | cut -d: -f1)" ]

  # DMS owns device input settings. Product-only behavior stays in the
  # earlier cfg/input.kdl layer, where it cannot prevent a DMS toggle from
  # disabling tap, natural scrolling, or Num Lock by omitting the directive.
  local product_input="$ROOT_DIR/dotfiles/niri/.config/niri/cfg/input.kdl"
  assert_file_contains "$product_input" 'workspace-auto-back-and-forth'
  refute_file_contains "$product_input" 'touchpad {'
  refute_file_contains "$product_input" 'numlock'
}

@test "DMS shell directory is resolved from structured doctor output" {
  setup_fake_bin
  local payload_dir="$TEST_ROOT/dms-runtime/embedded-revision"
  mkdir -p "$payload_dir"
  printf '// shell\n' >"$payload_dir/shell.qml"
  export DMS_TEST_SHELL_DIR="$payload_dir"
  write_fake_command dms <<'EOF'
#!/usr/bin/env bash
[[ "$*" == "doctor --json" ]] || exit 1
jq -n --arg path "$DMS_TEST_SHELL_DIR" '{
  summary: {},
  results: [{
    category: "Installation",
    name: "DMS Configuration",
    status: "ok",
    details: $path
  }]
}'
EOF
  PATH="$FAKE_BIN:$PATH"

  run dms_shell_dir
  [ "$status" -eq 0 ]
  assert_equal "$payload_dir" "$output"
}

@test "DMS state seeds select the managed theme and wallpaper before first login" {
  build_test_plan
  TARGET_USER="test-user"
  TARGET_HOME="$TEST_ROOT/dms-seed-home"
  mkdir -p "$TARGET_HOME"
  DRY_RUN=0
  run_cmd_as_user() {
    local user="$1"
    shift
    HOME="$TARGET_HOME" USER="$user" LOGNAME="$user" "$@"
  }

  install_dms_state_seeds_if_missing
  # Repeated runs must not disturb the seeded state.
  install_dms_state_seeds_if_missing

  local settings="$TARGET_HOME/.config/dms/settings.json"
  local session="$TARGET_HOME/.local/state/dms/session.json"
  assert_equal "registry" "$(jq -r '.currentThemeCategory' "$settings")"
  assert_equal "custom" "$(jq -r '.currentThemeName' "$settings")"
  assert_equal "$TARGET_HOME/.config/dms/themes/catppuccin/theme.json" \
    "$(jq -r '.customThemeFile' "$settings")"
  assert_equal "mocha" "$(jq -r '.registryThemeVariants.catppuccin.dark.flavor' "$settings")"
  assert_equal "blue" "$(jq -r '.registryThemeVariants.catppuccin.dark.accent' "$settings")"
  assert_equal "latte" "$(jq -r '.registryThemeVariants.catppuccin.light.flavor' "$settings")"
  assert_equal "JetBrainsMono Nerd Font" "$(jq -r '.monoFontFamily' "$settings")"
  assert_equal "Adwaita Sans" "$(jq -r '.fontFamily' "$settings")"
  # Left unset: DMS defaults to "System Default" and keeps out of the Qt config.
  assert_equal "null" "$(jq -r '.iconThemeDark' "$settings")"
  assert_equal "null" "$(jq -r '.iconThemeLight' "$settings")"
  # Appearance defaults the managed desktop pins on top of the DMS defaults.
  assert_equal "scale" "$(jq -r '.radiusMode' "$settings")"
  assert_equal "0" "$(jq -r '.fixedRadius' "$settings")"
  assert_equal "sth" "$(jq -r '.widgetBackgroundColor' "$settings")"
  assert_equal "false" "$(jq -r 'has("showDock")' "$settings")"
  # DMS 2.2 turns a new dock on; the managed desktop keeps it off.
  assert_equal "false" "$(jq -r '.dockConfigs[0].enabled' "$settings")"
  # CPU and memory sit on the bar as sysmon widgets, the 2.2 form: the seed
  # carries no configVersion, so DMS would not convert the older ids.
  assert_equal '["cpu","memory"]' "$(jq -c '[.barConfigs[0].rightWidgets[] | objects | select(.id == "sysmon").metrics[0].device]' "$settings")"
  # Bar widget options live on the widget's entry in the bar.
  assert_equal "true" "$(jq -r '.barConfigs[0].leftWidgets[] | objects | select(.id == "workspaceSwitcher").showWorkspaceIndex' "$settings")"
  assert_equal "cards" "$(jq -r '.barConfigs[0].leftWidgets[] | objects | select(.id == "workspaceSwitcher").workspaceIndicatorStyle' "$settings")"
  assert_equal "custom" "$(jq -r '.barConfigs[0].leftWidgets[] | objects | select(.id == "launcherButton").launcherLogoMode' "$settings")"
  assert_equal "false" "$(jq -r '.barElevationEnabled' "$settings")"
  assert_equal "true" "$(jq -r '.barConfigs[0].squareCorners' "$settings")"
  assert_equal "1.2" "$(jq -r '.barConfigs[0].fontScale' "$settings")"
  # Gaps remain a product default in cfg/layout.kdl: -2 is the only value that
  # makes DMS defer its gaps line. Border width inherits DMS's default -1,
  # which makes its generated fragment use the upstream fallback of 2.
  assert_equal "-2" "$(jq -r '.niriLayoutGapsOverride' "$settings")"
  assert_equal "false" "$(jq -r 'has("niriLayoutBorderSize")' "$settings")"
  # Preserve ZZ's Num Lock default through the DMS-owned input fragment.
  assert_equal "true" "$(jq -r '.keyboardNumlock' "$settings")"
  assert_equal "1" "$(jq -r '.focusFollowsMouse' "$settings")"
  # Notifications pop up on the focused monitor.
  assert_equal "true" "$(jq -r '.notificationFocusedMonitor' "$settings")"
  assert_equal "$TARGET_HOME/.local/share/backgrounds/Alpenglow.jpg" \
    "$(jq -r '.wallpaperPath' "$session")"
  assert_equal "false" "$(jq -r 'has("isLightMode")' "$session")"
  assert_equal "false" "$(jq -r 'has("pinnedApps")' "$session")"
  # The colors placeholder keeps the greeter cache symlink from dangling.
  assert_equal "{}" "$(jq -c '.' "$TARGET_HOME/.cache/dms/dms-colors.json")"
}

@test "DMS state seeds preserve existing user state" {
  build_test_plan
  TARGET_USER="test-user"
  TARGET_HOME="$TEST_ROOT/dms-seed-existing-home"
  mkdir -p "$TARGET_HOME/.config/dms" "$TARGET_HOME/.local/state/dms"
  printf '{"currentThemeName":"user-picked"}\n' >"$TARGET_HOME/.config/dms/settings.json"
  printf '{"wallpaperPath":"/tmp/user-picked.jpg"}\n' >"$TARGET_HOME/.local/state/dms/session.json"
  DRY_RUN=0
  run_cmd_as_user() {
    local user="$1"
    shift
    HOME="$TARGET_HOME" USER="$user" LOGNAME="$user" "$@"
  }

  install_dms_state_seeds_if_missing

  assert_equal "user-picked" "$(jq -r '.currentThemeName' "$TARGET_HOME/.config/dms/settings.json")"
  assert_equal "/tmp/user-picked.jpg" "$(jq -r '.wallpaperPath' "$TARGET_HOME/.local/state/dms/session.json")"
}

@test "DMS state seeds are skipped with --skip-user-config" {
  build_test_plan
  TARGET_USER="test-user"
  TARGET_HOME="$TEST_ROOT/dms-seed-skip-home"
  mkdir -p "$TARGET_HOME"
  DRY_RUN=0
  SKIP_USER_CONFIG=1
  run_cmd_as_user() {
    local user="$1"
    shift
    HOME="$TARGET_HOME" USER="$user" LOGNAME="$user" "$@"
  }

  install_dms_state_seeds_if_missing

  [ ! -e "$TARGET_HOME/.config/dms/settings.json" ]
  [ ! -e "$TARGET_HOME/.local/state/dms/session.json" ]
}

@test "qt6ct config uses the DMS KColorScheme" {
  build_test_plan
  TARGET_USER="test-user"
  TARGET_HOME="$TEST_ROOT/qtct-home"
  mkdir -p "$TARGET_HOME"
  DRY_RUN=0
  run_cmd_as_user() {
    local user="$1"
    shift
    HOME="$TARGET_HOME" USER="$user" LOGNAME="$user" "$@"
  }

  install_qt6ct_config

  assert_file_contains "$TARGET_HOME/.config/qt6ct/qt6ct.conf" "color_scheme_path=$TARGET_HOME/.local/share/color-schemes/DankMatugen.colors"
  assert_file_contains "$TARGET_HOME/.config/qt6ct/qt6ct.conf" "icon_theme=breeze-dark"
}

@test "bundled wallpapers are seeded without replacing user files" {
  TARGET_HOME="$TEST_ROOT/wallpaper-home"
  DRY_RUN=0
  mkdir -p "$TARGET_HOME/.local/share/backgrounds"
  printf 'user-selected image\n' >"$TARGET_HOME/.local/share/backgrounds/SilentPeaks.jpg"

  install_bundled_wallpapers

  assert_equal "user-selected image" "$(cat "$TARGET_HOME/.local/share/backgrounds/SilentPeaks.jpg")"
  [[ "$(find "$TARGET_HOME/.local/share/backgrounds" -maxdepth 1 -type f -name '*.jpg' | wc -l)" -eq 16 ]]
  cmp -s "$ROOT_DIR/assets/wallpapers/PROVENANCE.md" "$TARGET_HOME/.local/share/backgrounds/PROVENANCE.md"

  local wallpaper_name
  while IFS= read -r wallpaper_name; do
    [[ "$wallpaper_name" == "SilentPeaks.jpg" ]] && continue
    cmp -s "$ROOT_DIR/assets/wallpapers/$wallpaper_name" "$TARGET_HOME/.local/share/backgrounds/$wallpaper_name"
  done < <(find "$ROOT_DIR/assets/wallpapers" -maxdepth 1 -type f -name '*.jpg' -printf '%f\n' | sort)

  install_bundled_wallpapers
  [[ "$(find "$TARGET_HOME/.local/share/backgrounds" -maxdepth 1 -type f -name '*.jpg' | wc -l)" -eq 16 ]]
}

@test "first-run retries the desktop interface at next login when a setting is not saved" {
  TARGET_USER="test-user"
  TARGET_HOME="$TEST_ROOT/interface-home"
  mkdir -p "$TARGET_HOME"
  DRY_RUN=0
  setup_fake_bin
  make_fake_gsettings
  PATH="$FAKE_BIN:$PATH"
  resolved_desktop_app_profile() { printf 'full\n'; }
  run_cmd_as_user() {
    shift
    case "$1" in
      gsettings) "$@" ;;
    esac
  }
  : >"$FAKE_BIN/.gsettings-write-fails"

  run run_first_run_action_once_for_input desktop-interface input first_run_apply_desktop_interface

  [ "$status" -ne 0 ]
  assert_contains "$output" "retrying at next login"
  [[ ! -e "$(first_run_action_marker desktop-interface)" ]]

  rm "$FAKE_BIN/.gsettings-write-fails"
  run_without_bats_debug_trap run_first_run_action_once_for_input \
    desktop-interface input first_run_apply_desktop_interface
  [[ -f "$(first_run_action_marker desktop-interface)" ]]
  assert_equal "'prefer-dark'" "$(gsettings get org.gnome.desktop.interface color-scheme)"

  : >"$COMMAND_LOG"
  run_without_bats_debug_trap run_first_run_action_once_for_input \
    desktop-interface input first_run_apply_desktop_interface
  [ ! -s "$COMMAND_LOG" ]
}

@test "first-run creates marker, removes autostart hook, and stays idempotent" {
  build_test_plan
  TARGET_USER="test-user"
  TARGET_HOME="$TEST_ROOT/first-run-home"
  mkdir -p "$TARGET_HOME"
  DRY_RUN=0
  stub_dms_shell_payload
  setup_fake_bin
  make_fake_gsettings
  write_fake_command dms-greeter <<'EOF'
#!/usr/bin/env bash
[[ "${1:-}" == "--help" ]] && printf 'Commands:\n  sync    Sync greeter profile data\n'
exit 0
EOF
  PATH="$FAKE_BIN:$PATH"
  run_cmd_as_user() {
    local user="$1"
    shift
    printf 'user:%s:%s\n' "$user" "$*" >>"$TEST_ROOT/first-run-commands.log"
    if [[ "$*" == "dms ipc call wallpaper get" ]]; then
      stub_dms_theme_artifacts
      return 0
    fi
    if [[ "$*" == "dms-greeter sync --profile" ]]; then
      return 0
    fi
    case "$1" in
      mkdir|rm|sh|install|cp|gsettings)
        "$@"
        ;;
      *)
        return 0
        ;;
    esac
  }

  register_first_run_hook
  assert_file_contains "$TARGET_HOME/.config/autostart/zz-first-run.desktop" \
    "Exec=$TARGET_HOME/.local/bin/zz first-run --use-saved"

  run_without_bats_debug_trap module_85_first_run
  [[ -f "$(first_run_marker)" ]]
  [[ ! -e "$TARGET_HOME/.config/autostart/zz-first-run.desktop" ]]
  [[ -f "$(first_run_action_marker session-services)" ]]
  [[ -f "$(first_run_action_marker user-directories)" ]]
  [[ -f "$(first_run_action_marker desktop-interface)" ]]
  [[ -f "$(first_run_action_marker desktop-defaults)" ]]
  [[ -f "$(first_run_action_marker dms-theme)" ]]
  [[ -f "$(first_run_action_marker dms-greeter-profile)" ]]
  [[ -f "$(first_run_action_marker agent-invitation)" ]]
  assert_file_contains "$TEST_ROOT/first-run-commands.log" "user:test-user:$ROOT_DIR/bin/zz agent invite"
  assert_file_contains "$TEST_ROOT/first-run-commands.log" "systemctl --user daemon-reload"
  assert_file_contains "$TEST_ROOT/first-run-commands.log" "systemctl --user enable --now app-com.mitchellh.ghostty.service"
  assert_file_contains "$TEST_ROOT/first-run-commands.log" "systemctl --user add-wants niri.service dms.service"
  assert_file_contains "$TEST_ROOT/first-run-commands.log" "systemctl --user start dms.service"
  refute_file_contains "$TEST_ROOT/first-run-commands.log" "systemctl --user enable --now dms.service"
  assert_file_contains "$TEST_ROOT/first-run-commands.log" \
    "gsettings set org.gnome.desktop.interface cursor-theme $(desktop_cursor_theme_name)"
  assert_file_contains "$TEST_ROOT/first-run-commands.log" \
    "$ROOT_DIR/dotfiles/dms/.local/bin/zz-sync-icon-theme"
  assert_file_contains "$TEST_ROOT/first-run-commands.log" "gsettings set org.gnome.desktop.interface cursor-size 24"
  assert_file_contains "$TEST_ROOT/first-run-commands.log" "dms ipc call wallpaper get"
  assert_file_contains "$TEST_ROOT/first-run-commands.log" "dms-greeter sync --profile"

  : >"$TEST_ROOT/first-run-commands.log"
  run_without_bats_debug_trap module_85_first_run
  [[ ! -s "$TEST_ROOT/first-run-commands.log" ]]
}

@test "first-run hook restores saved selection inputs in a fresh process" {
  build_test_plan "browser=firefox,brave"
  PREFERRED_BROWSER=brave
  DRY_RUN=0
  save_selections
  register_first_run_hook

  run bash -c '
    set -Eeuo pipefail
    root_dir="$1"
    source "$root_dir/lib/common.sh"
    source "$root_dir/lib/cli.sh"
    parse_cli first-run --use-saved
    [[ "$USE_SAVED_SELECTIONS" -eq 1 ]]
    load_saved_selections
    printf "preferred=%s\n" "$PREFERRED_BROWSER"
    effective_choice_ids browsers
  ' _ "$ROOT_DIR"

  [ "$status" -eq 0 ]
  assert_contains "$output" "preferred=brave"
  assert_contains "$output" "firefox"
  assert_contains "$output" "brave"
}

@test "first-run waits for the DMS shell before checking generated theme artifacts" {
  build_test_plan
  TARGET_USER="theme-user"
  TARGET_HOME="$TEST_ROOT/dms-theme-home"
  mkdir -p "$TARGET_HOME"
  DRY_RUN=0
  command_log="$TEST_ROOT/dms-theme-commands.log"
  readiness_attempts=0
  sleep() { :; }

  run_cmd_as_user() {
    local user="$1"
    shift
    printf '%s:%s\n' "$user" "$*" >>"$command_log"
    if [[ "$*" == "dms ipc call wallpaper get" ]]; then
      readiness_attempts=$((readiness_attempts + 1))
      if [[ "$readiness_attempts" -ge 3 ]]; then
        stub_dms_theme_artifacts
        return 0
      fi
      return 1
    fi
    return 0
  }

  apply_dms_theme

  assert_equal "3" "$readiness_attempts"
  [ -s "$TARGET_HOME/.config/ghostty/themes/dankcolors" ]
  [ -s "$TARGET_HOME/.local/share/color-schemes/DankMatugen.colors" ]
  assert_file_line "$command_log" "theme-user:dms ipc call wallpaper get"
}

@test "first-run theme checkpoint retries at next login when artifacts never appear" {
  build_test_plan
  TARGET_USER="theme-user"
  TARGET_HOME="$TEST_ROOT/dms-theme-timeout-home"
  mkdir -p "$TARGET_HOME"
  DRY_RUN=0
  sleep() { :; }

  run_cmd_as_user() {
    local user="$1"
    shift
    # The shell answers IPC but never generates the theme artifacts.
    [[ "$*" == "dms ipc call wallpaper get" ]]
  }

  local output status
  capture_without_bats_debug_trap output status apply_dms_theme

  [ "$status" -ne 0 ]
  assert_contains "$output" "DMS did not finish generating theme files"
  # The failed login is counted so a persistent failure can stop retrying.
  assert_equal "1" "$(first_run_action_attempt_count dms-theme)"
}

@test "first-run theme wait does not accept the seeded Ghostty fallback as generated" {
  build_test_plan
  TARGET_USER="theme-user"
  TARGET_HOME="$TEST_ROOT/dms-theme-seeded-home"
  mkdir -p "$TARGET_HOME/.config/ghostty/themes" "$TARGET_HOME/.local/share/color-schemes"
  # The pre-first-run seed occupies the exact path DMS later overwrites;
  # bare existence must not satisfy the generation gate.
  cp "$ROOT_DIR/templates/ghostty/dankcolors" "$TARGET_HOME/.config/ghostty/themes/dankcolors"
  printf '[General]\nColorScheme=DankMatugen\n' >"$TARGET_HOME/.local/share/color-schemes/DankMatugen.colors"
  DRY_RUN=0
  sleep() { :; }

  run_cmd_as_user() {
    local user="$1"
    shift
    [[ "$*" == "dms ipc call wallpaper get" ]]
  }

  local output status
  capture_without_bats_debug_trap output status apply_dms_theme

  [ "$status" -ne 0 ]
  assert_contains "$output" "DMS did not finish generating theme files"

  # Once the artifact content diverges from the seed, the wait completes.
  printf 'palette = 0=#11111b\n' >"$TARGET_HOME/.config/ghostty/themes/dankcolors"
  capture_without_bats_debug_trap output status apply_dms_theme
  [ "$status" -eq 0 ]
  assert_equal "0" "$(first_run_action_attempt_count dms-theme)"
}

@test "first-run theme wait gives up after repeated failed logins" {
  build_test_plan
  TARGET_USER="theme-user"
  TARGET_HOME="$TEST_ROOT/dms-theme-give-up-home"
  mkdir -p "$TARGET_HOME"
  DRY_RUN=0
  command_log="$TEST_ROOT/dms-theme-give-up-commands.log"
  first_run_record_action_attempt dms-theme
  first_run_record_action_attempt dms-theme
  first_run_record_action_attempt dms-theme

  run_cmd_as_user() {
    local user="$1"
    shift
    printf '%s:%s\n' "$user" "$*" >>"$command_log"
    return 1
  }

  local output status
  capture_without_bats_debug_trap output status apply_dms_theme

  # After the retry budget the login stops paying the wait and the
  # checkpoint completes; the doctor checks surface the missing artifacts.
  [ "$status" -eq 0 ]
  assert_contains "$output" "did not complete after 3 logins"
  [[ ! -e "$command_log" ]]
}

@test "first-run applies the GTK color baseline through the shell's own applier" {
  build_test_plan
  TARGET_USER="theme-user"
  TARGET_HOME="$TEST_ROOT/dms-gtk-home"
  DRY_RUN=0
  command_log="$TEST_ROOT/dms-gtk-commands.log"

  local payload_dir="$TEST_ROOT/dms-shell-payload"
  mkdir -p "$TARGET_HOME/.config/gtk-4.0"
  stub_dms_shell_payload

  run_cmd_as_user() {
    local user="$1"
    shift
    printf '%s:%s\n' "$user" "$*" >>"$command_log"
  }

  # Before the shell generates the GTK colors, the baseline retries.
  local output status
  capture_without_bats_debug_trap output status apply_dms_gtk_baseline
  [ "$status" -ne 0 ]
  assert_contains "$output" "has not generated the GTK colors yet"

  printf '@define-color accent #89b4fa;\n' >"$TARGET_HOME/.config/gtk-4.0/dank-colors.css"
  apply_dms_gtk_baseline

  # `apply` only copies adw-gtk3; `patch` writes the colors into the copy
  # and the gtk-theme flip makes running GTK3 apps reload it.
  assert_file_contains "$command_log" \
    "theme-user:bash $payload_dir/scripts/gtk.sh $TARGET_HOME/.config apply false $payload_dir"
  assert_file_contains "$command_log" \
    "theme-user:bash $payload_dir/scripts/gtk.sh $TARGET_HOME/.config patch false $payload_dir"
  assert_file_contains "$command_log" \
    "theme-user:gsettings set org.gnome.desktop.interface gtk-theme adw-gtk3-dark"
}

@test "first-run GTK color baseline completes without a user adw-gtk3 copy to patch" {
  build_test_plan
  TARGET_USER="theme-user"
  TARGET_HOME="$TEST_ROOT/dms-gtk-nocopy-home"
  DRY_RUN=0
  command_log="$TEST_ROOT/dms-gtk-nocopy-commands.log"

  local payload_dir="$TEST_ROOT/dms-shell-payload"
  mkdir -p "$TARGET_HOME/.config/gtk-4.0"
  stub_dms_shell_payload
  printf '@define-color accent #89b4fa;\n' >"$TARGET_HOME/.config/gtk-4.0/dank-colors.css"

  # Without adw-gtk3 the upstream patch step exits 2 and the global gtk.css
  # import from `apply` already carries the colors.
  run_cmd_as_user() {
    local user="$1"
    shift
    printf '%s:%s\n' "$user" "$*" >>"$command_log"
    [[ "$*" == *" patch "* ]] && return 2
    return 0
  }

  apply_dms_gtk_baseline

  assert_file_contains "$command_log" \
    "theme-user:bash $payload_dir/scripts/gtk.sh $TARGET_HOME/.config patch false $payload_dir"
  refute_file_line "$command_log" \
    "theme-user:gsettings set org.gnome.desktop.interface gtk-theme adw-gtk3-dark"
}

@test "first-run GTK color baseline retries when the GTK3 patch fails" {
  build_test_plan
  TARGET_USER="theme-user"
  TARGET_HOME="$TEST_ROOT/dms-gtk-patchfail-home"
  DRY_RUN=0

  mkdir -p "$TARGET_HOME/.config/gtk-4.0"
  stub_dms_shell_payload
  printf '@define-color accent #89b4fa;\n' >"$TARGET_HOME/.config/gtk-4.0/dank-colors.css"

  run_cmd_as_user() {
    shift
    [[ "$*" == *" patch "* ]] && return 1
    return 0
  }

  local output status
  capture_without_bats_debug_trap output status apply_dms_gtk_baseline
  [ "$status" -ne 0 ]
  assert_contains "$output" "GTK3 color patch failed"
}

@test "first-run greeter profile sync completes when the installed CLI cannot sync" {
  build_test_plan
  TARGET_USER="theme-user"
  DRY_RUN=0
  command_log="$TEST_ROOT/dms-greeter-nosync-commands.log"
  # A broken or independently packaged greeter may still lack sync.
  setup_fake_bin
  write_fake_command dms-greeter <<'EOF'
#!/usr/bin/env bash
[[ "${1:-}" == "--help" ]] && printf 'Usage: dms-greeter --command COMPOSITOR [OPTIONS]\n'
exit 0
EOF
  PATH="$FAKE_BIN:$PATH"

  run_cmd_as_user() {
    local user="$1"
    shift
    printf '%s:%s\n' "$user" "$*" >>"$command_log"
  }

  apply_dms_greeter_profile_sync

  [[ ! -e "$command_log" ]]
}

@test "first-run greeter profile sync is skipped when the greeter action was skipped" {
  build_test_plan
  TARGET_USER="theme-user"
  DRY_RUN=0
  command_log="$TEST_ROOT/dms-greeter-profile-commands.log"
  record_system_skip action dms-greeter "existing display manager: gdm.service"

  run_cmd_as_user() {
    local user="$1"
    shift
    printf '%s:%s\n' "$user" "$*" >>"$command_log"
  }

  apply_dms_greeter_profile_sync

  [[ ! -e "$command_log" ]]
}

@test "managed Zed settings select the DMS theme variants" {
  local settings_file="$ROOT_DIR/dotfiles/zed/.config/zed/settings.json"

  assert_file_contains "$settings_file" '"light": "DankShell Light"'
  assert_file_contains "$settings_file" '"dark": "DankShell Dark"'
}

@test "Flatpak theme access override is applied as user override" {
  build_test_plan
  setup_fake_bin
  TARGET_USER="test-user"
  TARGET_HOME="$TEST_ROOT/flatpak-theme-home"
  DRY_RUN=0
  mkdir -p "$TARGET_HOME"

  write_fake_command flatpak <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
printf '%s\n' "$*" >>"$FLATPAK_COMMAND_LOG"
EOF
  PATH="$FAKE_BIN:$PATH"
  export FLATPAK_COMMAND_LOG="$COMMAND_LOG"

  run_cmd_as_user() {
    local user="$1"
    shift
    printf 'user:%s:%s\n' "$user" "$*" >>"$COMMAND_LOG"
    "$@"
  }

  configure_flatpak_theme_access

  assert_file_contains "$COMMAND_LOG" "user:test-user:flatpak override --user"
  assert_file_contains "$COMMAND_LOG" "--filesystem=xdg-config/gtk-3.0:ro"
  assert_file_contains "$COMMAND_LOG" "--filesystem=xdg-config/gtk-4.0:ro"
  assert_file_contains "$COMMAND_LOG" "--filesystem=xdg-data/themes:ro"
  assert_file_contains "$COMMAND_LOG" "--filesystem=xdg-config/qt6ct:ro"
  assert_file_contains "$COMMAND_LOG" "--filesystem=xdg-config/kdeglobals:ro"
  assert_file_contains "$COMMAND_LOG" "--filesystem=xdg-data/color-schemes:ro"
  assert_file_contains "$COMMAND_LOG" "--env=QT_QPA_PLATFORMTHEME=kde"
}
