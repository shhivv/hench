"""Run arc-cua's driver benchmarks against Hench SDK, side by side with arc-cua.

This is the parity gate for the Swift port: the same harness, tasks and independent checks, with both
drivers spoken to over MCP stdio exactly as arc's harness speaks to arc. arc-cua's repository is only read.

    swift build --product hench-sdk
    ~/Desktop/code/arc-cua/.venv/bin/python -B Benchmarks/arc_parity.py workflows --reps 3
    ~/Desktop/code/arc-cua/.venv/bin/python -B Benchmarks/arc_parity.py primitives --quick
    ~/Desktop/code/arc-cua/.venv/bin/python -B Benchmarks/arc_parity.py workflows --host-only --only calculate

Primitives always compare the two; --host-only applies to workflows.

ARC_CUA points at the arc-cua checkout (default ~/Desktop/code/arc-cua); HENCH_SDK_BIN at the host
binary (default .build/debug/hench-sdk). Results go to output/benchmarks/ in this repository.
Leave the Mac alone while a suite runs and keep the display awake (caffeinate -d).
"""

from __future__ import annotations

import contextlib
import os
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
ARC = Path(os.environ.get("ARC_CUA", Path.home() / "Desktop/code/arc-cua")).expanduser()
HOST = Path(os.environ.get("HENCH_SDK_BIN", REPO / ".build/debug/hench-sdk")).expanduser()
OUT = REPO / "output" / "benchmarks"

sys.path.insert(0, str(ARC / "benchmarks"))

import common  # noqa: E402  (arc's benchmark helpers)
import mcp_client  # noqa: E402

ARC_COMMAND = [sys.executable, "-m", "arc_cua", "mcp"]
common.OUT = OUT


@contextlib.contextmanager
def host_command():
    """While active, an MCP client asked to start arc-cua starts the host instead."""
    original = mcp_client.MCPClient.__init__

    def start(self, command):
        if list(command) == ARC_COMMAND:
            command = [str(HOST), "mcp"]
        original(self, command)

    mcp_client.MCPClient.__init__ = start
    try:
        yield
    finally:
        mcp_client.MCPClient.__init__ = original


def calculator_display(pid: int) -> str:
    """Calculator's result, as arc's check reads it, on either layout: macOS 27 puts the "Edit field" label
    on the static text itself rather than on the scroll area around it, where arc's check looks."""
    import ApplicationServices as AS  # type: ignore

    def ax(element, name):
        error, value = AS.AXUIElementCopyAttributeValue(element, name, None)
        return value if error == 0 else None

    stack = [AS.AXUIElementCreateApplication(pid)]
    while stack:
        element = stack.pop()
        if ax(element, "AXDescription") == "Edit field":
            for candidate in [element, *(ax(element, "AXChildren") or ())]:
                if ax(candidate, "AXValue") is not None:
                    return str(ax(candidate, "AXValue")).strip("\u200e")
        stack.extend(ax(element, "AXChildren") or ())
    return ""


def cleared_calculator(setup):
    """arc's Calculator setup, then All Clear pressed by the harness (untimed): Calculator keeps its display
    across launches, so a run that did nothing would otherwise pass on the last run's 168."""
    import ApplicationServices as AS  # type: ignore

    def ax(element, name):
        error, value = AS.AXUIElementCopyAttributeValue(element, name, None)
        return value if error == 0 else None

    def run() -> dict:
        ctx = setup()
        stack = [AS.AXUIElementCreateApplication(ctx["pid"])]
        while stack:
            element = stack.pop()
            if ax(element, "AXRole") == "AXButton" and ax(element, "AXDescription") in ("All Clear", "Clear"):
                AS.AXUIElementPerformAction(element, "AXPress")
                break
            stack.extend(ax(element, "AXChildren") or ())
        if calculator_display(ctx["pid"]) not in ("0", ""):
            raise RuntimeError(f"Calculator still shows {calculator_display(ctx['pid'])} after All Clear")
        return ctx

    return run


def workflows(argv: list[str], host_only: bool) -> None:
    import workflows as suite

    suite.calculator_display = calculator_display
    for workflow in suite.WORKFLOWS:
        if workflow.name == "calculate":
            workflow.setup = cleared_calculator(workflow.setup)

    class HostAgent(suite.ArcMCPAgent):
        def __init__(self, *, agent_mode: bool = False) -> None:
            with host_command():
                super().__init__(agent_mode=agent_mode)
            self.name = "Hench SDK (MCP)" + (", agent mode" if agent_mode else "")
            # arc-cua judges risky controls only in its task runtime; its driver tools, which this harness calls,
            # never refuse one. Hench SDK judges every call, so the harness allows the four categories for its own
            # session (audited) to compare the same driving. The fixture form's "Close" sheet button needs it.
            self.client.call("session_allow_risks", risks=["delete", "send", "purchase", "close"])

    agent_mode = "--agent-mode" in argv
    agents = [HostAgent()] + ([HostAgent(agent_mode=True)] if agent_mode else [])
    if not host_only:
        agents = [suite.ArcMCPAgent()] + ([suite.ArcMCPAgent(agent_mode=True)] if agent_mode else []) + agents
    suite.main(argv, agents=agents)


def primitives(argv: list[str]) -> None:
    import primitives as suite

    suite.OUT = OUT
    arc_mcp = suite.ArcMCPDriver

    class HostDriver(arc_mcp):
        name = "Hench SDK (MCP)"

        def __init__(self) -> None:
            with host_command():
                super().__init__()

    # The suite builds [ArcDriver(), ArcMCPDriver()]: make that [arc over MCP, the host over MCP].
    suite.ArcDriver = arc_mcp
    suite.ArcMCPDriver = HostDriver
    suite.main(argv)


def main() -> int:
    if not HOST.exists():
        print(f"No host binary at {HOST}; run `swift build --product hench-sdk`", file=sys.stderr)
        return 1
    argv = sys.argv[1:]
    if not argv or argv[0] not in ("workflows", "primitives"):
        print(__doc__, file=sys.stderr)
        return 64
    suite, rest = argv[0], argv[1:]
    host_only = "--host-only" in rest
    rest = [a for a in rest if a != "--host-only"]
    OUT.mkdir(parents=True, exist_ok=True)
    if suite == "workflows":
        workflows(rest, host_only)
    else:
        primitives(rest)
    return 0


if __name__ == "__main__":
    sys.exit(main())
