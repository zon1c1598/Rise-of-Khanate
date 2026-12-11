"""Export tables and plots from the Godot balance simulator's JSON results."""

import argparse
import csv
import json
import statistics
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt


PROFILES = {
    "ideal": "Идеальный", "good": "Хороший",
    "ordinary": "Обычный", "unstable": "Нестабильный",
}
STRATEGIES = {
    "rush": "Завоевание", "balanced": "Баланс", "weekly_visits": "Раз в неделю",
    "long_pause": "Длительный перерыв", "hoard": "Накопление",
}
TARGETS = [30, 45, 60, 90]


def read(directory, name):
    return json.loads((directory / f"{name}.json").read_text(encoding="utf-8"))


def table(destination, rows):
    with destination.open("w", encoding="utf-8", newline="") as output:
        writer = csv.DictWriter(output, fieldnames=rows[0].keys(), lineterminator="\n")
        writer.writeheader()
        writer.writerows(rows)


def statistics_for(rows):
    finished = sorted(row["finish"] for row in rows if row["finish"] > 0)
    result = {"runs": len(rows), "finished": len(finished), "unfinished": len(rows) - len(finished)}
    for horizon in (30, 35, 45, 60, 90, 180):
        result[f"completed_by_{horizon}"] = sum(day <= horizon for day in finished)
    if not finished:
        return result | dict.fromkeys(("minimum", "p10", "median", "p90", "maximum"))
    deciles = statistics.quantiles(finished, n=10, method="inclusive") if len(finished) > 1 else finished * 9
    return result | {
        "minimum": finished[0], "p10": deciles[0], "median": statistics.median(finished),
        "p90": deciles[8], "maximum": finished[-1],
    }


def detail_rows(runs):
    for config, strategy, profile, run in runs:
        for snapshot in run["snapshots"]:
            row = {
                "version": config, "strategy": strategy, "profile": profile,
                "seed": run["seed"], "first_full_day": run["finish"] or "",
                "returned_level": run["returned_level"],
            }
            for name, value in snapshot.items():
                if name not in ("sources", "buildings"):
                    if isinstance(value, dict):
                        row.update({f"{name}_{resource}": quantity for resource, quantity in value.items()})
                    else:
                        row[name] = value
            row.update({
                "buildings": json.dumps(snapshot["buildings"], sort_keys=True),
                "fortress_days": json.dumps(run["fortress_days"], sort_keys=True),
                "milestones": json.dumps(run["milestones"], sort_keys=True),
                "sources": json.dumps(snapshot["sources"], sort_keys=True),
            })
            yield row


def plots(directory, monte, strategies):
    plt.rcParams.update({"font.family": "DejaVu Sans", "axes.spines.top": False, "axes.spines.right": False})
    fig, ax = plt.subplots(figsize=(9.2, 4.2), layout="constrained")
    for i, (profile, label) in enumerate(PROFILES.items()):
        stats = statistics_for(monte[profile])
        ax.hlines(i, stats["minimum"], stats["maximum"], color="#b2bfbb", linewidth=1.4)
        ax.hlines(i, stats["p10"], stats["p90"], color="#137576", linewidth=5)
        ax.scatter(stats["median"], i, marker="o", color="#113743", zorder=3)
        ax.scatter(TARGETS[i], i, marker="D", color="#a96816", zorder=3)
    ax.set(yticks=list(range(len(PROFILES))), yticklabels=list(PROFILES.values()),
           xlabel="Календарный день первого освоения", title="Павлодарская область · 100 прогонов на профиль")
    ax.axvspan(28, 35, color="#a96816", alpha=0.09)
    ax.invert_yaxis()
    ax.grid(axis="x", alpha=0.2)
    ax.text(0, -0.27, "Тонкая линия — диапазон  ·  Толстая — P10–P90  ·  Круг — медиана  ·  Ромб — ориентир",
            transform=ax.transAxes, fontsize=9)
    fig.savefig(directory / "completion.png", dpi=160)
    plt.close(fig)

    fig, (land, surplus) = plt.subplots(1, 2, figsize=(12, 4.8), layout="constrained")
    colors = ["#116e74", "#9e6723", "#67498d", "#a2464f", "#45803f"]
    for (strategy, label), color in zip(STRATEGIES.items(), colors):
        samples = strategies[strategy]["good"]["snapshots"]
        days = [row["day"] for row in samples]
        land.plot(days, [row["holdings"] for row in samples], ".-", label=label, color=color)
        surplus.plot(days, [row["overflow"]["power"] for row in samples], ".-", color=color)
    for ax in [land, surplus]:
        ax.set_xscale("log")
        ax.set_xticks(days, labels=[str(day) for day in days], rotation=35)
        ax.set_xlabel("Календарные дни, логарифмическая шкала")
        ax.grid(alpha=0.2)
    land.set(title="Владения", ylabel="Клетки")
    surplus.set(title="Военная мощь сверх склада", ylabel="Накопленное переполнение")
    fig.legend(*land.get_legend_handles_labels(), loc="outside lower center", ncol=3, frameon=False)
    fig.suptitle("Хороший профиль · одинаковый seed 7081 · фактическая карта")
    fig.savefig(directory / "development.png", dpi=160)
    plt.close(fig)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    directory = parser.parse_args().directory
    monte = read(directory, "monte")
    variants = read(directory, "variants")
    strategies = read(directory, "strategies")
    variants_full = read(directory, "variant-strategies")
    table(directory / "monte.csv", [
        {"profile": profile, **row} for profile, runs in monte.items() for row in runs
    ])
    table(directory / "variants.csv", [
        {"version": version, "profile": profile, **statistics_for(runs)}
        for version, profiles in variants.items() for profile, runs in profiles.items()
    ])
    table(directory / "completion.csv", [
        {"profile": profile, **statistics_for(monte[profile])} for profile in PROFILES
    ])
    table(directory / "strategies.csv", list(detail_rows(
        (8, strategy, profile, run)
        for strategy, profiles in strategies.items() for profile, run in profiles.items()
    )))
    table(directory / "variant-strategies.csv", list(detail_rows(
        (version, row["strategy"], row["profile"], row["run"])
        for version, rows in variants_full.items() for row in rows
    )))
    plots(directory, monte, strategies)


if __name__ == "__main__":
    main()
