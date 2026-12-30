"""Draw the README charts from the dbt marts.

Run:  make charts   (after `make`)

Output: docs/img/*.png, and the numbers behind them printed to the terminal.
"""

from __future__ import annotations

from datetime import datetime
from itertools import pairwise
from pathlib import Path
from zoneinfo import ZoneInfo

import duckdb
import matplotlib

matplotlib.use("Agg")  # draw to files; no window needed
import matplotlib.dates as mdates
import matplotlib.pyplot as plt

WAREHOUSE = Path("data/warehouse/cta.duckdb")
OUT = Path("docs/img")
CHICAGO = ZoneInfo("America/Chicago")

INK, MUTED, GRID = "#191919", "#666666", "#e6e6e6"
BLUE, ORANGE = "#257de0", "#f47230"
LABEL_BG = {"facecolor": "white", "edgecolor": "none", "pad": 1.5}  # hides gridlines behind text
LINES = {
    "Blue": "Blue",
    "Brn": "Brown",
    "G": "Green",
    "Org": "Orange",
    "P": "Purple Express",
    "Pink": "Pink",
    "Red": "Red",
}

# Average wait of a rider arriving at a random moment, in minutes. Same formula as
# mart_rail_wait_by_line_hour, which explains it.
WAIT = (
    "sum(gap_s * 1.0 * gap_s) filter (source = '{0}')"
    " / (2 * sum(gap_s) filter (source = '{0}')) / 60"
)
SCHEDULED, ACTUAL = WAIT.format("scheduled"), WAIT.format("actual")

plt.rcParams.update(
    {
        "font.family": "sans-serif",
        "font.sans-serif": ["Helvetica Neue", "Arial", "DejaVu Sans"],
        "font.size": 11,
        "text.color": INK,
        "axes.edgecolor": GRID,
        "axes.labelcolor": MUTED,
        "xtick.color": MUTED,
        "ytick.color": MUTED,
        "axes.spines.top": False,
        "axes.spines.right": False,
        "axes.spines.left": False,
        "xtick.major.size": 0,
        "ytick.major.size": 0,
        "savefig.dpi": 200,
    }
)


def title(fig, text: str) -> None:
    fig.text(0.02, 0.96, text, fontsize=15, fontweight="bold", va="top")


def dates_covered(db) -> str:
    first, last, n = db.execute(
        "select min(gap_date), max(gap_date), count(distinct gap_date) "
        "from fct_rail_gaps where day_type = 'weekday'"
    ).fetchone()
    return f"{n} weekdays, {first:%b} {first.day} to {last:%b} {last.day}, {last.year}, 6am-10pm"


def wait_by_line(db) -> None:
    rows = db.execute(
        f"select route_id, {SCHEDULED}, {ACTUAL} from fct_rail_gaps "
        "where day_type = 'weekday' group by route_id"
    ).fetchall()
    rows = sorted(rows, key=lambda r: r[2])  # longest actual wait on top
    overall = db.execute(
        f"select {SCHEDULED}, {ACTUAL} from fct_rail_gaps where day_type = 'weekday'"
    ).fetchone()
    print(dates_covered(db))
    print("line, scheduled wait, actual wait (min)")
    for route, sched, act in [*rows, ("ALL", *overall)]:
        print(f"  {route:5} {sched:.2f} {act:.2f}  +{act - sched:.2f}")

    fig, ax = plt.subplots(figsize=(9, 4.8))
    fig.subplots_adjust(left=0.15, right=0.96, top=0.78, bottom=0.1)
    names = [LINES[r[0]] for r in rows]
    sched = [r[1] for r in rows]
    extra = [r[2] - r[1] for r in rows]
    # a white edge leaves a thin gap between the two segments
    style = {"height": 0.5, "edgecolor": "white", "linewidth": 1.5}
    ax.barh(names, sched, color=BLUE, label="Wait if trains ran to schedule", **style)
    ax.barh(names, extra, left=sched, color=ORANGE, label="Extra wait", **style)
    for y, r in enumerate(rows):
        ax.text(r[2] + 0.08, y, f"{r[2]:.1f}", va="center", color=INK, bbox=LABEL_BG)
    ax.set_xlim(0, 7.5)
    ax.set_xlabel("Average wait, minutes")
    ax.xaxis.grid(True, color=GRID, linewidth=0.8)
    ax.set_axisbelow(True)
    ax.tick_params(axis="y", labelcolor=INK)
    fig.legend(loc="upper left", bbox_to_anchor=(0.012, 0.89), ncols=2, frameon=False)
    pct = 100 * (overall[1] / overall[0] - 1)
    title(fig, f"Riders wait about {pct:.0f}% longer for the L than the schedule promises")
    fig.savefig(OUT / "wait_by_line.png")
    plt.close(fig)


def extra_wait_by_hour(db) -> None:
    rows = db.execute(
        f"select start_hour, {ACTUAL} - {SCHEDULED} from fct_rail_gaps "
        "where day_type = 'weekday' group by start_hour order by start_hour"
    ).fetchall()
    fig, ax = plt.subplots(figsize=(9, 3.6))
    fig.subplots_adjust(left=0.08, right=0.98, top=0.84, bottom=0.1)
    hours, extra = [r[0] for r in rows], [r[1] for r in rows]
    ax.bar(hours, extra, width=0.55, color=ORANGE)
    top = max(rows, key=lambda r: r[1])
    ax.text(top[0], top[1] + 0.03, f"{top[1]:.1f}", ha="center", color=INK)
    ax.set_xticks(hours, [f"{(h - 1) % 12 + 1}{'am' if h < 12 else 'pm'}" for h in hours])
    ax.set_ylim(0, 1.65)
    ax.set_yticks([0, 0.5, 1, 1.5])
    ax.set_ylabel("Extra minutes of waiting")
    ax.yaxis.grid(True, color=GRID, linewidth=0.8)
    ax.set_axisbelow(True)
    title(fig, "Extra wait is highest in the evening rush")
    fig.savefig(OUT / "extra_wait_by_hour.png")
    plt.close(fig)


def one_station(db) -> None:
    """Scheduled and actual trains at one platform, one dot each.

    Chosen to be typical, not dramatic: December 21 is the weekday whose extra wait was
    closest to the Blue Line's average, and Racine (toward Forest Park) is the platform
    closest to it that afternoon.
    """
    start = datetime(2026, 12, 21, 15, tzinfo=CHICAGO)
    end = datetime(2026, 12, 21, 18, tzinfo=CHICAGO)

    def times(table: str, column: str) -> list[datetime]:
        rows = db.execute(
            f"select {column} from {table} where route_id = 'Blue' and stop_id = '30093' "
            f"and {column} between ? and ? order by {column}",
            [start, end],
        ).fetchall()
        return [r[0].astimezone(CHICAGO) for r in rows]

    scheduled = times("int_rail_scheduled_stops", "scheduled_at")
    actual = times("int_rail_stop_events", "passed_at")
    print(f"Racine: {len(scheduled)} trains scheduled, {len(actual)} ran")

    fig, ax = plt.subplots(figsize=(9, 2.9))
    fig.subplots_adjust(left=0.12, right=0.97, top=0.8, bottom=0.13)
    dots = {"s": 90, "edgecolor": "white", "linewidth": 1, "clip_on": False, "zorder": 3}
    ax.scatter(scheduled, [1] * len(scheduled), color=BLUE, **dots)
    ax.scatter(actual, [0] * len(actual), color=ORANGE, **dots)

    before, after = max(pairwise(actual), key=lambda pair: pair[1] - pair[0])
    minutes = round((after - before).total_seconds() / 60)
    ax.annotate(
        "", (before, -0.42), (after, -0.42), arrowprops={"arrowstyle": "<->", "color": MUTED}
    )
    ax.text(
        before + (after - before) / 2, -0.55, f"{minutes} minutes", ha="center", va="top", color=INK
    )

    ax.set_yticks([1, 0], ["Scheduled", "Actual"])
    ax.tick_params(axis="y", labelcolor=INK, pad=10)
    ax.set_ylim(-1.05, 1.5)
    ax.set_xlim(start, end)
    ax.xaxis.set_major_locator(mdates.HourLocator(tz=CHICAGO))
    ax.xaxis.set_major_formatter(lambda x, _: f"{mdates.num2date(x, CHICAGO).hour - 12}pm")
    ax.xaxis.grid(True, color=GRID, linewidth=0.8)
    ax.set_axisbelow(True)
    title(fig, "Trains are scheduled fairly evenly but arrive in clumps")
    fig.savefig(OUT / "one_station.png")
    plt.close(fig)


def main() -> None:
    if not WAREHOUSE.exists():
        raise SystemExit(f"{WAREHOUSE} not found. Run `make` first.")
    OUT.mkdir(parents=True, exist_ok=True)
    with duckdb.connect(str(WAREHOUSE), read_only=True) as db:
        wait_by_line(db)
        extra_wait_by_hour(db)
        one_station(db)


if __name__ == "__main__":
    main()
