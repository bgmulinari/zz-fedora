#!/usr/bin/env bats

load "helpers/common"

setup() {
  setup_test_env
  source_core
  source_modules
}

@test "installer lock ignores stale lock-file contents and releases cleanly" {
  mkdir -p "$(dirname "$LOCK_FILE")"
  printf '999999\n' >"$LOCK_FILE"

  acquire_lock
  assert_equal "1" "$LOCK_ACQUIRED"
  release_lock
  assert_equal "0" "$LOCK_ACQUIRED"

  acquire_lock
  assert_equal "1" "$LOCK_ACQUIRED"
  release_lock
}

@test "check command reports readiness without saving selections" {
  run env XDG_STATE_HOME="$XDG_STATE_HOME" XDG_CACHE_HOME="$XDG_CACHE_HOME" XDG_CONFIG_HOME="$XDG_CONFIG_HOME" LOG_DIR="$LOG_DIR" \
    bash "$ROOT_DIR/install.sh" check --dry-run --no-tui

  [ "$status" -eq 0 ]
  assert_contains "$output" "Readiness:"
  assert_contains "$output" "dms command:dms"
  assert_contains "$output" "managed-config ~/.config/autostart/zz-first-run.desktop: first-run"
  assert_contains "$output" "Fatal readiness issues:"
  assert_contains "$output" "package-manager "
  [[ ! -e "$XDG_CONFIG_HOME/zz-fedora/selections.conf" ]]
}

@test "wizard confirmation omits full readiness report before proceed prompt" {
  COMMAND=wizard
  ASSUME_YES=0

  generate_readiness_status() { printf 'generated-readiness\n'; }
  tui_show_install_plan() { printf 'install-plan\n'; }
  render_readiness_report() { printf 'full-readiness-report\n'; }
  tui_confirm() {
    printf 'confirm:%s\n' "$1"
    return 1
  }

  run module_20_plan

  [ "$status" -eq 0 ]
  assert_contains "$output" "generated-readiness"
  assert_contains "$output" "install-plan"
  assert_contains "$output" "confirm:Proceed with this install plan?"
  assert_contains "$output" "Install cancelled."
  refute_contains "$output" "full-readiness-report"
}

@test "install planning still renders readiness report" {
  COMMAND=install
  ASSUME_YES=0

  generate_readiness_status() { printf 'generated-readiness\n'; }
  tui_show_install_plan() { printf 'install-plan\n'; }
  render_readiness_report() { printf 'full-readiness-report\n'; }
  tui_confirm() { printf 'unexpected-confirm\n'; }

  run module_20_plan

  [ "$status" -eq 0 ]
  assert_contains "$output" "generated-readiness"
  assert_contains "$output" "install-plan"
  assert_contains "$output" "full-readiness-report"
  refute_contains "$output" "unexpected-confirm"
}

step_table_failure_policy() {
  local wanted_step_id="$1"
  local raw row step_id label function_name predicate failure_policy description
  local -a rows=()
  mapfile -t rows < <(sed -n '/^declare -ag INSTALL_STEP_TABLE=(/,/^)/p' "$ROOT_DIR/install.sh" | sed '1d;$d')
  for raw in "${rows[@]}"; do
    raw="${raw#"${raw%%[![:space:]]*}"}"
    eval "row=${raw}"
    IFS=$'\t' read -r step_id label function_name predicate failure_policy description <<<"$row"
    if [[ "$step_id" == "$wanted_step_id" ]]; then
      printf '%s\n' "$failure_policy"
      return 0
    fi
  done
  return 1
}

@test "installer step registry marks base fatal and optional package failures continuable" {
  assert_equal "fatal" "$(step_table_failure_policy base-setup)"
  assert_equal "continue" "$(step_table_failure_policy optional-packages)"
  assert_file_contains "$ROOT_DIR/install.sh" 'root_env+=("$optional_env=${!optional_env}")'
  refute_file_contains "$ROOT_DIR/install.sh" '"DISPLAY=${DISPLAY:-}"'
}

@test "base responsibility and managed config policy include critical rationale rows" {
  assert_tsv_row "$ROOT_DIR/config/base-responsibility.tsv" $'dnf\tbash-completion\tshell-tool\tinteractive Bash\tProvides command completions for the persistent Bash shell environment.'
  assert_tsv_row "$ROOT_DIR/config/base-responsibility.tsv" $'dnf\tbats\tdevelopment-tool\trepository regression suite\tKeeps the repository\'s Bats test suites runnable out of the box on the development-focused desktop.'
  assert_tsv_row "$ROOT_DIR/config/base-responsibility.tsv" $'dnf\tdnf5-plugins\tinstaller-bootstrap\tFedora source setup and installer reruns\tProvides the DNF5 COPR and config-manager commands used during source setup.'
  assert_tsv_row "$ROOT_DIR/config/base-responsibility.tsv" $'dnf\tnss-tools\tinstaller-bootstrap\tbrowser certificate trust\tProvides certutil for importing development CAs into Firefox-style browser profiles.'
  assert_tsv_row "$ROOT_DIR/config/base-responsibility.tsv" $'dnf\tddcutil\tdms\texternal display brightness\tShips the i2c udev rules that grant the /dev/i2c-* access DMS\'s native DDC/CI brightness control needs, plus the debugging CLI.'
  assert_tsv_row "$ROOT_DIR/config/base-responsibility.tsv" $'dnf\tpavucontrol\tdefault-app\taudio mixer\tProvides a GUI mixer fallback for standalone Niri sessions.'
  assert_tsv_row "$ROOT_DIR/config/base-responsibility.tsv" $'dnf\tsatty\tdefault-app\tscreenshot annotation\tOpens every capture from the shipped screenshot keybinds in an annotation editor (arrows, shapes, text, blur, crop) before it is copied and saved.'
  assert_tsv_row "$ROOT_DIR/config/base-responsibility.tsv" $'source\tcopr:duxlabs/dux-repo\tdesktop-service\tDMS ecosystem and Qt theme\tProvides dux-qt-runtime, matugen, dux-search, Dux Greeter, and qt6ct-kde for the required base desktop.'
  assert_tsv_row "$ROOT_DIR/config/base-responsibility.tsv" $'action\tdms-greeter\tdesktop-service\tgraphical login\tInstalls DMS Greeter from COPR, ensures the greetd session config, grants the greeter user read access to the target user\'s DMS theme state, routes greetd login auth through password-auth so the login password unlocks the keyring, and enables the fallback graphical login.'
  assert_tsv_row "$ROOT_DIR/config/base-responsibility.tsv" $'action\tdesktop-cursor-theme\ttheme-font\tNiri and graphical applications\tInstalls the pinned cursor theme selected by the managed Niri and desktop environment defaults.'
  assert_tsv_row "$ROOT_DIR/config/base-responsibility.tsv" $'dnf\tpolicycoreutils-python-utils\tdesktop-service\tgraphical login\tProvides the SELinux policy tooling the DMS Greeter package scriptlets use for its binary and state-directory contexts.'
  assert_tsv_row "$ROOT_DIR/config/base-responsibility.tsv" $'dnf\tdms\tdms\tDMS shell\tInstalls the DMS (Dux Shell) desktop shell started by the dms.service user unit under the Niri session.'
  assert_tsv_row "$ROOT_DIR/config/base-responsibility.tsv" $'source\tcopr:scottames/ghostty\tdefault-app\tGhostty\tProvides the Ghostty package used as the default terminal.'
  assert_file_contains "$ROOT_DIR/config/managed-config.tsv" $'~/.config/ghostty/themes/dankcolors\tseed-if-missing\tpreserve'
  assert_file_contains "$ROOT_DIR/config/managed-config.tsv" $'~/.config/niri/dms/colors.kdl\tseed-if-missing\tpreserve\ttemplates/niri/dms-colors.kdl'
  assert_file_contains "$ROOT_DIR/config/managed-config.tsv" $'~/.config/dms/settings.json\tseed-if-missing\tpreserve\t-\tdms'
  assert_file_contains "$ROOT_DIR/config/managed-config.tsv" $'~/.local/state/dms/session.json\tseed-if-missing\tpreserve\t-\tdms'
  assert_file_contains "$ROOT_DIR/config/managed-config.tsv" $'~/.config/dms/themes/catppuccin/theme.json\tfirst-run\tregenerate\t'
}

@test "managed config conflicts and base rationale are generated in plan" {
  TARGET_HOME="$TEST_ROOT/home"
  mkdir -p "$TARGET_HOME/.config/ghostty"
  printf 'existing defaults\n' >"$TARGET_HOME/.config/ghostty/zz-defaults"

  ZZ_TEST_CONFLICT_PREVIEW=1
  build_test_plan

  assert_file_contains "$PLAN_DIR/files/config-conflicts.tsv" "~/.config/ghostty/zz-defaults"
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'flatpak\torg.gtk.Gtk3theme.adw-gtk3\tbase-source-flathub\ttheme-font'
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'source\tcopr:duxlabs/dux-repo\tbase-login-manager\tdesktop-service'
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'action\tdms-greeter\tbase-login-manager\tdesktop-service'
  assert_file_contains "$PLAN_DIR/base-rationale.tsv" $'dnf\tdms\tbase-dms\tdms'
  assert_file_contains "$PLAN_DIR/files/managed-config-policy.tsv" $'~/.bashrc\tseed-if-missing\tpreserve\tshell'
  assert_file_contains "$PLAN_DIR/files/managed-config-policy.tsv" $'~/.config/ghostty/themes/dankcolors\tseed-if-missing\tpreserve\tghostty'
  assert_file_contains "$PLAN_DIR/files/managed-config-policy.tsv" $'~/.config/dms/settings.json\tseed-if-missing\tpreserve\tdms'
  assert_file_contains "$PLAN_DIR/files/managed-config-policy.tsv" $'~/.config/dms/themes/catppuccin/theme.json\tfirst-run\tregenerate\tdms'
}

@test "readiness treats handled backup-before-link conflicts as informational" {
  TARGET_HOME="$TEST_ROOT/home"
  mkdir -p "$TARGET_HOME/.config/ghostty"
  printf 'existing defaults\n' >"$TARGET_HOME/.config/ghostty/zz-defaults"

  ZZ_TEST_CONFLICT_PREVIEW=1
  build_test_plan
  run_without_bats_debug_trap generate_readiness_status

  assert_file_contains "$(readiness_file)" $'config-conflict\t~/.config/ghostty/zz-defaults\tplanned-backup\tinfo\tghostty:backup-before-link'
  refute_file_contains "$(readiness_file)" $'config-conflict\t~/.config/ghostty/zz-defaults\tconflict\twarn'
}

@test "readiness grades session-bound wanted units by their wants symlink, never fatal" {
  TARGET_HOME="$TEST_ROOT/wants-home"
  mkdir -p "$TARGET_HOME"
  build_test_plan
  # Synthetic units keep the real host's global DMS binding out of this test.
  printf 'zz-test-session.service\tzz-test-shell.service\n' > "$PLAN_DIR/services/user-wants.tsv"
  DRY_RUN=0
  COMMAND=doctor

  # The binding is applied at first login, so its absence is a warning on a
  # healthy pre-first-login system; a system-scope is-enabled would report
  # the user unit missing and had graded it fatal.
  run_without_bats_debug_trap readiness_reset
  run_without_bats_debug_trap readiness_generate_services
  assert_file_contains "$(readiness_file)" $'service\tzz-test-shell.service\tmissing\twarn\twanted by zz-test-session.service'
  refute_file_contains "$(readiness_file)" $'service\tzz-test-shell.service\tmissing\tfatal'

  mkdir -p "$TARGET_HOME/.config/systemd/user/zz-test-session.service.wants"
  ln -sfn /usr/lib/systemd/user/zz-test-shell.service \
    "$TARGET_HOME/.config/systemd/user/zz-test-session.service.wants/zz-test-shell.service"
  run_without_bats_debug_trap readiness_reset
  run_without_bats_debug_trap readiness_generate_services
  assert_file_contains "$(readiness_file)" $'service\tzz-test-shell.service\tbound\tinfo\twanted by zz-test-session.service'
}

@test "readiness grades user units in user and global scope, never fatal" {
  build_test_plan
  DRY_RUN=0
  COMMAND=doctor
  systemctl() {
    case "$1 $2" in
      "--user is-enabled") return 1 ;;
      "--global is-enabled") [[ "$3" == "dsearch.service" ]] ;;
      "is-enabled "*|"is-active "*) return 0 ;;
      *) return 1 ;;
    esac
  }

  run_without_bats_debug_trap readiness_reset
  run_without_bats_debug_trap readiness_generate_services

  assert_file_contains "$(readiness_file)" $'service\tdsearch.service\tenabled\tinfo\tuser unit'
  assert_file_contains "$(readiness_file)" $'service\tapp-com.mitchellh.ghostty.service\tmissing\twarn\tuser unit'
  refute_file_contains "$(readiness_file)" $'service\tapp-com.mitchellh.ghostty.service\tmissing\tfatal'
  assert_file_contains "$(readiness_file)" $'service\tNetworkManager\tenabled-active\tinfo'
}

@test "readiness does not flag greetd running the managed DMS Greeter as a conflict" {
  build_test_plan
  DRY_RUN=0
  COMMAND=doctor
  systemctl() {
    [[ "$1" == "is-enabled" && "$2" == "greetd.service" ]]
  }

  dms_greetd_config_has_expected_session() { return 0; }
  run_without_bats_debug_trap readiness_reset
  run_without_bats_debug_trap readiness_generate_display_manager_conflicts
  refute_file_contains "$(readiness_file)" $'display-manager\tgreetd.service'

  dms_greetd_config_has_expected_session() { return 1; }
  run_without_bats_debug_trap readiness_reset
  run_without_bats_debug_trap readiness_generate_display_manager_conflicts
  assert_file_contains "$(readiness_file)" $'display-manager\tgreetd.service\tenabled\twarn'
}

@test "readiness finds portal binaries on PATH or in libexec" {
  local fake_bin="$TEST_ROOT/portal-bin"
  mkdir -p "$fake_bin"
  printf '#!/usr/bin/env bash\n' >"$fake_bin/xdg-desktop-portal-fake"
  chmod +x "$fake_bin/xdg-desktop-portal-fake"

  PATH="$fake_bin:$PATH" run readiness_status_for_portal_binary xdg-desktop-portal-fake
  assert_equal "present" "$output"

  run readiness_status_for_portal_binary xdg-desktop-portal-absent-zz
  assert_equal "missing" "$output"

  if [[ -x /usr/libexec/xdg-desktop-portal ]]; then
    run readiness_status_for_portal_binary xdg-desktop-portal
    assert_equal "present" "$output"
  fi
}

@test "doctor accepts globally enabled user services" {
  systemctl() {
    if [[ "$1" == "--user" && "$2" == "is-enabled" ]]; then
      return 1
    fi
    [[ "$1" == "--global" && "$2" == "is-enabled" && "$3" == "app-com.mitchellh.ghostty.service" ]]
  }

  run doctor_check_user_enabled app-com.mitchellh.ghostty.service

  [ "$status" -eq 0 ]
  assert_contains "$output" "user service enabled app-com.mitchellh.ghostty.service"
}

@test "doctor warns about failed system units without failing" {
  build_test_plan
  COMMAND=doctor
  DRY_RUN=0

  doctor_check_command() {
    printf '[ok] command %s\n' "$1"
  }
  doctor_check_file() {
    printf '[ok] file %s\n' "$1"
  }
  doctor_check_contains() {
    printf '[ok] %s contains %s\n' "$1" "$2"
  }
  doctor_check_dir_has_files() {
    printf '[ok] directory %s has %s\n' "$1" "$2"
  }
  doctor_check_user_enabled() {
    return 0
  }
  detect_enabled_display_manager() {
    printf 'gdm.service\n'
  }
  systemctl() {
    if [[ "$1" == "list-units" ]]; then
      printf 'foomaticrip-upgrade.service loaded failed failed Allowing already installed printers\n'
      return 0
    fi
    [[ "$1" == "is-enabled" ]]
  }
  run_cmd_as_root() {
    return 0
  }

  capture_without_bats_debug_trap output status module_90_doctor

  [ "$status" -eq 0 ]
  assert_contains "$output" "[warn] failed system units detected"
  assert_contains "$output" "foomaticrip-upgrade.service"
  assert_contains "$output" "Doctor completed with no fatal readiness failures."
}

@test "doctor accepts an enabled sshd only when password logins are off" {
  systemctl() {
    [[ "$1" == "is-enabled" && "$2" == "sshd.service" ]]
  }
  sudo() {
    "$@"
  }
  sshd() {
    printf 'port 22\nPasswordAuthentication yes\nKbdInteractiveAuthentication yes\n'
  }

  run doctor_check_sshd
  [ "$status" -eq 0 ]
  assert_contains "$output" "[warn] sshd.service is enabled and accepts password logins"
  assert_contains "$output" "zz ssh setup"
  assert_contains "$output" "systemctl disable --now sshd.service"

  # OpenSSH 10.x dumps CamelCase keywords, 9.x lowercase; both count.
  sshd() {
    printf 'port 22\nPasswordAuthentication no\nKbdInteractiveAuthentication no\n'
  }
  run doctor_check_sshd
  [ "$status" -eq 0 ]
  assert_contains "$output" "[ok] sshd.service is enabled with password logins off"

  sshd() {
    printf 'passwordauthentication no\nkbdinteractiveauthentication no\n'
  }
  run doctor_check_sshd
  [ "$status" -eq 0 ]
  assert_contains "$output" "[ok] sshd.service is enabled with password logins off"

  # One restriction alone still leaves a password path open.
  sshd() {
    printf 'passwordauthentication no\nkbdinteractiveauthentication yes\n'
  }
  run doctor_check_sshd
  [ "$status" -eq 0 ]
  assert_contains "$output" "[warn] sshd.service is enabled and accepts password logins"

  sshd() {
    return 1
  }
  run doctor_check_sshd
  [ "$status" -eq 0 ]
  assert_contains "$output" "[warn] sshd.service is enabled; could not read its effective configuration"

  systemctl() {
    return 1
  }
  run doctor_check_sshd
  [ "$status" -eq 0 ]
  assert_contains "$output" "[ok] sshd.service not enabled"
}

@test "doctor warns when a brew upgrade dropped netwatch capture privileges" {
  build_test_plan
  BREW_PREFIX="$TEST_ROOT/linuxbrew"
  mkdir -p "$BREW_PREFIX/bin"

  run doctor_check_netwatch_capture
  [ "$status" -eq 0 ]
  refute_contains "$output" "netwatch"

  touch "$BREW_PREFIX/bin/netwatch"
  netwatch_capture_granted() { return 1; }
  run doctor_check_netwatch_capture
  [ "$status" -eq 0 ]
  assert_contains "$output" "[warn] netwatch lacks its capture privileges"
  assert_contains "$output" "zz update brew"

  netwatch_capture_granted() { return 0; }
  run doctor_check_netwatch_capture
  [ "$status" -eq 0 ]
  assert_contains "$output" "[ok] netwatch has capture privileges for the netwatch group"
}

@test "doctor reports docker group membership against the Sudoless Docker selection" {
  build_test_plan "dev=docker"
  TARGET_USER=zz-tester
  id() {
    printf 'zz-tester wheel docker\n'
  }

  run doctor_check_docker_group
  [ "$status" -eq 0 ]
  assert_contains "$output" "[warn] zz-tester is in the docker group"
  assert_contains "$output" "gpasswd -d zz-tester docker"

  build_test_plan "dev=docker-sudoless"
  run doctor_check_docker_group
  [ "$status" -eq 0 ]
  assert_contains "$output" "[ok] zz-tester is in the docker group (dev/docker-sudoless selected)"

  id() {
    printf 'zz-tester wheel\n'
  }
  run doctor_check_docker_group
  [ "$status" -eq 0 ]
  refute_contains "$output" "docker group"
}

@test "doctor infers the portal service from a selected backend" {
  native_plan="$TEST_ROOT/native.pkgs"
  printf 'xdg-desktop-portal-gtk\n' >"$native_plan"

  run doctor_portal_planned "$native_plan"

  [ "$status" -eq 0 ]
}

@test "doctor fails when planned Niri desktop readiness is missing" {
  build_test_plan
  COMMAND=doctor
  DRY_RUN=0

  doctor_check_command() {
    if [[ "$1" == "niri" ]]; then
      printf '[warn] missing command %s\n' "$1"
      return 1
    fi
    command -v "$1" >/dev/null 2>&1
  }
  doctor_check_file() {
    if [[ "$1" == "/usr/share/wayland-sessions/niri.desktop" ]]; then
      printf '[warn] missing file %s\n' "$1"
      return 1
    fi
    [[ -f "$1" ]]
  }
  systemctl() {
    [[ "$1" == "is-enabled" && "$2" != "greetd" ]]
  }
  detect_enabled_display_manager() {
    return 1
  }
  run_cmd_as_root() {
    return 0
  }

  capture_without_bats_debug_trap output status module_90_doctor

  [ "$status" -ne 0 ]
  assert_contains "$output" "missing command niri"
  assert_contains "$output" "missing file /usr/share/wayland-sessions/niri.desktop"
  assert_contains "$output" "service not enabled greetd"
  assert_contains "$output" "Fatal desktop readiness checks failed"
}

@test "doctor accepts an existing display manager when DMS Greeter is planned" {
  build_test_plan
  COMMAND=doctor
  DRY_RUN=0

  output="$({
    doctor_check_command() {
      printf '[ok] command %s\n' "$1"
    }
    doctor_check_file() {
      printf '[ok] file %s\n' "$1"
    }
    doctor_check_contains() {
      printf '[ok] %s contains %s\n' "$1" "$2"
    }
    doctor_check_dir_has_files() {
      printf '[ok] directory %s has %s\n' "$1" "$2"
    }
    detect_enabled_display_manager() {
      printf 'gdm.service\n'
    }
    systemctl() {
      [[ "$1" == "is-enabled" && "$2" != "greetd" ]]
    }
    run_cmd_as_root() {
      printf 'cmd:%s\n' "$*"
    }
    module_90_doctor
  } 2>&1)"

  assert_contains "$output" "[ok] existing display manager gdm.service"
  assert_contains "$output" "[ok] file $TARGET_HOME/.config/niri/config.kdl"
  assert_contains "$output" "[ok] file $ROOT_DIR/dotfiles/niri/.config/niri/defaults.kdl"
  assert_contains "$output" "[ok] file $ROOT_DIR/dotfiles/niri/.config/niri/cfg/autostart.kdl"
  assert_contains "$output" "[ok] file /usr/lib/environment.d/10-zz-desktop.conf"
  refute_contains "$output" "service not enabled greetd"
  refute_contains "$output" "Fatal desktop readiness checks failed"
  assert_contains "$output" "Reboot, open your display manager, and choose the Niri session."
}

@test "doctor accepts skipped pre-existing greetd display manager" {
  build_test_plan
  COMMAND=doctor
  DRY_RUN=0
  record_system_skip action dms-greeter "existing display manager: greetd.service"

  output="$({
    doctor_check_command() {
      if [[ "$1" == dms-greeter* ]]; then
        printf '[warn] missing command %s\n' "$1"
        return 1
      fi
      printf '[ok] command %s\n' "$1"
    }
    doctor_check_file() {
      printf '[ok] file %s\n' "$1"
    }
    doctor_check_contains() {
      printf '[ok] %s contains %s\n' "$1" "$2"
    }
    doctor_check_dir_has_files() {
      printf '[ok] directory %s has %s\n' "$1" "$2"
    }
    detect_enabled_display_manager() {
      printf 'greetd.service\n'
    }
    systemctl() {
      [[ "$1" == "is-enabled" && "$2" == "greetd" ]]
    }
    run_cmd_as_root() {
      printf 'cmd:%s\n' "$*"
    }
    module_90_doctor
  } 2>&1)"

  assert_contains "$output" "[ok] existing display manager greetd.service"
  refute_contains "$output" "missing command dms-greeter"
  refute_contains "$output" "Fatal desktop readiness checks failed"
  assert_contains "$output" "Reboot, open your display manager, and choose the Niri session."
}

@test "doctor fails when managed greetd config does not use DMS Greeter" {
  build_test_plan
  COMMAND=doctor
  DRY_RUN=0
  DMS_GREETD_CONFIG="$TEST_ROOT/greetd-config.toml"
  printf '[default_session]\ncommand = "agreety --cmd niri" # not dms-greeter\nuser = "greeter"\n' >"$DMS_GREETD_CONFIG"

  set +e
  output="$({
    command() {
      if [[ "$1" == "-v" ]]; then
        return 0
      fi
      builtin command "$@"
    }
    doctor_check_command() {
      printf '[ok] command %s\n' "$1"
    }
    doctor_check_file() {
      printf '[ok] file %s\n' "$1"
    }
    doctor_check_contains() {
      printf '[ok] %s contains %s\n' "$1" "$2"
    }
    doctor_check_dir_has_files() {
      printf '[ok] directory %s has %s\n' "$1" "$2"
    }
    detect_enabled_display_manager() {
      printf 'greetd.service\n'
    }
    systemctl() {
      [[ "$1" == "is-enabled" ]]
    }
    run_cmd_as_root() {
      printf 'cmd:%s\n' "$*"
    }
    module_90_doctor
  } 2>&1)"
  status=$?
  set -e

  [ "$status" -ne 0 ]
  assert_contains "$output" "$DMS_GREETD_CONFIG does not configure the expected DMS Greeter default session"
  assert_contains "$output" "Fatal desktop readiness checks failed"
}

@test "doctor greeter setup passes on a managed greetd config and warns on sync state" {
  DMS_GREETD_CONFIG="$TEST_ROOT/greetd-config.toml"
  printf '[default_session]\ncommand = "/usr/bin/dms-greeter --command niri"\nuser = "greeter"\n' >"$DMS_GREETD_CONFIG"
  DMS_GREETD_PAM="$TEST_ROOT/greetd-pam"
  printf 'auth       substack    system-auth\n' >"$DMS_GREETD_PAM"
  doctor_check_command() { return 0; }
  doctor_check_file() {
    printf '[ok] file %s\n' "$1"
  }

  run doctor_check_dms_greeter_setup

  [ "$status" -eq 0 ]
  assert_contains "$output" "/var/cache/dms-greeter/settings.json"
  assert_contains "$output" "/var/cache/dms-greeter/colors.json"
  assert_contains "$output" "[warn] $DMS_GREETD_PAM authenticates through system-auth"

  printf 'auth       substack    password-auth\n' >"$DMS_GREETD_PAM"
  run doctor_check_dms_greeter_setup

  [ "$status" -eq 0 ]
  assert_contains "$output" "[ok] $DMS_GREETD_PAM authenticates without fingerprint"
}

@test "doctor verifies the terminal preference the defaults write" {
  build_test_plan
  COMMAND=doctor
  DRY_RUN=0
  ensure_state_dirs
  run_without_bats_debug_trap configure_xdg_terminal_defaults
  assert_file_line "$TARGET_HOME/.config/xdg-terminals.list" "com.mitchellh.ghostty.desktop"

  doctor_check_command() {
    printf '[ok] command %s\n' "$1"
  }
  doctor_check_file() {
    printf '[ok] file %s\n' "$1"
  }
  doctor_check_dir_has_files() {
    printf '[ok] directory %s has %s\n' "$1" "$2"
  }
  doctor_check_user_enabled() {
    return 0
  }
  detect_enabled_display_manager() {
    printf 'gdm.service\n'
  }
  systemctl() {
    if [[ "$1" == "list-units" ]]; then
      return 0
    fi
    [[ "$1" == "is-enabled" ]]
  }
  run_cmd_as_root() {
    return 0
  }

  capture_without_bats_debug_trap output status module_90_doctor

  assert_contains "$output" "[ok] $TARGET_HOME/.config/xdg-terminals.list contains com.mitchellh.ghostty.desktop"
}
