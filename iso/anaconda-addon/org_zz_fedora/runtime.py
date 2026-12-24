"""Remote runtime refresh helpers for the Anaconda add-on."""

import logging
import os
import subprocess
from pathlib import Path

log = logging.getLogger(__name__)

EMBEDDED_RUNTIME_LOADER = Path("/run/install/repo/zz-fedora/iso/lib/runtime-loader.sh")
REMOTE_RUNTIME_DIR = Path("/run/zz-fedora/repository")
THREAD_RUNTIME_REFRESH = "AnaZZFedoraRuntimeRefresh"


def runtime_is_ready():
    """Return whether the refreshed runtime has its required entrypoints."""

    return (
        (REMOTE_RUNTIME_DIR / "install.sh").is_file()
        and (REMOTE_RUNTIME_DIR / "catalog/units").is_dir()
        and (REMOTE_RUNTIME_DIR / "lib/catalog.py").is_file()
    )


def configure_hardware_clock():
    """Keep the hardware clock in UTC unless Windows shares the machine.

    Anaconda makes this guess itself only when no Kickstart is supplied, so
    the ZZ Fedora Kickstart would otherwise leave the installed system reading
    the clock as local time. The Kickstart cannot say it either: a `timezone`
    command without a zone fails to load, and one with a zone would mark Time &
    Date as already answered.
    """

    from pyanaconda.core.constants import THREAD_STORAGE
    from pyanaconda.core.threads import thread_manager
    from pyanaconda.modules.common.constants.objects import BOOTLOADER
    from pyanaconda.modules.common.constants.services import STORAGE, TIMEZONE

    try:
        timezone_proxy = TIMEZONE.get_proxy()
        if timezone_proxy.Kickstarted:
            return
        thread_manager.wait(THREAD_STORAGE)
        has_windows = STORAGE.get_proxy(BOOTLOADER).DetectWindows()
        timezone_proxy.IsUTC = not has_windows
    except Exception as error:  # pylint: disable=broad-except
        # A wrong clock mode is recoverable after installation; a failed guess
        # must not take the choices down with it.
        log.warning("Could not choose the hardware clock mode: %s", error)


def payload_proxy_url(payload):
    """Return the proxy configured for Anaconda's active URL source."""

    from pyanaconda.core.constants import SOURCE_TYPE_URL
    from pyanaconda.modules.common.structures.payload import RepoConfigurationData

    source_proxy = payload.get_source_proxy()
    if source_proxy.Type != SOURCE_TYPE_URL:
        return ""
    return RepoConfigurationData.from_structure(source_proxy.Configuration).proxy


def refresh_runtime(proxy_url="", force=False):
    """Fetch and validate the remote runtime once networking is available."""

    if runtime_is_ready() and not force:
        return

    environment = os.environ.copy()
    if proxy_url:
        environment["http_proxy"] = proxy_url
        environment["https_proxy"] = proxy_url

    try:
        result = subprocess.run(
            [str(EMBEDDED_RUNTIME_LOADER)],
            check=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            env=environment,
            text=True,
            timeout=360,
        )
    except (OSError, subprocess.SubprocessError) as error:
        detail = getattr(error, "stderr", "") or str(error)
        if isinstance(detail, bytes):
            detail = detail.decode("utf-8", errors="replace")
        detail = detail.strip().splitlines()[-1] if detail.strip() else str(error)
        raise RuntimeError("Could not refresh the latest choices: {}".format(detail))

    if not runtime_is_ready():
        detail = result.stderr.strip().splitlines()
        detail = detail[-1] if detail else "runtime validation failed"
        raise RuntimeError("Could not refresh the latest choices: {}".format(detail))
