"""CLI execution entrypoint for PortPilot."""

import sys

from portpilot.cli import run_cli


def _configure_stdio() -> None:
    """Ensure UTF-8 safe terminal output across Linux and Windows consoles."""
    if sys.platform == "win32":
        for stream in (sys.stdout, sys.stderr):
            reconfigure = getattr(stream, "reconfigure", None)
            if callable(reconfigure):
                try:
                    reconfigure(encoding="utf-8", errors="replace")
                except Exception:
                    pass


def main() -> None:
    """Execute PortPilot CLI and exit with appropriate process exit code."""
    _configure_stdio()
    sys.exit(run_cli())


if __name__ == "__main__":
    main()
