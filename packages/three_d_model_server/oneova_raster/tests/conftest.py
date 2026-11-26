# SPDX-License-Identifier: MIT
import sys
from pathlib import Path

# Make `import oneova_raster` work when pytest runs from any directory.
sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
