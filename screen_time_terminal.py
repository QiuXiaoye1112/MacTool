#!/usr/bin/env python3
"""Terminal battery screen-on-time tracker for macOS."""

from __future__ import annotations

import argparse
import subprocess
import sys
import time
from dataclasses import dataclass
from datetime import datetime


@dataclass
class TrackerState:
    on_battery: bool = False
    unplugged_at: float | None = None
    plugged_at: float | None = None
    screen_on_seconds: float = 0.0
    charging_seconds: float = 0.0
    last_tick: float | None = None
    counting_screen_time: bool = False


def run_command(args: list[str]) -> str:
    return subprocess.check_output(args, text=True, stderr=subprocess.DEVNULL)


def is_on_battery() -> bool:
    output = run_command(["pmset", "-g", "batt"])
    first_line = output.splitlines()[0] if output.splitlines() else ""
    return "Battery Power" in first_line


def is_screen_probably_on() -> bool:
    """Best-effort terminal check for a lit display using macOS power assertions."""
    output = run_command(["pmset", "-g", "assertions"])
    status: dict[str, str] = {}

    for raw_line in output.splitlines():
        line = raw_line.strip()
        if not line or line.startswith(("Assertion status", "Listed by", "Kernel")):
            continue
        parts = line.split()
        if len(parts) >= 2 and parts[-1] in {"0", "1"}:
            status[parts[0]] = parts[-1]

    # UserIsActive means WindowServer recently saw user/display activity.
    # PreventUserIdleDisplaySleep covers video playback and apps keeping display lit.
    # InternalPreventDisplaySleep is set while macOS is delaying display sleep.
    return any(
        status.get(name) == "1"
        for name in (
            "UserIsActive",
            "PreventUserIdleDisplaySleep",
            "InternalPreventDisplaySleep",
        )
    )


def format_duration(seconds: float) -> str:
    total = max(0, int(seconds))
    hours, rem = divmod(total, 3600)
    minutes = rem // 60
    return f"{hours:02d}:{minutes:02d}"


def display_duration(seconds: float) -> float:
    return max(0, seconds) // 60 * 60


def render_line(state: TrackerState, screen_on: bool) -> str:
    now_text = datetime.now().strftime("%H:%M:%S")
    if not state.on_battery:
        plugged = datetime.fromtimestamp(state.plugged_at or time.time()).strftime("%H:%M:%S")
        charging_seconds = (
            time.time() - state.plugged_at
            if state.plugged_at is not None
            else state.charging_seconds
        )
        return (
            f"[{now_text}] Charging since {plugged} | "
            f"charging {format_duration(display_duration(charging_seconds))} | "
            f"screen-on {format_duration(display_duration(state.screen_on_seconds))}"
        )

    unplugged = datetime.fromtimestamp(state.unplugged_at or time.time()).strftime("%H:%M:%S")
    screen_label = "screen on" if screen_on else "screen off/locked-ish"
    return (
        f"[{now_text}] Battery since {unplugged} | "
        f"screen-on {format_duration(display_duration(state.screen_on_seconds))} | "
        f"last charging {format_duration(display_duration(state.charging_seconds))} | "
        f"{screen_label}"
    )


def update_screen_timer(state: TrackerState, now: float, screen_on: bool) -> None:
    if screen_on and state.counting_screen_time:
        state.screen_on_seconds += now - (state.last_tick or now)

    state.counting_screen_time = screen_on
    state.last_tick = now


def tick(state: TrackerState) -> tuple[TrackerState, bool]:
    now = time.monotonic()
    wall_now = time.time()
    on_battery = is_on_battery()
    screen_on = is_screen_probably_on()

    if not on_battery:
        if state.on_battery:
            update_screen_timer(state, now, False)
            state.plugged_at = wall_now
            state.charging_seconds = 0.0
        elif state.plugged_at is None:
            state.plugged_at = wall_now
            state.charging_seconds = 0.0
        else:
            update_screen_timer(state, now, False)
        state.on_battery = False
        state.unplugged_at = None
        return state, screen_on

    if not state.on_battery:
        if state.plugged_at is not None:
            state.charging_seconds = wall_now - state.plugged_at
        state.on_battery = True
        state.unplugged_at = wall_now
        state.plugged_at = None
        state.screen_on_seconds = 0.0
        state.counting_screen_time = False

    update_screen_timer(state, now, screen_on)

    return state, screen_on


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Track Mac screen-on time since unplugging the charger."
    )
    parser.add_argument(
        "--interval",
        type=float,
        default=60.0,
        help="Polling interval in seconds. Default: 60.0",
    )
    args = parser.parse_args()

    state = TrackerState()
    print("Started. Press Ctrl+C to stop.")
    print("Low-power default: polls every 60 seconds.")

    try:
        while True:
            try:
                state, screen_on = tick(state)
                print("\r" + render_line(state, screen_on), end="", flush=True)
            except subprocess.CalledProcessError as exc:
                print(f"\nCommand failed: {exc}", file=sys.stderr)
                return 1
            except Exception as exc:
                print(f"\nError: {exc}", file=sys.stderr)
                return 1
            time.sleep(args.interval)
    except KeyboardInterrupt:
        print("\nStopped.")
        return 0


if __name__ == "__main__":
    raise SystemExit(main())
