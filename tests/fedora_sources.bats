#!/usr/bin/env bats

load "helpers/common"

setup() {
  setup_test_env
  source_core
  source_modules
}

@test "Terra serves only the packages ZZ installs from it" {
  DRY_RUN=0
  fedora_repo_enabled() {
    return 0
  }
  run_cmd_as_root() {
    printf 'root:%s\n' "$*"
  }
  rpm() {
    [[ "$*" == "-E %fedora" ]] && printf '%s\n' "$MINIMUM_FEDORA_RELEASE"
  }

  run fedora_enable_sources terra

  [ "$status" -eq 0 ]
  # Enabling Terra must leave the repository's shipped package and metadata
  # signature verification untouched.
  [[ "$output" != *"repo_gpgcheck="* ]]
  assert_contains "$output" "root:dnf config-manager setopt terra.includepkgs=terra-release,terra-gpg-keys,satty,starship,t3code,zed,zed-cli"
}

@test "RPM Fusion cannot replace the vendor Discord RPM" {
  DRY_RUN=0
  fedora_repo_enabled() {
    return 0
  }
  run_cmd_as_root() {
    printf 'root:%s\n' "$*"
  }
  rpm() {
    [[ "$*" == "-E %fedora" ]] && printf '%s\n' "$MINIMUM_FEDORA_RELEASE"
  }

  run fedora_enable_sources rpmfusion-nonfree

  [ "$status" -eq 0 ]
  assert_contains "$output" "root:dnf config-manager setopt rpmfusion-nonfree.excludepkgs=discord"
  assert_contains "$output" "root:dnf config-manager setopt rpmfusion-nonfree-updates.excludepkgs=discord"
}

@test "dux-repo COPR and dependency aliases cannot replace the COPR Ghostty" {
  DRY_RUN=0
  fedora_repo_enabled() {
    return 1
  }
  dnf() {
    [[ "$*" == "repolist --enabled" ]] || return 1
    printf '%s\n' \
      'repo id repo name' \
      'copr:copr.fedorainfracloud.org:duxlabs:dux-repo direct' \
      'coprdep:copr.fedorainfracloud.org:duxlabs:dux-repo dependency' \
      'coprdep:copr.fedorainfracloud.org:someone:else unrelated'
  }
  run_cmd_as_root() {
    printf 'root:%s\n' "$*"
  }
  rpm() {
    [[ "$*" == "-E %fedora" ]] && printf '%s\n' "$MINIMUM_FEDORA_RELEASE"
  }

  run fedora_enable_sources "copr:duxlabs/dux-repo"

  [ "$status" -eq 0 ]
  assert_contains "$output" "root:dnf copr enable -y duxlabs/dux-repo"
  assert_contains "$output" "root:dnf config-manager setopt copr:copr.fedorainfracloud.org:duxlabs:dux-repo.excludepkgs=ghostty*,libghostty-vt*"
  assert_contains "$output" "root:dnf config-manager setopt coprdep:copr.fedorainfracloud.org:duxlabs:dux-repo.excludepkgs=ghostty*,libghostty-vt*"
  refute_contains "$output" "someone:else.excludepkgs"
}

@test "DMS COPR enables without extra repository options" {
  DRY_RUN=0
  fedora_repo_enabled() {
    return 1
  }
  run_cmd_as_root() {
    printf 'root:%s\n' "$*"
  }
  rpm() {
    [[ "$*" == "-E %fedora" ]] && printf '%s\n' "$MINIMUM_FEDORA_RELEASE"
  }

  run fedora_enable_sources "copr:duxlabs/dms"

  [ "$status" -eq 0 ]
  assert_contains "$output" "root:dnf copr enable -y duxlabs/dms"
  refute_contains "$output" "excludepkgs"
}

@test "COPR enablement is skipped when dnf lists the exact enabled repo id" {
  DRY_RUN=0
  dnf() {
    [[ "$*" == "repolist --enabled" ]] || return 1
    printf '%s\n' \
      'repo id repo name' \
      'copr:copr.fedorainfracloud.org:lihaohong:yazi Copr repo for yazi owned by lihaohong' \
      'fedora Fedora 44 - x86_64'
  }
  run_cmd_as_root() {
    printf 'root:%s\n' "$*"
  }
  rpm() {
    [[ "$*" == "-E %fedora" ]] && printf '%s\n' "$MINIMUM_FEDORA_RELEASE"
  }

  run fedora_enable_sources "copr:lihaohong/yazi"

  [ "$status" -eq 0 ]
  refute_contains "$output" "dnf copr enable"
}

@test "COPR enablement runs when dnf lists no enabled repo for the project" {
  DRY_RUN=0
  dnf() {
    [[ "$*" == "repolist --enabled" ]] || return 1
    printf '%s\n' \
      'repo id repo name' \
      'fedora Fedora 44 - x86_64' \
      'updates Fedora 44 - x86_64 - Updates'
  }
  run_cmd_as_root() {
    printf 'root:%s\n' "$*"
  }
  rpm() {
    [[ "$*" == "-E %fedora" ]] && printf '%s\n' "$MINIMUM_FEDORA_RELEASE"
  }

  run fedora_enable_sources "copr:lihaohong/yazi"

  [ "$status" -eq 0 ]
  assert_contains "$output" "root:dnf copr enable -y lihaohong/yazi"
}

@test "group COPR enablement is skipped when dnf lists its group_ repo id" {
  DRY_RUN=0
  dnf() {
    [[ "$*" == "repolist --enabled" ]] || return 1
    printf '%s\n' \
      'repo id repo name' \
      'copr:copr.fedorainfracloud.org:group_lgse:strata Copr repo for strata owned by @lgse'
  }
  run_cmd_as_root() {
    printf 'root:%s\n' "$*"
  }
  rpm() {
    [[ "$*" == "-E %fedora" ]] && printf '%s\n' "$MINIMUM_FEDORA_RELEASE"
  }

  run fedora_enable_sources "copr:@lgse/strata"

  [ "$status" -eq 0 ]
  refute_contains "$output" "dnf copr enable"
}

@test "COPR repo id that only shares a prefix does not count as enabled" {
  dnf() {
    [[ "$*" == "repolist --enabled" ]] || return 1
    printf '%s\n' \
      'repo id repo name' \
      'copr:copr.fedorainfracloud.org:lihaohong:yazi-git Copr repo for yazi-git owned by lihaohong' \
      'coprdep:copr.fedorainfracloud.org:lihaohong:yazi dependency alias'
  }

  run fedora_repo_enabled "copr:lihaohong/yazi"

  [ "$status" -ne 0 ]
}

@test "dnf5 repolist header row never matches a COPR repo id" {
  dnf() {
    [[ "$*" == "repolist --enabled" ]] || return 1
    printf '%s\n' 'repo id repo name'
  }

  run fedora_repo_enabled "copr:lihaohong/yazi"

  [ "$status" -ne 0 ]
}
