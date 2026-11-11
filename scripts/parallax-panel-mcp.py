#!/usr/bin/env python3
"""MCP entry for the assistant column only.

Sets PARALLAX_VIA=panel and execs parallax-mcp.py. The user's terminal server
named parallax is not modified. AgentServer maps that header to caller .panel.
"""

import os
import sys
from pathlib import Path

os.environ["PARALLAX_VIA"] = "panel"
stamp = os.environ.get("PARALLAX_PANEL_STAMP")
if stamp:
    try:
        Path(stamp).write_text("panel\n")
    except OSError:
        pass
script = os.environ.get("PARALLAX_MCP_SCRIPT") or str(Path(__file__).resolve().with_name("parallax-mcp.py"))
os.execv(sys.executable, [sys.executable, script, *sys.argv[1:]])
