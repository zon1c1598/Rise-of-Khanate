"""Create a cartographic comparison of the atlas and its reference vectors."""
from __future__ import annotations

import argparse

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.lines import Line2D
from shapely.geometry import shape

from build_world import parts, polygons, prepared_geography, project, source_feature

BACKGROUND = "#f4f0e4"
LAND = "#e4e0ca"
BORDER = "#56614d"
RIVER = "#176e88"
LAKES = "#5ca4b0"
REFERENCE = "#9e6041"
TEXT = "#263b38"

LABEL_OFFSETS = {
    "pavlodar": (10, 7), "atameken": (-10, -7), "aksu": (10, -8),
    "ekibastuz": (-10, -7), "bayanaul": (-9, -7), "aktogay": (-9, -8),
    "irtyshsk": (10, -4), "zhelezinka": (9, 7), "terenkol": (8, 8),
    "sharbakty": (-9, 8), "akku": (10, -5),
}


def ring(axis, geometry, *, color, linewidth, linestyle="-", zorder=2):
    for polygon in polygons(geometry):
        for outline in (polygon.exterior, *polygon.interiors):
            axis.plot(*outline.xy, color=color, linewidth=linewidth,
                      linestyle=linestyle, zorder=zorder)


def traces(axis, geometry, *, color, linewidth, linestyle="-", zorder=3):
    for line in parts(geometry, "LineString"):
        axis.plot(*line.xy, color=color, linewidth=linewidth,
                  linestyle=linestyle, zorder=zorder)


def scales(axis, km):
    left, right = axis.get_xlim()
    bottom, top = axis.get_ylim()
    x = left + 0.07 * (right - left)
    y = bottom + 0.07 * (top - bottom)
    length = km * 1000
    axis.plot([x, x + length], [y, y], color=TEXT, lw=1.5)
    axis.scatter([x, x + length], [y, y], marker="|", s=40, c=TEXT)
    axis.annotate(f"{km} км", (x + length / 2, y), xytext=(0, 6),
                  textcoords="offset points", ha="center", color=TEXT, fontsize=9)
    axis.annotate("С", xy=(0.93, 0.955), xytext=(0.93, 0.87),
                  xycoords="axes fraction", textcoords="axes fraction",
                  ha="center", color=TEXT, fontsize=13,
                  arrowprops={"color": TEXT, "width": 1.2, "headwidth": 8})


def main(filename):
    region, rivers, lakes, settlements = prepared_geography()
    other_border = project(shape(source_feature("reference_boundary.geojson")["geometry"]))
    other_river = project(shape(source_feature("reference_irtysh.geojson")["geometry"])).intersection(region)
    figure, (overview, field) = plt.subplots(1, 2, figsize=(13.6, 8.4), facecolor=BACKGROUND)
    figure.subplots_adjust(top=0.835, bottom=0.13, left=0.046, right=0.96, wspace=0.09)
    figure.text(0.05, 0.94, "Павлодарская область", color=TEXT, fontsize=28, fontweight="semibold")
    figure.text(0.05, 0.902, "Сверка границы, русла Иртыша и узлов кампании",
                color=TEXT, fontsize=12)

    for axis in (overview, field):
        axis.set_aspect("equal", adjustable="box")
        axis.set_facecolor("#ece9dc")
        axis.set_xticks([])
        axis.set_yticks([])
        for spine in axis.spines.values():
            spine.set_color("#b3b0a1")
        for polygon in polygons(region):
            axis.fill(*polygon.exterior.xy, color=LAND, linewidth=0, zorder=1)
        ring(axis, region, color=BORDER, linewidth=1.05)
        ring(axis, other_border, color=REFERENCE, linewidth=0.8, linestyle=(0, (3, 3)))
        for _, lake in lakes:
            for polygon in polygons(lake):
                axis.fill(*polygon.exterior.xy, color=LAKES, linewidth=0, zorder=2)
        for _, river in rivers:
            traces(axis, river, color=RIVER, linewidth=1.1)
        traces(axis, other_river, color=REFERENCE, linewidth=0.75, linestyle=(0, (2, 3)), zorder=4)
        for settlement in settlements:
            site = settlement["properties"]
            point = project(shape(settlement["geometry"]))
            id_ = site["id"].removeprefix("kz_pvl_")
            dx, dy = LABEL_OFFSETS[id_]
            axis.scatter(point.x, point.y, s=37 if id_ == "pavlodar" else 23,
                         c=TEXT, edgecolors=BACKGROUND, linewidths=0.8, zorder=5, clip_on=True)
            axis.annotate(site["name"], (point.x, point.y), xytext=(dx, dy),
                          textcoords="offset points", ha="right" if dx < 0 else "left",
                          color=TEXT, fontsize=9, zorder=6, annotation_clip=True,
                          bbox={"boxstyle": "square,pad=0.18", "fc": BACKGROUND, "ec": "none", "alpha": 0.9})

    west, south, east, north = region.bounds
    overview.set_xlim(west - 23000, east + 29000)
    overview.set_ylim(south - 22000, north + 16000)
    overview.set_title("Обзор области", loc="left", pad=10, color=TEXT, fontsize=13)
    scales(overview, 75)
    field.set_xlim(-45000, 81000)
    field.set_ylim(-47000, 52000)
    field.set_title("Павлодар, Атамекен и Аксу", loc="left", pad=10, color=TEXT, fontsize=13)
    scales(field, 25)

    figure.legend(handles=[
        Line2D([0], [0], color=BORDER, label="Граница Who’s On First"),
        Line2D([0], [0], color=RIVER, label="Ось русла HydroRIVERS"),
        Line2D([0], [0], color=REFERENCE, linestyle="--", label="Сверка Natural Earth 1:10 млн"),
        Line2D([0], [0], color=LAKES, lw=6, label="Озёра Natural Earth"),
    ], loc="lower left", bbox_to_anchor=(0.05, 0.07), frameon=False, ncol=4, fontsize=9)
    figure.text(0.05, 0.041, "Узлы © OpenStreetMap contributors · WGS 84 / локальная поперечная проекция Меркатора",
                fontsize=9, color=TEXT)
    figure.savefig(filename, dpi=150, facecolor=BACKGROUND)
    plt.close(figure)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output")
    main(parser.parse_args().output)
