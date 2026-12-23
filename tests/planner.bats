#!/usr/bin/env bats

load "helpers/common"

setup() {
  setup_test_env
  source_core
}

assert_all_bundles_reachable() {
  local -a reachable=()
  local bundle_id category catalog units dependency_id index=0 choice_units_seen=0

  catalog_ensure_loaded
  for bundle_id in "${BASE_BUNDLE_IDS[@]}" "${DEFAULT_BUNDLE_IDS[@]}"; do
    append_unique reachable "$bundle_id"
  done

  while IFS= read -r category; do
    [[ -n "$category" ]] || continue
    catalog="$(choice_catalog_path "$category")"
    [[ -f "$catalog" ]] || {
      printf 'missing compiled choice catalog: %s\n' "$catalog" >&2
      return 1
    }
    while IFS= read -r units; do
      while IFS= read -r bundle_id; do
        [[ -n "$bundle_id" ]] || continue
        append_unique reachable "$bundle_id"
        choice_units_seen=$((choice_units_seen + 1))
      done < <(split_csv "$units")
    done < <(awk -F'\t' 'NF==6 {print $4}' "$catalog")
  done < <(category_names)

  [[ "$choice_units_seen" -gt 0 ]] || {
    printf 'no units collected from compiled choice catalogs; reachability check would be vacuous\n' >&2
    return 1
  }

  while [[ "$index" -lt "${#reachable[@]}" ]]; do
    bundle_id="${reachable[$index]}"
    load_bundle_descriptor "$bundle_id" || {
      printf 'reachable id is not a catalog unit: %s\n' "$bundle_id" >&2
      return 1
    }
    while IFS= read -r dependency_id; do
      [[ -n "$dependency_id" ]] && append_unique reachable "$dependency_id"
    done < <(split_csv "${BUNDLE_DEPENDENCIES:-}")
    index=$((index + 1))
  done

  local checked=0
  while IFS= read -r bundle_id; do
    [[ -n "$bundle_id" ]] || continue
    checked=$((checked + 1))
    array_contains "$bundle_id" "${reachable[@]}" || {
      printf 'unreachable bundle: %s\n' "$bundle_id" >&2
      return 1
    }
  done < <(list_bundle_ids)

  [[ "$checked" -gt 0 ]] || {
    printf 'list_bundle_ids returned no units; reachability check would be vacuous\n' >&2
    return 1
  }
}

@test "planner fixture restores Bats debug tracing" {
  local debug_trap_before debug_trap_after shell_flags_before
  debug_trap_before="$(trap -p DEBUG)"
  shell_flags_before="$-"

  run_without_bats_debug_trap true

  fixture_failure() {
    printf 'fixture output\n'
    return 7
  }
  local captured_output captured_status
  capture_without_bats_debug_trap captured_output captured_status fixture_failure

  debug_trap_after="$(trap -p DEBUG)"
  assert_equal "$debug_trap_before" "$debug_trap_after"
  assert_equal "$shell_flags_before" "$-"
  assert_equal "fixture output" "$captured_output"
  assert_equal "7" "$captured_status"
}

@test "Fedora base plan includes protected base desktop bundles and rationale" {
  build_test_plan

  assert_plan_has "$PLAN_DIR/bundles.list" "base-source-rpmfusion-free"
  assert_plan_has "$PLAN_DIR/bundles.list" "base-source-rpmfusion-nonfree"
  assert_plan_has "$PLAN_DIR/bundles.list" "base-source-flathub"
  assert_plan_has "$PLAN_DIR/bundles.list" "base-source-cisco-openh264"
  assert_plan_has "$PLAN_DIR/sources/copr.list" "copr:duxlabs/dms"
  assert_plan_has "$PLAN_DIR/sources/copr.list" "copr:duxlabs/dux-repo"
  assert_plan_has "$PLAN_DIR/sources/copr.list" "copr:scottames/ghostty"
  # satty (base screenshot editor) is packaged only by Terra.
  assert_plan_has "$PLAN_DIR/sources/terra.list" "terra"
  assert_plan_has "$PLAN_DIR/sources/artifacts.list" "artifact:oh-my-zsh"
  assert_plan_has "$PLAN_DIR/sources/artifacts.list" "artifact:zsh-autosuggestions"
  assert_plan_has "$PLAN_DIR/sources/artifacts.list" "artifact:zsh-syntax-highlighting"
  assert_plan_has "$PLAN_DIR/actions/actions.list" "jetbrains-mono-nerd-font"
  assert_plan_has "$PLAN_DIR/actions/actions.list" "desktop-cursor-theme"
  assert_plan_has "$PLAN_DIR/sources/artifacts.list" "artifact:desktop-cursor-theme"
  assert_plan_has "$PLAN_DIR/actions/actions.list" "dms-greeter"
  assert_plan_has "$PLAN_DIR/actions/actions.list" "boot-splash"
  assert_plan_has "$PLAN_DIR/actions/actions.list" "brew:netwatch"
  assert_plan_has "$PLAN_DIR/config/components.list" "dms"
  assert_plan_has "$PLAN_DIR/config/components.list" "shell-fastfetch"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "zsh"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "bash-completion"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "bats"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "dnf5-plugins"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "nss-tools"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "nodejs24-npm"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "dms"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "matugen"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "dux-search"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "starship"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "yazi"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "strata"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "plymouth"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "plymouth-system-theme"
    assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "ddcutil"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "pavucontrol"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "system-config-printer"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "qt6ct-kde"
  assert_plan_has "$PLAN_DIR/services/user-enable.list" "app-com.mitchellh.ghostty.service"
  assert_plan_has "$PLAN_DIR/services/user-enable.list" "dsearch.service"
  # DMS is bound to the Niri unit, never enabled: enabling would hook
  # graphical-session.target and start the shell inside GNOME/KDE sessions.
  assert_tsv_row "$PLAN_DIR/services/user-wants.tsv" $'niri.service\tdms.service'
  refute_plan_has "$PLAN_DIR/services/user-enable.list" "dms.service"
  assert_plan_has "$PLAN_DIR/files/managed-files.list" "~/.local/bin/zz"
  assert_plan_has "$PLAN_DIR/files/managed-files.list" "~/.config/autostart/zz-first-run.desktop"
  assert_plan_has "$PLAN_DIR/files/managed-files.list" "~/.config/ghostty/themes/dankcolors"
  assert_plan_has "$PLAN_DIR/files/managed-files.list" "~/.config/dms/settings.json"
  assert_plan_has "$PLAN_DIR/files/managed-files.list" "~/.local/state/dms/session.json"
  assert_plan_has "$PLAN_DIR/files/managed-files.list" "~/.config/dms/themes/catppuccin/theme.json"
  assert_plan_has "$PLAN_DIR/files/managed-files.list" "~/.config/niri/dms/colors.kdl"
  assert_plan_has "$PLAN_DIR/files/managed-files.list" "~/.local/share/dbus-1/services/io.github.lgse.Strata.FileManager1.service"
  assert_plan_has "$PLAN_DIR/files/managed-files.list" "/etc/npmrc"
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'source\tcopr:duxlabs/dux-repo\tbase-login-manager'
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'action\tdms-greeter\tbase-login-manager\tdesktop-service\tgraphical login'
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'dnf\tdms\tbase-dms\tdms\tDMS shell'
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'source\tcopr:scottames/ghostty\tbase-ghostty'
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'dnf\tghostty\tbase-ghostty\tdefault-app\tdefault terminal'
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'dnf\tbash-completion\tbase-bootstrap\tshell-tool\tinteractive Bash'
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'dnf\tbats\tbase-bootstrap\tdevelopment-tool\trepository regression suite'
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'dnf\tdnf5-plugins\tbase-bootstrap\tinstaller-bootstrap\tFedora source setup and installer reruns'
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'dnf\tnss-tools\tbase-bootstrap\tinstaller-bootstrap\tbrowser certificate trust'
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'action\tbrew:netwatch\tshell-netwatch\tinstaller-bootstrap\tnetwork diagnostics'
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'dnf\tnodejs24-npm\tbase-nodejs'
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'dnf\tddcutil\tbase-wayland-tools\tdms\texternal display brightness'
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'dnf\tsatty\tbase-screenshot-tools\tdefault-app\tscreenshot annotation'
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'dnf\twl-clipboard\tbase-screenshot-tools\tdefault-app\tscreenshot clipboard'
  assert_plan_has "$PLAN_DIR/files/managed-files.list" "~/.config/satty/config.toml"
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'dnf\tpavucontrol\tbase-desktop-controls\tdefault-app\taudio mixer'
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'dnf\tsystem-config-printer\tbase-desktop-controls\tdefault-app\tprint UI'
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'action\tjetbrains-mono-nerd-font\tbase-jetbrains-mono-nerd-font'
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'action\tboot-splash\tbase-boot-splash-setup\tdesktop-service\tgraphical boot and disk unlock'
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'dnf\tplymouth\tbase-boot-splash\tdesktop-service\tgraphical boot and disk unlock'
  refute_plan_has "$PLAN_DIR/sources/vendor.list" "vendor:vscode"
  refute_plan_has "$PLAN_DIR/sources/vendor.list" "vendor:claude-desktop"
  refute_plan_has "$PLAN_DIR/sources/vendor.list" "vendor:chatgpt"
  refute_plan_has "$PLAN_DIR/sources/copr.list" "copr:dejan/lazygit"
  refute_plan_has "$PLAN_DIR/packages/dnf.pkgs" "code"
  refute_plan_has "$PLAN_DIR/packages/dnf.pkgs" "claude-desktop-unofficial.x86_64"
  refute_plan_has "$PLAN_DIR/packages/dnf.pkgs" "chatgpt.x86_64"
  refute_plan_has "$PLAN_DIR/packages/dnf.pkgs" "lazygit"
  refute_plan_has "$PLAN_DIR/packages/dnf.pkgs" "firefox"
  refute_plan_has "$PLAN_DIR/packages/dnf.pkgs" "python3-pip"
  refute_plan_has "$PLAN_DIR/packages/dnf.pkgs" "qt5ct"
  local non_base_desktop
  for non_base_desktop in \
    baobab \
    decibels \
    file-roller \
    gnome-calculator \
    gnome-characters \
    gnome-disk-utility \
    gnome-logs \
    gnome-text-editor \
    loupe \
    papers \
    showtime \
    simple-scan \
    snapshot; do
    refute_plan_has "$PLAN_DIR/packages/dnf.pkgs" "$non_base_desktop"
  done
  local non_runtime_tool
  for non_runtime_tool in dnf-plugins-core rsync zstd; do
    refute_plan_has "$PLAN_DIR/packages/dnf.pkgs" "$non_runtime_tool"
  done
  assert_plan_has "$PLAN_DIR/prereqs/dnf.pkgs" "flatpak"
  refute_plan_has "$PLAN_DIR/prereqs/dnf.pkgs" "gnupg2"
  local removed_helper
  for removed_helper in \
    brightnessctl \
    cliphist \
    pamixer \
    playerctl \
    wev \
    wlsunset; do
    refute_plan_has "$PLAN_DIR/packages/dnf.pkgs" "$removed_helper"
  done
  refute_plan_has "$PLAN_DIR/actions/actions.list" "dotnet-sdk"
  refute_plan_has "$PLAN_DIR/actions/actions.list" "dotnet-tool:dotnet-ef"
}

@test "base plan delegates dependency-owned RPMs while retaining owned services" {
  build_test_plan

  local dependency_owned
  for dependency_owned in \
    desktop-file-utils \
    evolution-data-server \
    libnotify \
    nodejs24 \
    shared-mime-info \
    xdg-desktop-portal; do
    refute_plan_has "$PLAN_DIR/packages/dnf.pkgs" "$dependency_owned"
  done

  local dependency_parent
  for dependency_parent in \
    nodejs24-npm \
    system-config-printer \
    xdg-desktop-portal-gnome \
    xdg-desktop-portal-gtk \
    xdg-utils; do
    assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "$dependency_parent"
  done

  local installer_owned
  for installer_owned in avahi bluez udisks2; do
    assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "$installer_owned"
  done
  assert_plan_has "$PLAN_DIR/actions/actions.list" "dms-greeter"
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'dnf\tavahi\tbase-system-services\tdesktop-service\tnetwork discovery'
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'dnf\tbluez\tbase-system-services\tdesktop-service\tBluetooth service'
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'dnf\tudisks2\tbase-file-integration\tfile-integration\tremovable media'
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'action\tdms-greeter\tbase-login-manager\tdesktop-service\tgraphical login'
}

@test "minimal desktop keeps explicit services whose dependency parents are skipped" {
  DESKTOP_APP_PROFILE=minimal
  build_test_plan

  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "avahi"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "bluez"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "ddcutil"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "udisks2"
  refute_plan_has "$PLAN_DIR/packages/dnf.pkgs" "gnome-disk-utility"
  refute_plan_has "$PLAN_DIR/packages/dnf.pkgs" "xdg-desktop-portal-gnome"
  refute_plan_has "$PLAN_DIR/packages/dnf.pkgs" "xdg-desktop-portal-gtk"
}

@test "selected desktop feature choices install their complete application roots" {
  local desktop_choices
  desktop_choices="$(all_choice_ids desktop | paste -sd, -)"
  build_test_plan "desktop=$desktop_choices"

  local package
  for package in \
    baobab \
    decibels \
    file-roller \
    gnome-calculator \
    gnome-characters \
    gnome-disk-utility \
    gnome-logs \
    gnome-text-editor \
    loupe \
    papers \
    showtime \
    simple-scan \
    snapshot; do
    assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "$package"
  done
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "strata"
}

@test "DE-like hardware support remains in the protected base" {
  build_test_plan

  local package
  for package in \
    @standard \
    @hardware-support \
    @networkmanager-submodules \
    @printing \
    @guest-desktop-agents \
    bolt \
    braille-printer-app \
    cups-filters-driverless \
    intel-mediasdk \
    intel-vpl-gpu-rt \
    kernel-modules-extra \
    kernel-tools \
    libcamera-ipa \
    mesa-vulkan-drivers \
    pipewire-plugin-libcamera \
    qatlib-service \
    sane-backends-drivers-cameras \
    sane-backends-drivers-scanners \
    switcheroo-control \
    thermald \
    udisks2-btrfs \
    NetworkManager-bluetooth \
    bluez \
    bluez-tools \
    ddcutil \
    cups \
    ipp-usb \
    avahi \
    nss-mdns \
    system-config-printer; do
    assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "$package"
  done
  assert_plan_has "$PLAN_DIR/services/system-enable-now.list" "bluetooth"
  assert_plan_has "$PLAN_DIR/services/system-enable-now.list" "cups"
  assert_plan_has "$PLAN_DIR/services/system-enable-now.list" "avahi-daemon"
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'dnf\tbluez\tbase-system-services\t'
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'dnf\tcups\tbase-system-services\t'
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'dnf\tddcutil\tbase-wayland-tools\t'
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'dnf\t@hardware-support\tbase-platform-support\t'
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'dnf\tbolt\tbase-platform-support\t'
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'dnf\tlibcamera-ipa\tbase-platform-support\t'
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'dnf\tkernel-modules-extra\tbase-platform-support\t'
}

@test "minimal desktop app profile keeps Niri baseline but skips full desktop app fill-ins" {
  DESKTOP_APP_PROFILE=minimal
  build_test_plan

  assert_plan_has "$PLAN_DIR/bundles.list" "base-desktop-niri"
  assert_plan_has "$PLAN_DIR/bundles.list" "base-dms"
  assert_plan_has "$PLAN_DIR/bundles.list" "base-ghostty"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "niri"
  assert_plan_has "$PLAN_DIR/actions/actions.list" "dms-greeter"
  assert_plan_has "$PLAN_DIR/actions/actions.list" "desktop-cursor-theme"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "dms"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "matugen"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "dux-search"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "gnome-keyring"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "gnome-keyring-pam"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "ghostty"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "xdg-terminal-exec"

  assert_plan_has "$PLAN_DIR/bundles.list" "base-strata"
  assert_plan_has "$PLAN_DIR/bundles.list" "base-desktop-controls"
  refute_plan_has "$PLAN_DIR/bundles.list" "base-gtk-portals"
  refute_plan_has "$PLAN_DIR/bundles.list" "base-gtk-look"
  refute_plan_has "$PLAN_DIR/bundles.list" "base-file-integration-gtk"
  refute_plan_has "$PLAN_DIR/bundles.list" "base-boot-splash"
  refute_plan_has "$PLAN_DIR/bundles.list" "base-boot-splash-setup"
  refute_plan_has "$PLAN_DIR/packages/dnf.pkgs" "plymouth"
  refute_plan_has "$PLAN_DIR/actions/actions.list" "boot-splash"
  refute_plan_has "$PLAN_DIR/sources/rpmfusion.list" "rpmfusion-free"
  refute_plan_has "$PLAN_DIR/sources/flatpak-remotes.list" "flathub"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "strata"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "pavucontrol"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "system-config-printer"
  refute_plan_has "$PLAN_DIR/packages/dnf.pkgs" "gnome-text-editor"
  refute_plan_has "$PLAN_DIR/packages/dnf.pkgs" "xdg-desktop-portal-gnome"
  refute_plan_has "$PLAN_DIR/packages/dnf.pkgs" "qt6ct"
  refute_plan_has "$PLAN_DIR/packages/dnf.pkgs" "qt6ct-kde"
  refute_plan_has "$PLAN_DIR/flatpak/apps.flatpaks" "org.gtk.Gtk3theme.adw-gtk3"
  refute_plan_has "$PLAN_DIR/files/managed-files.list" "~/.config/xdg-desktop-portal/niri-portals.conf"
  # The existing desktop keeps its own file chooser and "Show in folder" provider.
  refute_plan_has "$PLAN_DIR/files/managed-files.list" "~/.local/share/xdg-desktop-portal/portals/strata.portal"
  refute_plan_has "$PLAN_DIR/files/managed-files.list" "~/.local/share/dbus-1/services/org.freedesktop.impl.portal.desktop.strata.service"
  refute_plan_has "$PLAN_DIR/files/managed-files.list" "~/.local/share/dbus-1/services/io.github.lgse.Strata.FileManager1.service"
}

@test "auto desktop app profile uses minimal when an existing full desktop is detected" {
  DESKTOP_APP_PROFILE=auto
  existing_full_desktop_detected() {
    return 0
  }

  build_test_plan

  assert_file_contains "$PLAN_DIR/summary.txt" "Desktop app profile: minimal"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "niri"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "strata"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "pavucontrol"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "system-config-printer"
  refute_plan_has "$PLAN_DIR/packages/dnf.pkgs" "xdg-desktop-portal-gnome"
}

@test "browser and development selections add their sources and packages" {
  build_test_plan "browser=brave,firefox" "dev=vscode,zed,lazygit" "ai=codex"

  assert_plan_has "$PLAN_DIR/bundles.list" "browsers-firefox"
  assert_plan_has "$PLAN_DIR/bundles.list" "browsers-firefox-theme"
  assert_plan_has "$PLAN_DIR/bundles.list" "dev-vscode-extensions"
  assert_plan_has "$PLAN_DIR/bundles.list" "dev-zed"
  assert_plan_has "$PLAN_DIR/sources/vendor.list" "vendor:brave"
  assert_plan_has "$PLAN_DIR/sources/vendor.list" "vendor:vscode"
  assert_plan_has "$PLAN_DIR/sources/artifacts.list" "artifact:vscode-marketplace"
  assert_plan_has "$PLAN_DIR/sources/artifacts.list" "artifact:firefox-theme-extension"
  assert_plan_has "$PLAN_DIR/sources/copr.list" "copr:dejan/lazygit"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "brave-browser"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "firefox"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "code"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "zed"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "lazygit"
  assert_plan_has "$PLAN_DIR/actions/actions.list" "vscode-extension:danklinux.dms-theme"
  assert_plan_has "$PLAN_DIR/actions/actions.list" "firefox-theme"
  assert_plan_has "$PLAN_DIR/actions/actions.list" "npm-global:@openai/codex"
  assert_plan_has "$PLAN_DIR/sources/artifacts.list" "artifact:npm"
  assert_plan_has "$PLAN_DIR/config/components.list" "zed"
  assert_plan_has "$PLAN_DIR/files/managed-files.list" "~/.config/zed/settings.json"
  [[ "$(join_by $'\n' "${WARNING_MESSAGES[@]}")" == *"artifact:npm"* ]]
}

@test "skipping user config retains product system configuration" {
  SKIP_USER_CONFIG=1
  build_test_plan "browser=firefox"

  assert_plan_has "$PLAN_DIR/actions/actions.list" "firefox-theme"
  assert_plan_has "$PLAN_DIR/sources/artifacts.list" "artifact:firefox-theme-extension"
}

@test "Discord selection plans the official RPM action" {
  build_test_plan "gaming=discord"

  assert_plan_has "$PLAN_DIR/bundles.list" "gaming-discord"
  assert_plan_has "$PLAN_DIR/sources/artifacts.list" "artifact:discord"
  assert_plan_has "$PLAN_DIR/actions/actions.list" "discord"
}

@test "ArtCraft Launcher selection plans the latest-release RPM action" {
  build_test_plan "office=artcraft-launcher"

  assert_plan_has "$PLAN_DIR/bundles.list" "office-artcraft-launcher"
  assert_plan_has "$PLAN_DIR/sources/artifacts.list" "artifact:artcraft-launcher"
  assert_plan_has "$PLAN_DIR/actions/actions.list" "artcraft-launcher"
}

@test "MangoHud and Gamescope selections plan the Fedora packages" {
  build_test_plan "gaming=mangohud,gamescope"

  assert_plan_has "$PLAN_DIR/bundles.list" "gaming-mangohud"
  assert_plan_has "$PLAN_DIR/bundles.list" "gaming-gamescope"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "mangohud"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "mangohud.i686"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "gamescope"
}

@test "Claude Desktop selection plans the exact repository package and architecture" {
  build_test_plan "ai=claude-desktop"

  assert_plan_has "$PLAN_DIR/sources/vendor.list" "vendor:claude-desktop"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "claude-desktop-unofficial.x86_64"
  refute_plan_has "$PLAN_DIR/packages/dnf.pkgs" "claude-desktop"
}

@test "ChatGPT selection plans the vendor repository and package" {
  build_test_plan "ai=chatgpt"

  assert_plan_has "$PLAN_DIR/bundles.list" "ai-chatgpt"
  assert_plan_has "$PLAN_DIR/sources/vendor.list" "vendor:chatgpt"
  assert_plan_has "$PLAN_DIR/packages/dnf.pkgs" "chatgpt.x86_64"
}

@test "Bruno selection plans the Flathub flatpak" {
  build_test_plan "dev=bruno"

  assert_plan_has "$PLAN_DIR/bundles.list" "dev-bruno"
  assert_plan_has "$PLAN_DIR/sources/flatpak-remotes.list" "flathub"
  assert_plan_has "$PLAN_DIR/flatpak/apps.flatpaks" "com.usebruno.Bruno"
}

@test "RustConn selection plans the Flathub flatpak" {
  build_test_plan "utilities=rustconn"

  assert_plan_has "$PLAN_DIR/bundles.list" "utilities-rustconn"
  assert_plan_has "$PLAN_DIR/sources/flatpak-remotes.list" "flathub"
  assert_plan_has "$PLAN_DIR/flatpak/apps.flatpaks" "io.github.totoshko88.RustConn"
}

@test "Docker selection installs the engine and its service without the docker group" {
  build_test_plan "dev=docker"

  assert_plan_has "$PLAN_DIR/bundles.list" "dev-docker"
  assert_plan_has "$PLAN_DIR/bundles.list" "dev-docker-post"
  assert_plan_has "$PLAN_DIR/actions/actions.list" "docker"
  assert_plan_has "$PLAN_DIR/actions/actions.list" "docker-post-install"
  refute_plan_has "$PLAN_DIR/bundles.list" "dev-docker-sudoless"
  refute_plan_has "$PLAN_DIR/actions/actions.list" "docker-group"
}

@test "Sudoless Docker is an opt-in choice that pulls in the engine and grants the group" {
  # The dev defaults install Docker but never the root-equivalent group.
  build_test_plan "dev=$(default_choice_ids dev | paste -sd, -)"

  assert_plan_has "$PLAN_DIR/actions/actions.list" "docker-post-install"
  refute_plan_has "$PLAN_DIR/actions/actions.list" "docker-group"

  build_test_plan "dev=docker-sudoless"

  assert_plan_has "$PLAN_DIR/bundles.list" "dev-docker-sudoless"
  assert_plan_has "$PLAN_DIR/bundles.list" "dev-docker"
  assert_plan_has "$PLAN_DIR/actions/actions.list" "docker-group"
}

@test ".NET global tools are individual choices nested under the SDK" {
  # Every tool is a default child of the sdk choice, so the category
  # defaults install the SDK channels plus one dotnet-tool action per tool.
  build_test_plan "dotnet=$(default_choice_ids dotnet | paste -sd, -)"

  assert_plan_has "$PLAN_DIR/actions/actions.list" "dotnet-sdk"
  local tool
  for tool in csharp-ls dotnet-ef dotnet-repl ilspycmd linux-dev-certs powershell volo.abp.studio.cli; do
    assert_plan_has "$PLAN_DIR/actions/actions.list" "dotnet-tool:$tool"
  done

  # The SDK alone installs no tool.
  build_test_plan "dotnet=sdk"

  assert_plan_has "$PLAN_DIR/actions/actions.list" "dotnet-sdk"
  refute_plan_has "$PLAN_DIR/bundles.list" "dotnet-ef"
  refute_plan_has "$PLAN_DIR/actions/actions.list" "dotnet-tool:dotnet-ef"

  # One tool pulls in the SDK it runs on and nothing else from the category.
  build_test_plan "dotnet=ef"

  assert_plan_has "$PLAN_DIR/bundles.list" "dotnet-ef"
  assert_plan_has "$PLAN_DIR/bundles.list" "dotnet-sdk"
  assert_plan_has "$PLAN_DIR/actions/actions.list" "dotnet-sdk"
  assert_plan_has "$PLAN_DIR/actions/actions.list" "dotnet-tool:dotnet-ef"
  refute_plan_has "$PLAN_DIR/actions/actions.list" "dotnet-tool:powershell"
  assert_plan_has "$PLAN_DIR/sources/artifacts.list" "artifact:nuget"
}

@test "media codecs include detected hardware acceleration" {
  build_test_plan "media=codecs"

  assert_plan_has "$PLAN_DIR/bundles.list" "media-codecs"
  assert_plan_has "$PLAN_DIR/actions/actions.list" "media-codecs"
  assert_plan_has "$PLAN_DIR/actions/actions.list" "media-hardware-acceleration"
}

@test "media obs plans the Flathub flatpak" {
  build_test_plan "media=obs"

  assert_plan_has "$PLAN_DIR/bundles.list" "media-obs"
  assert_plan_has "$PLAN_DIR/sources/flatpak-remotes.list" "flathub"
  assert_plan_has "$PLAN_DIR/flatpak/apps.flatpaks" "com.obsproject.Studio"
}

@test "plan files stay unique after repeated overlapping selections" {
  build_test_plan "browser=zen" "dev=vscode,neovim" "ai=codex,codex" "dotnet=ef,ef"

  assert_unique_file "$PLAN_DIR/sources/flatpak-remotes.list"
  assert_unique_file "$PLAN_DIR/sources/vendor.list"
  assert_unique_file "$PLAN_DIR/packages/dnf.pkgs"
  assert_unique_file "$PLAN_DIR/actions/actions.list"
  assert_unique_file "$PLAN_DIR/services/system-enable-now.list"
  assert_unique_file "$PLAN_DIR/config/components.list"
  assert_plan_has "$PLAN_DIR/files/managed-files.list" "~/.local/share/applications/nvim.desktop"
  assert_plan_has "$PLAN_DIR/actions/actions.list" "dotnet-sdk"
  assert_plan_has "$PLAN_DIR/actions/actions.list" "dotnet-tool:dotnet-ef"
}

@test "base manifests are represented and every bundle is reachable" {
  build_test_plan
  run_without_bats_debug_trap assert_base_manifests_in_plan
  run_without_bats_debug_trap assert_all_bundles_reachable
}

@test "a new catalog base unit is planned into the effective base set" {
  local sandbox="$TEST_ROOT/base-derivation-root"
  local original_root="$ROOT_DIR"
  mkdir -p "$sandbox/lib"
  cp -R "$ROOT_DIR/catalog" "$sandbox/catalog"
  cp "$ROOT_DIR/lib/catalog.py" "$sandbox/lib/catalog.py"
  cat >"$sandbox/catalog/units/base/zz-test.toml" <<'TOML'
id = "base-zz-test"
description = "Sandbox base unit for planner derivation tests"

[base]
order = 15
minimal_desktop_skip = true

[[install]]
backend = "dnf"
packages = ["zz-test-package"]
TOML

  effective_ids_for_profile() {
    local profile="$1"
    ROOT_DIR="$sandbox"
    DESKTOP_APP_PROFILE="$profile"
    catalog_reset_cache
    effective_base_bundle_ids
  }

  run effective_ids_for_profile full
  [ "$status" -eq 0 ]
  assert_equal "base-bootstrap" "${lines[0]}"
  assert_equal "base-zz-test" "${lines[1]}"
  assert_equal "base-source-rpmfusion-free" "${lines[2]}"

  run effective_ids_for_profile minimal
  [ "$status" -eq 0 ]
  [[ "$output" != *"base-zz-test"* ]]

  ROOT_DIR="$sandbox"
  catalog_reset_cache
  catalog_ensure_loaded
  array_contains "base-zz-test" "${BASE_BUNDLE_IDS[@]}"
  array_contains "base-zz-test" "${MINIMAL_DESKTOP_SKIP_BUNDLE_IDS[@]}"
  ! array_contains "base-zz-test" "${EARLY_BASE_BUNDLE_IDS[@]}"

  ROOT_DIR="$original_root"
  catalog_reset_cache
}

@test "bundle reachability check fails when the catalog gains an orphan unit" {
  local sandbox="$TEST_ROOT/orphan-unit-root"
  mkdir -p "$sandbox/lib"
  cp -R "$ROOT_DIR/catalog" "$sandbox/catalog"
  cp "$ROOT_DIR/lib/catalog.py" "$sandbox/lib/catalog.py"
  cat >"$sandbox/catalog/units/dev/zz-orphan.toml" <<'TOML'
id = "dev-zz-orphan"
description = "Sandbox orphan unit for reachability self-checks"

[[install]]
backend = "dnf"
packages = ["zz-orphan-package"]
TOML

  reachability_in_sandbox() {
    ROOT_DIR="$sandbox"
    catalog_reset_cache
    assert_all_bundles_reachable
  }

  run reachability_in_sandbox
  [ "$status" -ne 0 ]
  [[ "$output" == *"unreachable bundle: dev-zz-orphan"* ]]
}

@test "json_escape and json_warnings_array emit valid JSON for control characters" {
  local sample
  printf -v sample 'line\rreturn \x01start "quoted" back\\slash\ttab del\x7fend\nnewline\bbs\fff'

  run json_escape "$sample"
  [ "$status" -eq 0 ]
  [[ "$output" == *'\r'* ]]
  [[ "$output" == *'\u0001'* ]]
  [[ "$output" == *'\u007F'* ]]
  [[ "$output" == *'\b'* ]]
  [[ "$output" == *'\f'* ]]
  printf '"%s"' "$output" | /usr/bin/python3 -c "import json,sys; json.loads(sys.stdin.read())"

  WARNING_MESSAGES=()
  append_warning "$sample"
  append_warning $'second\x1f warning'
  json_warnings_array | /usr/bin/python3 -c "
import json, sys
warnings = json.loads(sys.stdin.read())
assert len(warnings) == 2, warnings
assert '\r' in warnings[0] and '\x01' in warnings[0] and '\x7f' in warnings[0], warnings
assert warnings[1] == 'second\x1f warning', warnings
"
}

@test "Claude Code selection seeds its user-owned settings" {
  build_test_plan "ai=claude-code"

  assert_plan_has "$PLAN_DIR/bundles.list" "ai-claude-code"
  assert_plan_has "$PLAN_DIR/actions/actions.list" "claude-code"
  assert_plan_has "$PLAN_DIR/config/components.list" "claude-code"
  assert_plan_has "$PLAN_DIR/files/managed-files.list" "~/.claude/settings.json"
}

@test "styled install plan renders under errexit and lists planned trust exceptions" {
  build_test_plan "dev=zed"
  assert_plan_has "$PLAN_DIR/sources/terra.list" "terra"

  run bash -c '
    set -Eeuo pipefail
    source "$1/tests/helpers/common.bash"
    source_core
    is_tty() { return 0; }
    tui_has_gum() { return 0; }
    gum() { printf "%s\n" "${@: -1}"; }
    tui_show_install_plan
    printf "plan-rendered\n"
  ' _ "$ROOT_DIR"

  [ "$status" -eq 0 ]
  [[ "$output" == *"Planned Actions"* ]]
  [[ "$output" == *"Trust Exceptions"* ]]
  [[ "$output" == *"terra (unsigned-bootstrap)"* ]]
  [[ "$output" == *"plan-rendered" ]]
}
