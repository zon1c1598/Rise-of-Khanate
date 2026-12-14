"""Render stage 6.5 tables and plots from the Godot audit output."""
import argparse
import csv
import json
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt


NAMES = {
    "growth": "Устойчивый рост",
    "limited": "Ограниченное развитие",
    "stalled": "Застой",
    "regular_losses": "Регулярные потери",
    "decline": "Длительный спад",
    "recovery": "Восстановление",
}
RESOURCES = {
    "gold": "Золото",
    "provisions": "Провизия",
    "power": "Военная мощь",
    "logistics": "Логистика",
}
BUILDINGS = {
    "none": "Без построек",
    "palace": "Дворец",
    "farm": "Ферма",
    "barracks": "Казарма",
    "market": "Рынок",
    "walls": "Стены",
    "stable": "Конюшня",
}
COLORS = ["#275687", "#47806c", "#735089", "#be6b31", "#9f4140", "#117889"]
INK = "#23374b"
DAMAGE = "#a64240"
LIMIT = "#9c6a31"
HORIZONS = [4, 12, 26, 52, 104, 156]


def page(title, subtitle, rows, cols, height):
    plt.rcParams.update({"font.family": "DejaVu Sans", "font.size": 9, "text.color": INK,
                         "axes.labelcolor": INK, "xtick.color": INK, "ytick.color": INK,
                         "axes.titleweight": "bold", "axes.spines.top": False, "axes.spines.right": False})
    fig, axes = plt.subplots(rows, cols, figsize=(12.4, height))
    fig.patch.set_facecolor("#f9f8f4")
    fig.text(0.075, 0.958, title, fontsize=19, weight="bold")
    fig.text(0.075, 0.92, subtitle, fontsize=9.5)
    fig.subplots_adjust(left=0.075, right=0.975, bottom=0.10, top=0.865, wspace=0.26, hspace=0.43)
    return fig, axes


def style(axis, title):
    axis.set_title(title, loc="left", fontsize=11, pad=8)
    axis.set_facecolor("#f9f8f4")
    axis.grid(axis="y", color="#d9ddd9", linewidth=0.65)
    axis.set_axisbelow(True)
    for spine in axis.spines.values():
        spine.set_color("#a6aba5")


def progress(source, destination):
    fig, axes = page("Владения и недельный предел K", "Одна и та же карта Павлодарской области · шесть синтетических профилей", 3, 2, 8.2)
    series = []
    for axis, (name, title) in zip(axes.flat, NAMES.items()):
        rows = source[name]
        weeks = [int(row["week"]) for row in rows]
        cells = [int(row["cells"]) for row in rows]
        cap = [int(row["K"]) for row in rows]
        lost = [(int(row["week"]), int(row["cells"])) for row in rows if int(row["lost"])]
        style(axis, title)
        limit, = axis.plot(weeks, cap, color=LIMIT, linewidth=1.3, linestyle=(0, (4, 3)), label="Предел K")
        lands, = axis.plot(weeks, cells, color=COLORS[0], linewidth=1.65, label="Владения")
        losses = axis.scatter([point[0] for point in lost], [point[1] for point in lost], s=11,
                              color=DAMAGE, zorder=3, label="Неделя с потерями")
        series = [lands, limit, losses]
        axis.set(xlim=(1, 156), ylim=(0, 170), xticks=HORIZONS, yticks=[5, 40, 80, 120, 160])
    fig.legend(handles=series, loc="lower center", ncol=3, frameon=False, bbox_to_anchor=(0.5, 0.033))
    fig.savefig(destination / "territories.png", dpi=133)
    plt.close(fig)


def resources(source, destination):
    fig, axes = page("Запасы четырёх ресурсов", "Остатки после расчёта и покупок · без постройки дворца в основных сериях", 2, 2, 6.7)
    for axis, (key, title) in zip(axes.flat, RESOURCES.items()):
        style(axis, title)
        for (name, label), color in zip(NAMES.items(), COLORS):
            rows = source[name]
            axis.plot([int(row["week"]) for row in rows], [int(row[key]) for row in rows],
                      linewidth=1.35, alpha=0.9, color=color, label=label)
        axis.set(xlim=(1, 156), xticks=HORIZONS)
    fig.subplots_adjust(bottom=0.16)
    handles, labels = axes.flat[0].get_legend_handles_labels()
    fig.legend(handles, labels, loc="lower center", ncol=3, frameon=False, bbox_to_anchor=(0.5, 0.03))
    fig.savefig(destination / "resources.png", dpi=133)
    plt.close(fig)


def tables(summary, directory):
    with (directory / "horizons.csv").open("w", encoding="utf-8", newline="") as stream:
        out = csv.writer(stream, lineterminator="\n")
        out.writerow(["profile", "week", "cells", "K", "fortresses", *RESOURCES, "first_full"])
        for profile, result in summary["profiles"].items():
            for week in HORIZONS:
                row = result["milestones"][str(week)]
                out.writerow([profile, week, row["cells"], row["K"], len(row["fortresses"]),
                              *(row["resources"][key] for key in RESOURCES), result["first_full"]])
    with (directory / "buildings.csv").open("w", encoding="utf-8", newline="") as stream:
        out = csv.writer(stream, lineterminator="\n")
        out.writerow(["policy", "target_level", "first_full", "gold_cost_including_palace",
                      "provisions_cost_including_palace", "credited_gold", "credited_provisions",
                      "credited_logistics", "capture_power", "standing_discount", "logistics_discount"])
        for key in BUILDINGS:
            row = summary["buildings"][key]
            out.writerow([key, row["target_level"], row["first_full"], row["totals"]["building"]["gold"],
                          row["totals"]["building"]["provisions"], row["building_income"]["gold"],
                          row["building_income"]["provisions"], row["building_income"]["logistics"],
                          row["purchase"]["power_spent"], row["purchase"]["standing_savings"],
                          row["purchase"]["logistics_savings"]])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="Directory containing summary.json and weekly.csv")
    directory = parser.parse_args().directory
    with (directory / "summary.json").open(encoding="utf-8") as stream:
        summary = json.load(stream)
    with (directory / "weekly.csv").open(encoding="utf-8", newline="") as stream:
        profiles = {key: [] for key in NAMES}
        for row in csv.DictReader(stream):
            profiles[row["profile"]].append(row)
    progress(profiles, directory)
    resources(profiles, directory)
    tables(summary, directory)


if __name__ == "__main__":
    main()
