"""
背景の地図（23 区の区境界）を、スケッチ用の CSV にする。

使い方:
    ~/University/.venv/bin/python scripts/build_basemap.py

出力: TokyoRailwayBond/data/basemap.csv
    ward  区の名前
    ring  輪郭の番号（区ごと）
    x, y  平面座標（m）。座標変換は build_dataset.py と同じ
"""

import csv
import json
import math
from collections import defaultdict
from pathlib import Path

import numpy as np
import shapely
from shapely.geometry import shape
from shapely.ops import unary_union

ROOT = Path(__file__).resolve().parent.parent
RAW = ROOT / "data" / "raw"
OUT = ROOT / "TokyoRailwayBond" / "data" / "basemap.csv"

# 座標変換（build_dataset.py と同じ値にすること）
LON0, LAT0 = 139.75, 35.69
KX = math.cos(math.radians(LAT0)) * 111320.0
KY = 110574.0

SIMPLIFY_M = 25       # 輪郭の簡略化（m）
MIN_AREA_M2 = 20000   # これより小さい島などは描かない


def to_xy(coords):
    # coords: (N, 2) の配列（経度, 緯度） -> 平面座標（m）
    return np.column_stack(((coords[:, 0] - LON0) * KX, (coords[:, 1] - LAT0) * KY))


def main():
    # 区ごとにポリゴンをまとめる
    n03 = json.load(open(RAW / "N03-20250101_13_GML" / "N03-20250101_13.geojson", encoding="utf-8"))
    parts = defaultdict(list)
    for f in n03["features"]:
        name = f["properties"]["N03_004"] or ""
        if name.endswith("区"):
            parts[name].append(shapely.transform(shape(f["geometry"]), to_xy))

    # 簡略化して外周の輪郭だけ書き出す（穴は描かない）
    n_pts = 0
    with open(OUT, "w", newline="", encoding="utf-8") as fo:
        w = csv.writer(fo)
        w.writerow(["ward", "ring", "x", "y"])
        for ward, geoms in sorted(parts.items()):
            g = unary_union(geoms).simplify(SIMPLIFY_M)
            polys = list(g.geoms) if g.geom_type == "MultiPolygon" else [g]
            ring = 0
            for p in polys:
                if p.area < MIN_AREA_M2:
                    continue
                for x, y in p.exterior.coords:
                    w.writerow([ward, ring, f"{x:.0f}", f"{y:.0f}"])
                    n_pts += 1
                ring += 1
    print(f"{len(parts)} 区、{n_pts} 点 -> {OUT}")


if __name__ == "__main__":
    main()
