"""Development-only adapter for bundled spreadsheet checks on Windows."""
import os
import runpy
import sys

# The bundled formatter preserves POSIX mode bits with fchmod, which Windows lacks.
# Windows permissions are inherited normally; no dependency files are modified.
if not hasattr(os, "fchmod"):
    os.fchmod = lambda _fd, _mode: None
script = sys.argv[1]
sys.argv = sys.argv[1:]
runpy.run_path(script, run_name="__main__")
