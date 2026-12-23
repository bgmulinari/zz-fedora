#!/usr/bin/env bats

load "helpers/common"

setup() {
  setup_test_env
  source_core
  TEMPLATE="$ROOT_DIR/dotfiles/dms/.config/matugen/templates/strata-theme.toml"
  FALLBACK="$ROOT_DIR/templates/strata/dms.toml"
  THEME="$TARGET_HOME/.config/strata/themes/dms.toml"
  SETTINGS="$TARGET_HOME/.config/strata/settings.toml"
  SYNC_HELPER="$ROOT_DIR/dotfiles/dms/.local/bin/zz-sync-strata-theme"
  run_cmd_as_user() {
    shift
    "$@"
  }
}

# Every role gets its own color, so a key wired to the wrong role shows up.
write_dms_palette() {
  local mode="$1" role index=0
  mkdir -p "$TARGET_HOME/.cache/dms"
  {
    printf '{"mode":"%s","colors":{"%s":{' "$mode" "$mode"
    for role in $(grep -o 'colors\.[a-z_]*\.default' "$TEMPLATE" | cut -d. -f2 | sort -u); do
      index=$((index + 1))
      printf '"%s":"#1122%02x",' "$role" "$index"
    done
    printf '"unused":"#000000"}}}\n'
  } >"$TARGET_HOME/.cache/dms/dms-colors.json"
}

theme_keys() {
  grep -o '^[a-z_]* =' "$1"
}

@test "base plans Strata with its COPR, theme action, and managed configuration" {
  source_modules
  build_test_plan
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "strata"
  assert_plan_has "$PLAN_DIR/actions/actions.list" "strata-theme"
  assert_plan_has "$PLAN_DIR/config/components.list" "strata"
  assert_plan_has "$PLAN_DIR/sources/copr.list" "copr:@lgse/strata"
  assert_plan_has "$PLAN_DIR/config/components.list" "strata-file-manager"
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'source\tcopr:@lgse/strata\tbase-strata'
}

@test "Strata serves the portal file chooser with GTK as the fallback" {
  local share="$ROOT_DIR/dotfiles/strata/.local/share"
  local name="org.freedesktop.impl.portal.desktop.strata"
  source_modules
  build_test_plan
  assert_plan_has "$PLAN_DIR/files/managed-files.list" "~/.local/share/xdg-desktop-portal/portals/strata.portal"
  assert_plan_has "$PLAN_DIR/files/managed-files.list" "~/.local/share/dbus-1/services/$name.service"
  assert_file_contains "$ROOT_DIR/dotfiles/portals/.config/xdg-desktop-portal/niri-portals.conf" \
    "org.freedesktop.impl.portal.FileChooser=strata;gtk;"
  assert_file_contains "$share/xdg-desktop-portal/portals/strata.portal" "DBusName=$name"
  assert_file_contains "$share/dbus-1/services/$name.service" "Name=$name"
  assert_file_contains "$share/dbus-1/services/$name.service" "Exec=/usr/bin/strata --portal"
}

@test "Strata theme is wired through the matugen drop-in and its sync helper" {
  assert_file_contains "$ROOT_DIR/config/managed-config.tsv" \
    $'~/.config/matugen/dms/configs/zz-strata-theme.toml\tproduct-link'
  assert_file_contains "$ROOT_DIR/config/managed-config.tsv" \
    $'~/.local/bin/zz-sync-strata-theme\tproduct-link'
  assert_file_contains "$ROOT_DIR/dotfiles/dms/.config/matugen/dms/configs/zz-strata-theme.toml" \
    "output_path = '~/.cache/dms/strata-theme.toml'"
  [[ -x "$SYNC_HELPER" ]]
  /usr/bin/python3 -c '
import sys, tomllib
settings = tomllib.load(open(sys.argv[1], "rb"))
assert settings == {
    "mode": "theme",
    "theme": "dms",
    "transparency_enabled": True,
    "background_transparency": 10,
}, settings
' "$ROOT_DIR/templates/strata/settings.toml"
}

@test "sync helper publishes the render and leaves only the theme behind" {
  mkdir -p "$TEST_ROOT/cache/dms"
  printf 'name = "DMS"\n' >"$TEST_ROOT/cache/dms/strata-theme.toml"

  HOME="$TARGET_HOME" XDG_CACHE_HOME="$TEST_ROOT/cache" XDG_CONFIG_HOME="$TARGET_HOME/.config" "$SYNC_HELPER"

  assert_equal 'name = "DMS"' "$(<"$THEME")"
  assert_equal "dms.toml" "$(ls "$(dirname "$THEME")")"
}

@test "sync helper does not touch an unchanged theme or publish a missing render" {
  run env HOME="$TARGET_HOME" XDG_CACHE_HOME="$TEST_ROOT/cache" XDG_CONFIG_HOME="$TARGET_HOME/.config" "$SYNC_HELPER"
  [ "$status" -eq 0 ]
  [ ! -e "$THEME" ]

  mkdir -p "$TEST_ROOT/cache/dms"
  printf 'name = "DMS"\n' >"$TEST_ROOT/cache/dms/strata-theme.toml"
  HOME="$TARGET_HOME" XDG_CACHE_HOME="$TEST_ROOT/cache" XDG_CONFIG_HOME="$TARGET_HOME/.config" "$SYNC_HELPER"
  touch -d '2000-01-01' "$THEME"
  HOME="$TARGET_HOME" XDG_CACHE_HOME="$TEST_ROOT/cache" XDG_CONFIG_HOME="$TARGET_HOME/.config" "$SYNC_HELPER"
  assert_equal "2000" "$(date -r "$THEME" +%Y)"
}

@test "Strata fallback seed sets exactly the keys the template sets" {
  assert_equal "$(theme_keys "$TEMPLATE")" "$(theme_keys "$FALLBACK")"
  /usr/bin/python3 -c '
import re, sys, tomllib
theme = tomllib.load(open(sys.argv[1], "rb"))
assert theme.pop("name") == "DMS"
assert all(re.fullmatch("#[0-9a-f]{6}", value) for value in theme.values()), theme
' "$FALLBACK"
}

@test "action writes the fallback theme before DMS has rendered" {
  mkdir -p "$TARGET_HOME/.cache/dms"
  printf '{}\n' >"$TARGET_HOME/.cache/dms/dms-colors.json"

  install_strata_theme

  cmp "$FALLBACK" "$THEME"
  cmp "$ROOT_DIR/templates/strata/settings.toml" "$SETTINGS"
  run verify_custom_action strata-theme
  [ "$status" -eq 0 ]
}

@test "action keeps the theme in an existing Strata settings file" {
  mkdir -p "$(dirname "$SETTINGS")"
  printf 'mode = "theme"\ntheme = "nord"\n' >"$SETTINGS"

  install_strata_theme

  [ -f "$THEME" ]
  assert_equal $'mode = "theme"\ntheme = "nord"' "$(<"$SETTINGS")"
}

@test "glass look stays on the window while menus keep the opaque theme" {
  # Translucent theme colors would also reach menus and popovers, which niri
  # does not blur; only the settings seed's surface transparency adds alpha.
  refute_file_contains "$FALLBACK" 'e6"'
  assert_file_contains "$ROOT_DIR/templates/niri/dms-windowrules.kdl" \
    'match app-id="^io\\.github\\.lgse\\.Strata(\\.FileChooser)?$"'
}

@test "action selects nothing when the theme could not be published" {
  run_cmd_as_user() {
    shift
    [[ "$*" == *zz-sync-strata-theme* ]] && return 1
    "$@"
  }

  run install_strata_theme

  [ "$status" -ne 0 ]
  [ ! -e "$SETTINGS" ]
}

@test "action renders the current DMS palette on a desktop that already has one" {
  write_dms_palette light

  install_strata_theme

  /usr/bin/python3 -c '
import json, re, sys, tomllib
template = open(sys.argv[1]).read()
colors = json.load(open(sys.argv[2]))["colors"]["light"]
theme = tomllib.load(open(sys.argv[3], "rb"))
for key, role in re.findall(r"^(\w+) = \"\{\{colors\.(\w+)\.default\.hex\}\}\"$", template, re.M):
    assert theme[key] == colors[role], (key, role, theme[key])
' "$TEMPLATE" "$TARGET_HOME/.cache/dms/dms-colors.json" "$THEME"
  refute_file_contains "$THEME" "{{"
  run verify_custom_action strata-theme
  [ "$status" -eq 0 ]
}

@test "skipping user configuration leaves Strata on its own theme" {
  SKIP_USER_CONFIG=1

  install_strata_theme

  [ ! -e "$THEME" ]
  [ ! -e "$SETTINGS" ]
  run verify_custom_action strata-theme
  [ "$status" -eq 0 ]
}

@test "verification fails while the theme is missing" {
  run verify_custom_action strata-theme
  [ "$status" -ne 0 ]
}
