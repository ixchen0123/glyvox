"""Whether something is on the startup disk.

An app started with `open` answers for its own file access, so macOS may ask the person
at the Mac to let it read any other disk. Check before starting anything that way.
"""
import os
import tempfile


def on_startup_disk(path):
    """Whether the path, or its nearest existing parent, is on the volume of the temporary folder."""
    path = path.resolve()
    while not path.exists():
        path = path.parent
    return path.stat().st_dev == os.stat(tempfile.gettempdir()).st_dev
