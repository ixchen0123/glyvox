"""Ends a command together with everything it started, for checks with a deadline."""
import os
import signal
import subprocess


def descendants(root: int) -> list[int]:
    children: dict[int, list[int]] = {}
    rows = subprocess.run(["ps", "-axo", "pid=,ppid="], check=True, capture_output=True, text=True).stdout
    for line in rows.splitlines():
        pid, parent = map(int, line.split())
        children.setdefault(parent, []).append(pid)
    found = [root]
    for pid in found:
        found += children.get(pid, [])
    return found


def stop_tree(process: subprocess.Popen) -> None:
    """Parents first, so that none starts another. A child may lead a process group of its own, and
    one whose parent has ended is only found in the group of a command that leads one."""
    for pid in descendants(process.pid):
        try:
            os.kill(pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    try:
        os.killpg(process.pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):  # It leads no group, or all of it has ended.
        pass
    process.wait()
