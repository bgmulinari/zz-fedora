#!/usr/bin/env bash
set -Eeuo pipefail

doctor_check_command() {
  local cmd="$1"
  if command -v "$cmd" >/dev/null 2>&1; then
    printf '[ok] command %s\n' "$cmd"
    return 0
  else
    printf '[warn] missing command %s\n' "$cmd"
    return 1
  fi
}

doctor_check_file() {
  local file="$1"
  if [[ -f "$file" ]]; then
    printf '[ok] file %s\n' "$file"
    return 0
  else
    printf '[warn] missing file %s\n' "$file"
    return 1
  fi
}

doctor_check_dir_has_files() {
  local dir="$1"
  local pattern="$2"
  if [[ -d "$dir" ]] && find "$dir" -maxdepth 1 -type f -name "$pattern" -print -quit | grep -q .; then
    printf '[ok] directory %s has %s\n' "$dir" "$pattern"
  else
    printf '[warn] directory %s missing %s\n' "$dir" "$pattern"
  fi
}

doctor_check_contains() {
  local file="$1"
  local pattern="$2"
  if [[ -f "$file" ]] && grep -F "$pattern" "$file" >/dev/null 2>&1; then
    printf '[ok] %s contains %s\n' "$file" "$pattern"
  else
    printf '[warn] %s missing pattern %s\n' "$file" "$pattern"
  fi
}

doctor_file_contains() {
  local file="$1"
  local pattern="$2"
  [[ -f "$file" ]] && grep -F "$pattern" "$file" >/dev/null 2>&1
}

doctor_check_enabled() {
  local service_name="$1"
  if systemctl is-enabled "$service_name" >/dev/null 2>&1; then
    printf '[ok] service enabled %s\n' "$service_name"
    return 0
  else
    printf '[warn] service not enabled %s\n' "$service_name"
    return 1
  fi
}

doctor_check_user_enabled() {
  local service_name="$1"
  if systemctl --user is-enabled "$service_name" >/dev/null 2>&1 ||
    systemctl --global is-enabled "$service_name" >/dev/null 2>&1; then
    printf '[ok] user service enabled %s\n' "$service_name"
    return 0
  else
    printf '[warn] user service not enabled %s\n' "$service_name"
    return 1
  fi
}

# A failed unit elsewhere on the system (a network mount while offline, a
# one-shot vendor service) says nothing about whether the desktop can start,
# so it is reported but never counted as a fatal readiness failure.
doctor_check_failed_system_units() {
  local failed_units=""
  if ! failed_units="$(systemctl list-units --state=failed --no-legend --no-pager --plain 2>/dev/null)"; then
    printf '[warn] unable to query failed system units\n'
    return 0
  fi

  if [[ -z "${failed_units//[[:space:]]/}" ]]; then
    printf '[ok] no failed system units\n'
    return 0
  fi

  printf '[warn] failed system units detected:\n%s\n' "$failed_units"
}

doctor_warn_command() {
  doctor_check_command "$1" || true
}

doctor_warn_file() {
  doctor_check_file "$1" || true
}

doctor_warn_enabled() {
  doctor_check_enabled "$1" || true
}

doctor_warn_user_enabled() {
  doctor_check_user_enabled "$1" || true
}

# Fedora's generic preset enables sshd, which then accepts password logins
# from the network with the stock configuration. The ISO Kickstart disables
# it, and `zz ssh setup` enables it only after authorizing a key and turning
# password logins off, so an enabled server is fine exactly when its effective
# configuration says so. sshd -T needs root to read the host keys.
doctor_sshd_effective_config() {
  if [[ "$EUID" -eq 0 ]]; then
    sshd -T 2>/dev/null
  else
    sudo sshd -T 2>/dev/null
  fi
}

doctor_check_sshd() {
  local effective_config
  if ! systemctl is-enabled sshd.service >/dev/null 2>&1; then
    printf '[ok] sshd.service not enabled\n'
    return 0
  fi
  if ! effective_config="$(doctor_sshd_effective_config)"; then
    printf '[warn] sshd.service is enabled; could not read its effective configuration to confirm password logins are off. Run zz ssh status from a terminal.\n'
    return 0
  fi
  if grep -qixF "passwordauthentication no" <<<"$effective_config" &&
    grep -qixF "kbdinteractiveauthentication no" <<<"$effective_config"; then
    printf '[ok] sshd.service is enabled with password logins off\n'
  else
    printf '[warn] sshd.service is enabled and accepts password logins from the network. Run zz ssh setup to authorize a key and turn them off, or disable it as root: systemctl disable --now sshd.service\n'
  fi
}

# The docker group is passwordless root for anything running as the user, so
# membership is reported unless the plan asked for it (dev/docker-sudoless).
doctor_check_docker_group() {
  id -nG "$TARGET_USER" 2>/dev/null | tr ' ' '\n' | grep -qx docker || return 0
  if doctor_plan_has_entry "$PLAN_DIR/actions/actions.list" docker-group; then
    printf '[ok] %s is in the docker group (dev/docker-sudoless selected)\n' "$TARGET_USER"
  else
    printf '[warn] %s is in the docker group, which is root-equivalent, without dev/docker-sudoless selected; remove it as root: gpasswd -d %s docker\n' "$TARGET_USER" "$TARGET_USER"
  fi
}

# A brew upgrade run outside `zz update brew` pours a netwatch keg without the
# capture grant, which netwatch reports only as "capture off".
doctor_check_netwatch_capture() {
  doctor_plan_has_entry "$PLAN_DIR/actions/actions.list" netwatch-capture || return 0
  local link="$BREW_PREFIX/bin/netwatch"
  netwatch_capture_binary "$link" >/dev/null || return 0
  if netwatch_capture_granted "$link" "$TARGET_USER"; then
    printf '[ok] netwatch has capture privileges for the %s group\n' "$NETWATCH_GROUP"
  else
    printf '[warn] netwatch lacks its capture privileges (a brew upgrade replaced the binary); re-grant them with: zz update brew\n'
  fi
}

doctor_plan_has_entry() {
  local plan_file="$1"
  local entry="$2"
  [[ -f "$plan_file" ]] || return 1
  grep -Fx "$entry" "$plan_file" >/dev/null 2>&1
}

doctor_portal_planned() {
  local native_plan="$1"
  doctor_plan_has_entry "$native_plan" "xdg-desktop-portal" \
    || doctor_plan_has_entry "$native_plan" "xdg-desktop-portal-gtk" \
    || doctor_plan_has_entry "$native_plan" "xdg-desktop-portal-gnome"
}

doctor_dms_planned() {
  local native_plan="$1"
  doctor_plan_has_entry "$native_plan" "dms"
}

doctor_dms_greeter_planned() {
  local action_plan
  action_plan="$(package_file_for_backend action)"
  doctor_plan_has_entry "$action_plan" "dms-greeter"
}

doctor_system_skip_recorded() {
  local backend="$1"
  local item="$2"
  local skip_file="$PLAN_DIR/system-skips.tsv"
  [[ -f "$skip_file" ]] || return 1
  awk -F'\t' -v backend="$backend" -v item="$item" '
    $1 == backend && $2 == item { found = 1 }
    END { exit !found }
  ' "$skip_file"
}

doctor_dms_greetd_config_path() {
  printf '%s\n' "${DMS_GREETD_CONFIG:-/etc/greetd/config.toml}"
}

doctor_dms_greeter_installed() {
  command -v dms-greeter >/dev/null 2>&1
}

doctor_greetd_config_uses_dms() {
  dms_greetd_config_has_expected_session "$(doctor_dms_greetd_config_path)"
}

doctor_check_dms_greetd_config() {
  local config_file="$1"
  if dms_greetd_config_has_expected_session "$config_file"; then
    printf '[ok] %s configures the expected DMS Greeter default session\n' "$config_file"
    return 0
  fi
  printf '[warn] %s does not configure the expected DMS Greeter default session\n' "$config_file"
  return 1
}

# A fingerprint login leaves the login keyring locked; warn-level only,
# since the greeter still logs in.
doctor_warn_dms_greetd_pam() {
  local pam_file
  pam_file="$(dms_greetd_pam_source)"
  [[ -f "$pam_file" ]] || return 0
  if dms_greetd_pam_auth_uses_system_auth "$pam_file"; then
    printf '[warn] %s authenticates through system-auth, so a fingerprint login leaves the login keyring locked\n' "$pam_file"
    return 0
  fi
  printf '[ok] %s authenticates without fingerprint, so login unlocks the keyring\n' "$pam_file"
}

doctor_dms_greeter_cache_dir() {
  printf '%s\n' "${DMS_GREETER_CACHE_DIR:-/var/cache/dms-greeter}"
}

doctor_check_dms_greeter_setup() {
  local failed=0
  local config_file cache_dir
  config_file="$(doctor_dms_greetd_config_path)"
  cache_dir="$(doctor_dms_greeter_cache_dir)"
  doctor_check_command dms-greeter || failed=1
  doctor_check_file "$config_file" || failed=1
  doctor_check_dms_greetd_config "$config_file" || failed=1
  doctor_warn_dms_greetd_pam
  # Greeter theme sync state; absent when the user sync was skipped, so
  # warn-level only.
  doctor_warn_file "$cache_dir/settings.json"
  doctor_warn_file "$cache_dir/session.json"
  doctor_warn_file "$cache_dir/colors.json"
  return "$failed"
}

module_90_doctor() {
  if [[ "$COMMAND" != "doctor" && "$DRY_RUN" -eq 1 ]]; then
    printf 'Doctor skipped in dry-run mode.\n'
    return 0
  fi

  local native_plan
  local native_backend
  native_backend="$(native_backend)"
  native_plan="$(package_file_for_backend "$native_backend")"

  log_progress "Checking installed desktop commands"
  if doctor_plan_has_entry "$native_plan" "niri"; then
    doctor_warn_command niri
    doctor_warn_command niri-session
  fi
  if doctor_dms_planned "$native_plan"; then
    doctor_warn_command dms
    doctor_warn_user_enabled dms.service
  fi
  if doctor_plan_has_entry "$native_plan" "dux-search"; then
    doctor_warn_command dsearch
    doctor_warn_user_enabled dsearch.service
  fi
  if doctor_plan_has_entry "$native_plan" "ghostty"; then
    doctor_warn_command ghostty
    doctor_warn_user_enabled app-com.mitchellh.ghostty.service
    doctor_check_dir_has_files "/usr/share/ghostty/shell-integration/zsh" "ghostty-integration"
  fi
  doctor_plan_has_entry "$native_plan" "xdg-terminal-exec" && doctor_warn_command xdg-terminal-exec
  doctor_plan_has_entry "$native_plan" "strata" && doctor_warn_command strata
  if doctor_plan_has_entry "$native_plan" "neovim" || doctor_plan_has_entry "$native_plan" "nvim"; then
    doctor_warn_command nvim
  fi
  doctor_plan_has_entry "$native_plan" "papers" && doctor_warn_command papers
  doctor_warn_command gum
  doctor_plan_has_entry "$native_plan" "loupe" && doctor_warn_command loupe
  doctor_plan_has_entry "$native_plan" "showtime" && doctor_warn_command showtime
  doctor_plan_has_entry "$native_plan" "decibels" && doctor_warn_command org.gnome.Decibels
  doctor_plan_has_entry "$native_plan" "pavucontrol" && doctor_warn_command pavucontrol
  doctor_plan_has_entry "$native_plan" "system-config-printer" && doctor_warn_command system-config-printer
  doctor_plan_has_entry "$native_plan" "simple-scan" && doctor_warn_command simple-scan

  log_progress "Checking managed user configuration files"
  local user_config_home="$TARGET_HOME/.config"
  local niri_config_home="$user_config_home/niri"
  local product_niri_home="$ROOT_DIR/dotfiles/niri/.config/niri"
  local product_ghostty_config="$ROOT_DIR/dotfiles/ghostty/.config/ghostty/config"
  local desktop_environment_file="/usr/lib/environment.d/10-zz-desktop.conf"
  local portal_preferences_file="/etc/xdg/xdg-desktop-portal/niri-portals.conf"
  if doctor_plan_has_entry "$native_plan" "niri"; then
    if [[ "$SKIP_USER_CONFIG" -eq 0 ]]; then
      doctor_warn_file "$niri_config_home/config.kdl"
      doctor_warn_file "$niri_config_home/dms/colors.kdl"
      doctor_warn_file "$niri_config_home/dms/binds.kdl"
    fi
    doctor_warn_file "$product_niri_home/defaults.kdl"
    doctor_warn_file "$product_niri_home/cfg/autostart.kdl"
    doctor_warn_file "$product_niri_home/cfg/misc.kdl"
    doctor_warn_file "$desktop_environment_file"
  fi
  if doctor_portal_planned "$native_plan"; then
    doctor_warn_file "$portal_preferences_file"
    if [[ "$SKIP_USER_CONFIG" -eq 0 ]] && doctor_plan_has_entry "$native_plan" "strata"; then
      doctor_warn_file "$TARGET_HOME/.local/share/xdg-desktop-portal/portals/strata.portal"
      doctor_warn_file "$TARGET_HOME/.local/share/dbus-1/services/org.freedesktop.impl.portal.desktop.strata.service"
    fi
  fi
  doctor_warn_file "$user_config_home/xdg-terminals.list"
  if doctor_plan_has_entry "$native_plan" "ghostty"; then
    [[ "$SKIP_USER_CONFIG" -eq 1 ]] || doctor_warn_file "$user_config_home/ghostty/config"
    [[ "$SKIP_USER_CONFIG" -eq 1 ]] || doctor_warn_file "$user_config_home/ghostty/zz-defaults"
    [[ "$SKIP_USER_CONFIG" -eq 1 ]] || doctor_warn_file "$(dms_ghostty_theme_file)"
  fi
  if doctor_plan_has_entry "$native_plan" "qt6ct" || doctor_plan_has_entry "$native_plan" "qt6ct-kde"; then
    doctor_warn_file "$user_config_home/qt6ct/qt6ct.conf"
    doctor_warn_file "$user_config_home/kdeglobals"
  fi
  if doctor_plan_has_entry "$native_plan" "code" || doctor_plan_has_entry "$native_plan" "codium" || doctor_plan_has_entry "$native_plan" "code-insiders" || doctor_plan_has_entry "$native_plan" "vscodium"; then
    doctor_warn_file "$user_config_home/Code/User/settings.json"
  fi
  doctor_plan_has_entry "$native_plan" "neovim" && doctor_warn_file "$TARGET_HOME/.local/share/applications/nvim.desktop"
  doctor_warn_file "$(dms_default_wallpaper)"
  if doctor_dms_planned "$native_plan"; then
    if [[ "$SKIP_USER_CONFIG" -eq 0 ]]; then
      doctor_warn_file "$(dms_settings_file)"
      doctor_warn_file "$(dms_theme_file)"
      doctor_warn_file "$(dms_session_file)"
    fi
    # Shipped plugins are wired by the rendered enablement seed plus one
    # directory link each (dms_planned_plugin_dirs: the base dms component's
    # ZZ menu and keyboard shortcut list, and each optional plugin's own);
    # reading a manifest through its link proves the link resolves.
    if [[ "$SKIP_USER_CONFIG" -eq 0 ]]; then
      doctor_warn_file "$(dms_plugin_settings_file)"
      local plugin_dir
      while IFS= read -r plugin_dir; do
        doctor_warn_file "$plugin_dir/plugin.json"
      done < <(dms_planned_plugin_dirs)
    fi
  fi
  doctor_check_dir_has_files "$TARGET_HOME/.local/share/fonts/JetBrainsMonoNerdFont" '*.ttf'

  log_progress "Checking managed configuration contents"
  if doctor_plan_has_entry "$native_plan" "niri"; then
    # Keybinds live in the user-owned DMS fragment so Settings -> Keyboard Shortcuts can
    # edit them; DMS reads no other niri file. It rewrites the fragment on the
    # first UI edit, so check for the bind actions rather than the seed layout.
    if [[ "$SKIP_USER_CONFIG" -eq 0 ]]; then
      doctor_check_contains "$niri_config_home/dms/binds.kdl" 'dms ipc call spotlight toggle'
      doctor_check_contains "$niri_config_home/dms/binds.kdl" 'spawn "ghostty" "+new-window"'
      # The ZZ menu and keyboard shortcut list binds ship with the seed; an install
      # seeded before they existed keeps its own file, so a missing bind is
      # a warning to act on.
      doctor_check_contains "$niri_config_home/dms/binds.kdl" 'dms ipc call widget toggleWith zzMenu root'
      doctor_check_contains "$niri_config_home/dms/binds.kdl" 'dms ipc call plugins toggle zzKeybindings'
    fi
    [[ "$SKIP_USER_CONFIG" -eq 1 ]] ||
      doctor_check_contains "$niri_config_home/config.kdl" 'include "~/.zz/dotfiles/niri/.config/niri/defaults.kdl"'
    [[ "$SKIP_USER_CONFIG" -eq 1 ]] ||
      doctor_check_contains "$niri_config_home/config.kdl" 'include "dms/colors.kdl"'
    # The Settings pages for layout, animations, input, cursor, displays, and
    # keybinds gate themselves on `dms config resolve-include` and go
    # read-only when their fragment is not included, so the entrypoint must
    # carry every fragment DMS regenerates.
    if [[ "$SKIP_USER_CONFIG" -eq 0 ]]; then
      local fragment
      for fragment in layout alttab animations binds cursor input outputs windowrules wpblur; do
        doctor_check_contains "$niri_config_home/config.kdl" \
          "include optional=true \"dms/${fragment}.kdl\""
      done
    fi
    doctor_check_contains "$desktop_environment_file" 'TERMINAL=xdg-terminal-exec'
    # Derive the expected PATH line from the product file the installer ships
    # so the check verifies deployment instead of a hand-synced copy.
    doctor_check_contains "$desktop_environment_file" \
      "$(grep '^PATH=' "$ROOT_DIR/dotfiles/environment/.config/environment.d/10-zz-desktop.conf")"
    if doctor_plan_has_entry "$native_plan" "strata"; then
      [[ "$SKIP_USER_CONFIG" -eq 1 ]] ||
        doctor_check_contains "$niri_config_home/dms/binds.kdl" 'spawn "strata"'
    fi
    if doctor_plan_has_entry "$native_plan" "qt6ct" || doctor_plan_has_entry "$native_plan" "qt6ct-kde"; then
      doctor_check_contains "$desktop_environment_file" 'QT_QPA_PLATFORMTHEME=qt6ct'
    fi
  fi
  if doctor_plan_has_entry "$native_plan" "ghostty"; then
    [[ "$SKIP_USER_CONFIG" -eq 1 ]] ||
      doctor_check_contains "$user_config_home/ghostty/config" 'config-file = zz-defaults'
    doctor_check_contains "$product_ghostty_config" 'quit-after-last-window-closed = false'
    doctor_check_contains "$product_ghostty_config" 'theme = dankcolors'
  fi
  if doctor_dms_planned "$native_plan"; then
    if [[ "$SKIP_USER_CONFIG" -eq 0 ]]; then
      doctor_check_contains "$(dms_settings_file)" '"currentThemeCategory": "registry"'
      doctor_check_contains "$(dms_theme_file)" '"id": "catppuccin"'
      # The first-run GTK baseline imports the generated colors so GTK
      # apps follow the theme automatically: GTK4 through the gtk.css
      # import, GTK3 through the patched user copy of adw-gtk3.
      doctor_check_contains "$user_config_home/gtk-4.0/gtk.css" 'dank-colors.css'
      if doctor_plan_has_entry "$native_plan" "adw-gtk3-theme"; then
        doctor_check_contains "$TARGET_HOME/.local/share/themes/adw-gtk3-dark/gtk-3.0/gtk.css" 'BEGIN DMS OVERRIDE'
      fi
    fi
  fi
  if doctor_plan_has_entry "$native_plan" "xdg-terminal-exec"; then
    doctor_check_contains "$user_config_home/xdg-terminals.list" 'com.mitchellh.ghostty.desktop'
  fi
  if doctor_plan_has_entry "$native_plan" "neovim"; then
    doctor_check_contains "$TARGET_HOME/.local/share/applications/nvim.desktop" 'Exec=xdg-terminal-exec'
  fi
  if doctor_plan_has_entry "$native_plan" "qt6ct" || doctor_plan_has_entry "$native_plan" "qt6ct-kde"; then
    doctor_check_contains "$user_config_home/kdeglobals" 'widgetStyle=Fusion'
    doctor_check_contains "$user_config_home/kdeglobals" "Theme=$(dms_qt_icon_theme)"
    doctor_check_contains "$user_config_home/qt6ct/qt6ct.conf" "color_scheme_path=$(dms_qt_color_scheme_file)"
    doctor_check_contains "$user_config_home/qt6ct/qt6ct.conf" "icon_theme=$(dms_qt_icon_theme)"
  fi

  local fatal_checks=0

  log_progress "Running fatal desktop readiness checks"
  if doctor_plan_has_entry "$native_plan" "niri"; then
    doctor_check_command niri || ((++fatal_checks))
    doctor_check_file /usr/share/wayland-sessions/niri.desktop || ((++fatal_checks))
    if [[ "$SKIP_USER_CONFIG" -eq 0 ]]; then
      doctor_check_file "$niri_config_home/config.kdl" || ((++fatal_checks))
      doctor_check_file "$niri_config_home/dms/binds.kdl" || ((++fatal_checks))
    fi
    doctor_check_file "$product_niri_home/defaults.kdl" || ((++fatal_checks))
    doctor_check_file "$product_niri_home/cfg/autostart.kdl" || ((++fatal_checks))
    doctor_check_file "$product_niri_home/cfg/misc.kdl" || ((++fatal_checks))
  fi

  log_progress "Checking shell and developer tools"
  if doctor_plan_has_entry "$native_plan" "zsh"; then
    doctor_warn_command zsh
    doctor_warn_file "$TARGET_HOME/.zshrc"
  fi
  if doctor_plan_has_entry "$native_plan" "starship"; then
    doctor_warn_command starship
    doctor_warn_file "$user_config_home/starship.toml"
  fi
  if doctor_plan_has_entry "$native_plan" "code" || doctor_plan_has_entry "$native_plan" "codium" || doctor_plan_has_entry "$native_plan" "code-insiders" || doctor_plan_has_entry "$native_plan" "vscodium"; then
    doctor_warn_command code
    doctor_warn_file "$user_config_home/Code/User/settings.json"
  fi
  if doctor_plan_has_entry "$native_plan" "zoxide"; then
    doctor_warn_command zoxide
  fi
  if doctor_plan_has_entry "$native_plan" "fastfetch"; then
    doctor_warn_command fastfetch
  fi
  if doctor_plan_has_entry "$native_plan" "gh" || doctor_plan_has_entry "$native_plan" "github-cli"; then
    doctor_warn_command gh
  fi
  if doctor_plan_has_entry "$native_plan" "btop"; then
    doctor_warn_command btop
    doctor_warn_file "$user_config_home/btop/btop.conf"
    [[ "$SKIP_USER_CONFIG" -eq 1 ]] || doctor_warn_file "$user_config_home/btop/themes/dank.theme"
  fi
  if doctor_plan_has_entry "$native_plan" "fd-find"; then
    doctor_warn_command fd
  fi
  if doctor_plan_has_entry "$native_plan" "fd"; then
    doctor_warn_command fd
  fi
  if doctor_plan_has_entry "$native_plan" "fzf"; then
    doctor_warn_command fzf
  fi
  if doctor_plan_has_entry "$native_plan" "bat"; then
    doctor_warn_command bat
  fi
  if doctor_plan_has_entry "$native_plan" "yazi"; then
    doctor_warn_command yazi
  fi

  log_progress "Checking enabled services"
  doctor_warn_enabled NetworkManager
  local display_manager_hint="DMS Greeter"
  local existing_display_manager=""
  existing_display_manager="$(detect_enabled_display_manager || true)"
  if [[ "$existing_display_manager" == "greetd.service" ]] && doctor_check_enabled greetd; then
    if doctor_system_skip_recorded action dms-greeter; then
      printf '[ok] existing display manager %s\n' "$existing_display_manager"
      display_manager_hint="your display manager"
    elif doctor_dms_greeter_installed || doctor_greetd_config_uses_dms; then
      doctor_check_dms_greeter_setup || ((++fatal_checks))
    else
      printf '[ok] existing display manager %s\n' "$existing_display_manager"
      display_manager_hint="your display manager"
    fi
  elif [[ -n "$existing_display_manager" ]]; then
    printf '[ok] existing display manager %s\n' "$existing_display_manager"
    display_manager_hint="your display manager"
  elif doctor_check_enabled greetd; then
    if doctor_dms_greeter_installed || doctor_greetd_config_uses_dms; then
      doctor_check_dms_greeter_setup || ((++fatal_checks))
    else
      printf '[ok] existing display manager greetd.service\n'
      display_manager_hint="your display manager"
    fi
  elif doctor_dms_greeter_planned; then
    ((++fatal_checks))
  fi
  doctor_warn_enabled bluetooth
  doctor_warn_enabled firewalld
  doctor_warn_enabled chronyd
  doctor_warn_enabled tuned-ppd
  doctor_warn_enabled cups
  doctor_warn_enabled avahi-daemon
  doctor_check_failed_system_units

  log_progress "Checking privileged access"
  doctor_check_sshd
  doctor_check_docker_group
  doctor_check_netwatch_capture

  log_progress "Collecting Fedora repository diagnostics"
  run_cmd_as_root dnf copr list || true
  run_cmd_as_root dnf repolist || true
  run_cmd_as_root dnf repoquery --whatprovides desktop-notification-daemon || true

  if doctor_dms_planned "$native_plan" && command -v dms >/dev/null 2>&1; then
    log_progress "Collecting DMS diagnostics"
    run_cmd_as_user "$TARGET_USER" dms doctor || true
  fi

  printf 'Doctor completed.\n'
  if [[ "$fatal_checks" -gt 0 ]]; then
    printf 'Fatal desktop readiness checks failed: %s\n' "$fatal_checks"
    return 1
  fi
  printf 'Doctor completed with no fatal readiness failures.\n'
  printf 'Reboot, open %s, and choose the Niri session.\n' "$display_manager_hint"
}
