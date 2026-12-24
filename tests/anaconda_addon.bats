#!/usr/bin/env bats
# zz-test-tags: smoke

load "helpers/common"

setup() {
  setup_test_env
}

@test "Anaconda GUI and TUI require user creation even when root is configured" {
  # shellcheck source=../lib/common.sh
  source "$ROOT_DIR/lib/common.sh"
  run env ZZ_REPO_ROOT="$ROOT_DIR" "$SYSTEM_PYTHON" - <<'PY'
import configparser
import importlib.util
import os
import sys
import types
from pathlib import Path

repo = Path(os.environ["ZZ_REPO_ROOT"])
config = configparser.ConfigParser()
config.read(repo / "iso/anaconda-addon-data/conf.d/100-zz-fedora.conf")
hidden = config["User Interface"]["hidden_spokes"].split()
assert "UserSpoke" in hidden
assert "ZZUserSpoke" not in hidden
assert "PasswordSpoke" not in hidden

for mode in ("gui", "tui"):
    # Anaconda considers user creation optional when root is configured.
    upstream = types.ModuleType(f"pyanaconda.ui.{mode}.spokes.user")
    class UserSpoke:
        mandatory = False
        completed = False
    upstream.UserSpoke = UserSpoke
    sys.modules[upstream.__name__] = upstream

    path = repo / f"iso/anaconda-addon/org_zz_fedora/{mode}/spokes/user.py"
    spec = importlib.util.spec_from_file_location(f"zz_{mode}_user", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    assert module.__all__ == ["ZZUserSpoke"]
    assert issubclass(module.ZZUserSpoke, UserSpoke)
    spoke = module.ZZUserSpoke()
    assert spoke.mandatory and not spoke.completed
    # Keep Anaconda's completion state: a created user satisfies the gate,
    # and removing that user blocks installation again.
    UserSpoke.completed = True
    assert spoke.mandatory and spoke.completed
    UserSpoke.completed = False
    assert spoke.mandatory and not spoke.completed
PY

  [ "$status" -eq 0 ]
}

@test "Anaconda GUI and TUI profile controls update and persist selections" {
  run python3 "$ROOT_DIR/tests/support/anaconda_profile_controls.py"

  [ "$status" -eq 0 ]
}

@test "Anaconda selection state is atomic, private, and filters invalid choices" {
  run env ZZ_REPO_ROOT="$ROOT_DIR" ZZ_TEST_ROOT="$TEST_ROOT" python3 - <<'PY'
import importlib.util
import os
import stat
import sys
import types
from pathlib import Path

repo = Path(os.environ["ZZ_REPO_ROOT"])
state = Path(os.environ["ZZ_TEST_ROOT"]) / "run/zz-fedora/install-selected"
package = types.ModuleType("org_zz_fedora")
package.__path__ = []
constants = types.ModuleType("org_zz_fedora.constants")
constants.CATEGORY_ORDER = (
    "browsers",
    "desktop",
    "ai",
    "dev",
    "dotnet",
    "office",
    "gaming",
    "media",
    "utilities",
)
constants.DEFAULT_DESKTOP_APP_PROFILE = "full"
constants.DESKTOP_APP_PROFILES = ("full", "minimal")
constants.SELECTION_FILE = str(state)
sys.modules["org_zz_fedora"] = package
sys.modules["org_zz_fedora.constants"] = constants

path = repo / "iso/anaconda-addon/org_zz_fedora/selection.py"
spec = importlib.util.spec_from_file_location("zz_fedora_selection_test", path)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
module.REMOTE_RUNTIME_ROOT = Path(os.environ["ZZ_TEST_ROOT"]) / "no-remote-runtime"
module.INSTALL_REPO_ROOT = Path(os.environ["ZZ_TEST_ROOT"]) / "no-install-repo"
module.PACKAGE_ROOT = repo
module.SOURCE_TREE_ROOT = repo
profile_file = Path(os.environ["ZZ_TEST_ROOT"]) / "desktop-app-profile"
module.INSTALLER_DESKTOP_APP_PROFILE_FILE = profile_file

categories = module.read_categories()
defaults = module.default_selections(categories)
assert defaults["browsers"] == ["firefox"]
# dev/docker-sudoless is a root-equivalent grant and stays opt-in.
OPT_IN = {"docker-sudoless"}
for category in categories:
    if category.id != "browsers":
        assert defaults[category.id] == [
            choice.id for choice in category.choices if choice.id not in OPT_IN
        ]
dev_choices = next(c for c in categories if c.id == "dev").choices
assert "docker-sudoless" in [choice.id for choice in dev_choices]
# A nested choice names its parent and is listed right after it.
dev_ids = [choice.id for choice in dev_choices]
assert next(c for c in dev_choices if c.id == "docker-sudoless").parent == "docker"
assert dev_ids.index("docker-sudoless") == dev_ids.index("docker") + 1
assert all(not c.parent for c in dev_choices if c.id == "docker")
# Selecting only the child completes the selection with its parent.
assert module.with_parent_choices(categories, {"dev": ["docker-sudoless"]})["dev"] == ["docker", "docker-sudoless"]
minimal_defaults = module.default_selections(categories, "minimal")
assert minimal_defaults["desktop"] == []
assert minimal_defaults["browsers"] == ["firefox"]
assert minimal_defaults["dev"] == defaults["dev"]

profile_file.write_text("minimal\n")
enabled, profile, selections, preferred = module.read_state(categories)
assert not enabled
assert profile == "minimal"
assert selections["desktop"] == []
assert preferred == ""
profile_file.write_text("not-valid\n")
assert module.installer_default_desktop_app_profile() == "full"
profile_file.write_text("minimal\n")

module.write_state(
    True,
    "minimal",
    {"browsers": ["firefox", "not-valid"], "dev": ["docker"]},
    "not-valid",
)
assert stat.S_IMODE(state.stat().st_mode) == 0o600
text = state.read_text()
assert "desktop_app_profile=minimal" in text
assert "select.browsers=firefox" in text
assert "select.dev=docker" in text
assert "not-valid" not in text
enabled, profile, selections, preferred = module.read_state(categories)
assert enabled
assert profile == "minimal"
assert selections["browsers"] == ["firefox"]
assert selections["dev"] == ["docker"]
assert selections["desktop"] == []
assert preferred == ""

# Persisting a nested choice alone stores and reads back its parent too.
module.write_state(True, "full", {"dev": ["docker-sudoless"]}, "")
assert "select.dev=docker,docker-sudoless" in state.read_text()
enabled, profile, selections, preferred = module.read_state(categories)
assert selections["dev"] == ["docker", "docker-sudoless"]
state.write_text("selected=1\ndesktop_app_profile=full\nselect.dev=docker-sudoless\npreferred_browser=\n")
enabled, profile, selections, preferred = module.read_state(categories)
assert selections["dev"] == ["docker", "docker-sudoless"]

try:
    module.write_state(True, "invalid", {}, "")
except ValueError as error:
    assert "Unsupported desktop app profile" in str(error)
else:
    raise AssertionError("invalid desktop app profile was accepted")
PY

  [ "$status" -eq 0 ]
}

@test "Anaconda choices prefer the refreshed remote runtime" {
  run env ZZ_REPO_ROOT="$ROOT_DIR" ZZ_TEST_ROOT="$TEST_ROOT" python3 - <<'PY'
import importlib.util
import os
import shutil
import sys
import types
from pathlib import Path

repo = Path(os.environ["ZZ_REPO_ROOT"])
root = Path(os.environ["ZZ_TEST_ROOT"])
remote_root = root / "run/zz-fedora/repository"
(remote_root / "catalog/units/browsers").mkdir(parents=True)
(remote_root / "catalog/units/new-tools").mkdir(parents=True)
(remote_root / "lib").mkdir(parents=True)
shutil.copy(repo / "lib/catalog.py", remote_root / "lib/catalog.py")
(remote_root / "catalog/units/browsers/new-browser.toml").write_text(
    'id = "browsers-new"\n'
    'description = "From the refreshed runtime"\n'
    "\n"
    "[choice]\n"
    'category = "browsers"\n'
    'id = "new-browser"\n'
    'label = "New browser"\n'
    "default = true\n"
    'description = "From the refreshed runtime"\n'
    "\n"
    "[[install]]\n"
    'backend = "dnf"\n'
    'packages = ["new-browser"]\n'
)
(remote_root / "catalog/units/new-tools/new-tool.toml").write_text(
    'id = "tools-new"\n'
    'description = "From a new remote catalog"\n'
    "\n"
    "[choice]\n"
    'category = "new-tools"\n'
    'id = "new-tool"\n'
    'label = "New tool"\n'
    "default = true\n"
    'description = "From a new remote catalog"\n'
    "\n"
    "[[install]]\n"
    'backend = "dnf"\n'
    'packages = ["new-tool"]\n'
)

package = types.ModuleType("org_zz_fedora")
package.__path__ = []
constants = types.ModuleType("org_zz_fedora.constants")
constants.CATEGORY_ORDER = ("browsers",)
constants.DEFAULT_DESKTOP_APP_PROFILE = "full"
constants.DESKTOP_APP_PROFILES = ("full", "minimal")
constants.SELECTION_FILE = str(root / "run/zz-fedora/install-selected")
sys.modules["org_zz_fedora"] = package
sys.modules["org_zz_fedora.constants"] = constants

path = repo / "iso/anaconda-addon/org_zz_fedora/selection.py"
spec = importlib.util.spec_from_file_location("zz_fedora_remote_selection_test", path)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
module.REMOTE_RUNTIME_ROOT = remote_root
module.INSTALL_REPO_ROOT = repo
module.PACKAGE_ROOT = repo
module.SOURCE_TREE_ROOT = repo

categories = module.read_categories()
assert [category.id for category in categories] == ["browsers", "new-tools"]
assert [choice.id for choice in categories[0].choices] == ["new-browser"]
assert categories[1].label == "New tools"
assert [choice.id for choice in categories[1].choices] == ["new-tool"]
PY

  [ "$status" -eq 0 ]
}

@test "Anaconda add-on keeps the hardware clock in UTC unless Windows is present" {
  run env ZZ_REPO_ROOT="$ROOT_DIR" python3 - <<'PY'
import importlib.util
import os
import sys
import types
from pathlib import Path


def fake(name, **attributes):
    module = types.ModuleType(name)
    module.__path__ = []
    vars(module).update(attributes)
    sys.modules[name] = module


class Service:
    def __init__(self, proxy):
        self.proxy = proxy

    def get_proxy(self, _object=None):
        return self.proxy


timezone = types.SimpleNamespace()
bootloader = types.SimpleNamespace()
waited = []
for package in (
    "pyanaconda",
    "pyanaconda.core",
    "pyanaconda.modules",
    "pyanaconda.modules.common",
    "pyanaconda.modules.common.constants",
):
    fake(package)
fake("pyanaconda.core.constants", THREAD_STORAGE="storage")
fake(
    "pyanaconda.core.threads",
    thread_manager=types.SimpleNamespace(wait=waited.append),
)
fake("pyanaconda.modules.common.constants.objects", BOOTLOADER="bootloader")
fake(
    "pyanaconda.modules.common.constants.services",
    STORAGE=Service(bootloader),
    TIMEZONE=Service(timezone),
)

path = Path(os.environ["ZZ_REPO_ROOT"]) / "iso/anaconda-addon/org_zz_fedora/runtime.py"
spec = importlib.util.spec_from_file_location("zz_fedora_clock_test", path)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


def configure(kickstarted, detect_windows):
    timezone.Kickstarted = kickstarted
    timezone.IsUTC = False
    bootloader.DetectWindows = detect_windows
    module.configure_hardware_clock()
    return timezone.IsUTC


def broken():
    raise RuntimeError("storage scan failed")


assert configure(False, lambda: False) is True
# The devices must be scanned before Windows can be found on them.
assert waited == ["storage"]
assert configure(False, lambda: True) is False
# A Kickstart that sets the timezone has already decided.
assert configure(True, lambda: False) is False
# A failed guess must not break the choices screen.
assert configure(False, broken) is False
PY

  [ "$status" -eq 0 ]
}

@test "Anaconda runtime refresh invokes the embedded loader with source proxy" {
  run env ZZ_REPO_ROOT="$ROOT_DIR" ZZ_TEST_ROOT="$TEST_ROOT" python3 - <<'PY'
import importlib.util
import os
from pathlib import Path

repo = Path(os.environ["ZZ_REPO_ROOT"])
root = Path(os.environ["ZZ_TEST_ROOT"])
runtime_dir = root / "run/zz-fedora/repository"
proxy_log = root / "proxy.log"
loader = root / "runtime-loader.sh"
loader.write_text(
    "#!/usr/bin/env bash\n"
    "set -Eeuo pipefail\n"
    "printf '%s\\n' \"${https_proxy:-}\" >\"$ZZ_TEST_PROXY_LOG\"\n"
    "mkdir -p \"$ZZ_TEST_RUNTIME_DIR/catalog/units\" \"$ZZ_TEST_RUNTIME_DIR/lib\"\n"
    "printf '#!/usr/bin/env bash\\n' >\"$ZZ_TEST_RUNTIME_DIR/install.sh\"\n"
    "chmod +x \"$ZZ_TEST_RUNTIME_DIR/install.sh\"\n"
    "printf 'catalog tool\\n' >\"$ZZ_TEST_RUNTIME_DIR/lib/catalog.py\"\n"
)
loader.chmod(0o755)

path = repo / "iso/anaconda-addon/org_zz_fedora/runtime.py"
spec = importlib.util.spec_from_file_location("zz_fedora_runtime_test", path)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
module.EMBEDDED_RUNTIME_LOADER = loader
module.REMOTE_RUNTIME_DIR = runtime_dir
os.environ["ZZ_TEST_PROXY_LOG"] = str(proxy_log)
os.environ["ZZ_TEST_RUNTIME_DIR"] = str(runtime_dir)

module.refresh_runtime("http://proxy.example:8080")
assert module.runtime_is_ready()
assert proxy_log.read_text().strip() == "http://proxy.example:8080"

proxy_log.unlink()
module.refresh_runtime("http://proxy.example:8080")
assert not proxy_log.exists()
module.refresh_runtime("http://proxy.example:8080", force=True)
assert proxy_log.read_text().strip() == "http://proxy.example:8080"
PY

  [ "$status" -eq 0 ]
}

@test "Anaconda runtime refresh reports the loader's failure reason" {
  run env ZZ_REPO_ROOT="$ROOT_DIR" ZZ_TEST_ROOT="$TEST_ROOT" python3 - <<'PY'
import importlib.util
import os
from pathlib import Path

repo = Path(os.environ["ZZ_REPO_ROOT"])
root = Path(os.environ["ZZ_TEST_ROOT"])
loader = root / "runtime-loader.sh"
loader.write_text(
    "#!/usr/bin/env bash\n"
    "printf 'zz-fedora-runtime: fetching main\\n' >&2\n"
    "printf 'zz-fedora-runtime: cannot connect to https://github.com/: "
    "check the network connection or the installation source proxy\\n' >&2\n"
    "exit 1\n"
)
loader.chmod(0o755)

path = repo / "iso/anaconda-addon/org_zz_fedora/runtime.py"
spec = importlib.util.spec_from_file_location("zz_fedora_runtime_offline_test", path)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
module.EMBEDDED_RUNTIME_LOADER = loader
module.REMOTE_RUNTIME_DIR = root / "run/zz-fedora/repository"

try:
    module.refresh_runtime("")
except RuntimeError as error:
    message = str(error)
else:
    raise AssertionError("refresh_runtime did not fail")

assert message.startswith("Could not refresh the latest choices: "), message
assert "cannot connect to https://github.com/" in message, message
assert "fetching main" not in message, message
assert not module.runtime_is_ready()
PY

  [ "$status" -eq 0 ]
}

@test "Anaconda installation task parses users and progress behavior" {
  run env ZZ_REPO_ROOT="$ROOT_DIR" ZZ_TEST_ROOT="$TEST_ROOT" python3 - <<'PY'
import importlib.util
import os
import sys
import types
from pathlib import Path

repo = Path(os.environ["ZZ_REPO_ROOT"])
root = Path(os.environ["ZZ_TEST_ROOT"]) / "sysroot"
(root / "etc").mkdir(parents=True)
(root / "etc/passwd").write_text(
    "root:x:0:0:root:/root:/bin/bash\n"
    "zztest:x:1000:1000:Test User:/home/zztest:/bin/bash\n"
)
(root / "etc/group").write_text("root:x:0:\nzztest:x:1000:\n")

task_module = types.ModuleType("pyanaconda.modules.common.task")
class Task:
    def __init__(self):
        self.progress = []
    def report_progress(self, message):
        self.progress.append(message)
task_module.Task = Task
sys.modules["pyanaconda"] = types.ModuleType("pyanaconda")
sys.modules["pyanaconda.modules"] = types.ModuleType("pyanaconda.modules")
sys.modules["pyanaconda.modules.common"] = types.ModuleType("pyanaconda.modules.common")
sys.modules["pyanaconda.modules.common.task"] = task_module

package = types.ModuleType("org_zz_fedora")
package.__path__ = []
constants = types.ModuleType("org_zz_fedora.constants")
constants.DEFAULT_DESKTOP_APP_PROFILE = "full"
constants.DESKTOP_APP_PROFILES = ("full", "minimal")
constants.SELECTION_FILE = str(root / "run/zz-fedora/install-selected")
sys.modules["org_zz_fedora"] = package
sys.modules["org_zz_fedora.constants"] = constants

path = repo / "iso/anaconda-addon/org_zz_fedora/service/installation.py"
spec = importlib.util.spec_from_file_location("zz_fedora_installation_test", path)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

task = module.ZZFedoraInstallationTask(root)
assert module.SOURCE_REPO_DIR == Path("/run/zz-fedora/repository")
assert module.REPOSITORY_URL == "https://github.com/bgmulinari/zz-fedora.git"
user = task._find_target_user()
assert user["name"] == "zztest"
assert task._target_path("etc/passwd") == root / "etc/passwd"
assert task._progress_detail_from_output("Dependencies resolved.") == "Resolved package dependencies"
assert task._progress_detail_from_output("irrelevant output") == ""
assert task._format_progress("done", "9", "9", "ZZ Fedora", "") == "ZZ Fedora complete"

runtime_dir = root / "run/zz-fedora/repository"
(runtime_dir / "config").mkdir(parents=True)
(runtime_dir / "config/iso-payload.conf").write_text(
    "format=1\n"
    "git_revision=0123456789abcdef\n"
    "remote_ref=main\n"
)
module.SOURCE_REPO_DIR = runtime_dir
remote_ref, revision = task._read_runtime_checkout()
assert remote_ref == "main"
assert revision == "0123456789abcdef"

git_commands = []
def fake_target_git(arguments, operation):
    git_commands.append((arguments, operation))
    if arguments[0] == "clone":
        (root / "home/zztest/.zz/.git").mkdir(parents=True)
task._run_target_git = fake_target_git
task._chown_tree = lambda *_args: None
task._clone_repo(Path("/home/zztest/.zz"), user, remote_ref, revision)
assert git_commands[0][0] == [
    "clone",
    "--filter=blob:none",
    "--depth",
    "1",
    "--branch",
    "main",
    module.REPOSITORY_URL,
    "/home/zztest/.zz",
]
assert git_commands[1][0] == [
    "-C",
    "/home/zztest/.zz",
    "reset",
    "--hard",
    "0123456789abcdef",
]

selection_lines = [
    "selected=1\n",
    "desktop_app_profile=minimal\n",
    "select.desktop=calculator\n",
    "preferred_browser=firefox\n",
]
profile = task._read_desktop_app_profile(selection_lines)
assert profile == "minimal"
assert task._read_desktop_app_profile(["selected=1\n"]) == "full"
try:
    task._read_desktop_app_profile(["desktop_app_profile=invalid\n"])
except RuntimeError as error:
    assert "Unsupported desktop app profile" in str(error)
else:
    raise AssertionError("invalid desktop app profile was accepted")

selection_config = root / "home/zztest/.config/zz-fedora/selections.conf"
task._write_selection_config(
    selection_lines,
    selection_config,
    user,
    profile,
)
selection_text = selection_config.read_text()
assert "desktop_app_profile=minimal\n" in selection_text
assert "select.desktop=calculator\n" in selection_text

task._write_runner_script(
    target_repo_dir=Path("/home/zztest/.zz"),
    state_dir=Path("/home/zztest/.local/state/zz-fedora"),
    cache_dir=Path("/home/zztest/.cache/zz-fedora"),
    config_dir=Path("/home/zztest/.config/zz-fedora"),
    log_dir=Path("/home/zztest/.local/state/zz-fedora/logs"),
    progress_file=Path(
        "/home/zztest/.local/state/zz-fedora/logs/install-progress.tsv"
    ),
    target_user="zztest",
    desktop_app_profile=profile,
)
runner_text = (root / module.RUN_SCRIPT_PATH).read_text()
assert "export DESKTOP_APP_PROFILE=minimal\n" in runner_text
assert '--desktop-app-profile "$DESKTOP_APP_PROFILE"' in runner_text
PY

  [ "$status" -eq 0 ]
}

@test "Fedora Anaconda add-on exposes always-enabled GUI and TUI selection spokes" {
  addon="$ROOT_DIR/iso/anaconda-addon/org_zz_fedora"

  assert_file_contains "$addon/constants.py" "ZZ_FEDORA_NAMESPACE"
  assert_file_contains "$addon/constants.py" '(*ADDONS_NAMESPACE, "ZZFedora")'
  assert_file_contains "$addon/constants.py" 'SELECTION_FILE = "/run/zz-fedora/install-selected"'
  assert_file_contains "$addon/constants.py" 'DEFAULT_DESKTOP_APP_PROFILE = "full"'
  assert_file_contains "$addon/constants.py" '"minimal"'
  assert_file_contains "$addon/constants.py" '"browsers"'
  assert_file_contains "$addon/service/__main__.py" "org_zz_fedora.service.zz_fedora"
  assert_file_contains "$addon/service/zz_fedora.py" "def install_with_tasks"
  assert_file_contains "$addon/service/zz_fedora.py" "ZZFedoraInstallationTask"
  assert_file_contains "$addon/service/installation.py" "self.report_progress(message)"
  assert_file_contains "$addon/service/installation.py" "_report_process_line"
  assert_file_contains "$addon/service/installation.py" "DNF_TRANSACTION_RE"
  assert_file_contains "$addon/service/installation.py" "chroot"
  assert_file_contains "$addon/service/installation.py" "ZZ_INSTALL_PROGRESS_FILE"
  assert_file_contains "$addon/service/installation.py" 'SOURCE_REPO_DIR = Path("/run/zz-fedora/repository")'
  assert_file_contains "$ROOT_DIR/iso/anaconda-addon-data/org.fedoraproject.Anaconda.Addons.ZZFedora.service" "start-module org_zz_fedora.service"
  assert_file_contains "$ROOT_DIR/iso/anaconda-addon-data/org.fedoraproject.Anaconda.Addons.ZZFedora.conf" "org.fedoraproject.Anaconda.Addons.ZZFedora"
  assert_file_contains "$addon/selection.py" "def read_categories"
  assert_file_contains "$addon/selection.py" "def _category_ids"
  assert_file_contains "$addon/selection.py" 'REMOTE_RUNTIME_ROOT = Path("/run/zz-fedora/repository")'
  assert_file_contains "$addon/selection.py" "def default_selections"
  assert_file_contains "$addon/selection.py" "desktop_app_profile == \"minimal\""
  assert_file_contains "$addon/selection.py" 'SOURCE_TREE_ROOT = Path(__file__).resolve().parents[3]'
  assert_file_contains "$addon/selection.py" 'lib/catalog.py'
  assert_file_contains "$addon/selection.py" 'compiled_dir / "choices" / ("%s.tsv" % category_id)'
  assert_file_contains "$addon/selection.py" "select.%s=%s"
  assert_file_contains "$addon/runtime.py" "def refresh_runtime"
  assert_file_contains "$addon/runtime.py" "def payload_proxy_url"
  assert_file_contains "$addon/runtime.py" "THREAD_RUNTIME_REFRESH"
  assert_file_contains "$addon/gui/spokes/zz_fedora.py" "class ZZFedoraSpoke"
  assert_file_contains "$addon/gui/spokes/zz_fedora.py" 'builderObjects = ["zzFedoraSpokeWindow"]'
  assert_file_contains "$addon/gui/spokes/zz_fedora.py" "NormalSpoke"
  assert_file_contains "$addon/gui/spokes/zz_fedora.py" "from pyanaconda.ui.categories.software import SoftwareCategory"
  assert_file_contains "$addon/gui/spokes/zz_fedora.py" "category = SoftwareCategory"
  refute_file_contains "$addon/gui/spokes/zz_fedora.py" "ZZFedoraCategory"
  assert_file_contains "$addon/gui/spokes/zz_fedora.py" "_build_category_rows"
  assert_file_contains "$addon/gui/spokes/zz_fedora.py" "_render_choices"
  # Anaconda calls show_all() on every spoke, which would reveal the row the
  # spoke keeps hidden until more than one browser is selected.
  grep -A2 'id="preferredBrowserBox"' "$addon/gui/spokes/zz_fedora.glade" |
    grep -q '<property name="no-show-all">True</property>'
  assert_file_contains "$addon/gui/spokes/zz_fedora.py" "_update_preferred_browser_combo"
  assert_file_contains "$addon/gui/spokes/zz_fedora.py" "_on_profile_changed"
  assert_file_contains "$addon/gui/spokes/zz_fedora.py" "write_state("
  assert_file_contains "$addon/gui/spokes/zz_fedora.py" "thread_manager.wait(THREAD_PAYLOAD)"
  assert_file_contains "$addon/gui/spokes/zz_fedora.py" "payload_proxy_url(self.payload)"
  assert_file_contains "$addon/gui/spokes/zz_fedora.py" "configure_hardware_clock()"
  assert_file_contains "$addon/gui/spokes/zz_fedora.py" "target=self._retry_runtime"
  assert_file_contains "$addon/gui/spokes/zz_fedora.py" "gtk_call_once(self._finish_runtime_retry)"
  assert_file_contains "$addon/gui/spokes/zz_fedora.py" "return to this screen to retry"
  assert_file_contains "$addon/gui/spokes/zz_fedora.glade" "Optional categories"
  assert_file_contains "$addon/gui/spokes/zz_fedora.glade" 'id="zzFedoraSpokeWindow"'
  assert_file_contains "$addon/gui/spokes/zz_fedora.glade" "categoryListBox"
  assert_file_contains "$addon/gui/spokes/zz_fedora.glade" "choiceListBox"
  assert_file_contains "$addon/gui/spokes/zz_fedora.glade" "desktopAppProfileCombo"
  refute_file_contains "$addon/gui/spokes/zz_fedora.glade" "Install ZZ Fedora managed desktop"
  assert_file_contains "$ROOT_DIR/iso/scripts/build-fedora-installer-iso.sh" "org_zz_fedora/catalog"
  assert_file_contains "$ROOT_DIR/iso/scripts/build-fedora-installer-iso.sh" "org_zz_fedora/lib/catalog.py"
  assert_file_contains "$ROOT_DIR/iso/scripts/build-fedora-installer-iso.sh" "conf.d/100-zz-fedora.conf"
  assert_file_contains "$ROOT_DIR/iso/anaconda-addon-data/conf.d/100-zz-fedora.conf" "hidden_spokes ="
  assert_file_contains "$ROOT_DIR/iso/anaconda-addon-data/conf.d/100-zz-fedora.conf" "SoftwareSelectionSpoke"
  assert_file_contains "$addon/tui/spokes/zz_fedora.py" "NormalTUISpoke"
  assert_file_contains "$addon/tui/spokes/zz_fedora.py" "from pyanaconda.ui.categories.software import SoftwareCategory"
  assert_file_contains "$addon/tui/spokes/zz_fedora.py" "category = SoftwareCategory"
  refute_file_contains "$addon/tui/spokes/zz_fedora.py" "ZZFedoraCategory"
  assert_file_contains "$addon/tui/spokes/zz_fedora.py" "CheckboxWidget"
  assert_file_contains "$addon/tui/spokes/zz_fedora.py" "_toggle_choice"
  assert_file_contains "$addon/tui/spokes/zz_fedora.py" "_toggle_desktop_app_profile"
  assert_file_contains "$addon/tui/spokes/zz_fedora.py" "write_state("
  assert_file_contains "$addon/tui/spokes/zz_fedora.py" "thread_manager.wait(THREAD_PAYLOAD)"
  assert_file_contains "$addon/tui/spokes/zz_fedora.py" "payload_proxy_url(self.payload)"
  assert_file_contains "$addon/tui/spokes/zz_fedora.py" "configure_hardware_clock()"
  assert_file_contains "$addon/tui/spokes/zz_fedora.py" "target=self._retry_runtime"
  assert_file_contains "$addon/tui/spokes/zz_fedora.py" "return to this screen to retry"
  refute_file_contains "$addon/tui/spokes/zz_fedora.py" "_toggle_selection"
}

@test "Fedora Anaconda add-on reads flattened choice catalogs" {
  run env ZZ_REPO_ROOT="$ROOT_DIR" python3 - <<'PY'
import importlib.util
import os
import sys
import types
from pathlib import Path

repo_root = Path(os.environ["ZZ_REPO_ROOT"])
package = types.ModuleType("org_zz_fedora")
package.__path__ = []
constants = types.ModuleType("org_zz_fedora.constants")
constants.CATEGORY_ORDER = (
    "browsers",
    "desktop",
    "ai",
    "dev",
    "dotnet",
    "office",
    "gaming",
    "media",
    "utilities",
)
constants.DEFAULT_DESKTOP_APP_PROFILE = "full"
constants.DESKTOP_APP_PROFILES = ("full", "minimal")
constants.SELECTION_FILE = "/tmp/zz-fedora-test-selection"
sys.modules["org_zz_fedora"] = package
sys.modules["org_zz_fedora.constants"] = constants

selection_file = repo_root / "iso/anaconda-addon/org_zz_fedora/selection.py"
spec = importlib.util.spec_from_file_location("zz_fedora_selection", selection_file)
selection = importlib.util.module_from_spec(spec)
spec.loader.exec_module(selection)
selection.REMOTE_RUNTIME_ROOT = repo_root / "no-remote-runtime"
selection.INSTALL_REPO_ROOT = repo_root / "no-install-repo"

assert selection.SOURCE_TREE_ROOT == repo_root
categories = selection.read_categories()
category_by_id = {category.id: category for category in categories}
assert [category.id for category in categories] == list(constants.CATEGORY_ORDER)
assert any(choice.id == "firefox" for choice in category_by_id["browsers"].choices)
assert category_by_id["desktop"].label == "Desktop apps"
assert [choice.id for choice in category_by_id["desktop"].choices] == [
    "calculator",
    "characters",
    "text-editor",
    "disks",
    "logs",
    "disk-usage-analyzer",
    "image-viewer",
    "document-viewer",
    "video-player",
    "audio-player",
    "camera",
    "document-scanner",
    "file-roller",
]
assert any(choice.id == "docker" for choice in category_by_id["dev"].choices)
PY

  [ "$status" -eq 0 ]
}
