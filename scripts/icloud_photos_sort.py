#!/usr/bin/env python3
"""Runnable CLI entrypoint for icloud-photos-sort-fix."""

import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from src.cli import main

if __name__ == "__main__":
    raise SystemExit(main())
