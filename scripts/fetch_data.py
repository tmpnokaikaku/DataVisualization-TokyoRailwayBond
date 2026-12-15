"""
生データを data/raw/ にダウンロードする。

使い方:
    ~/University/.venv/bin/python scripts/fetch_data.py

既にあるファイルは取り直さない（--force で取り直す）。
"""

import sys
import urllib.request
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RAW = ROOT / "data" / "raw"

KSJ = "https://nlftp.mlit.go.jp/ksj/gml/data"
GIS = "https://www.e-stat.go.jp/gis/statmap-search/data"

# (保存名, URL, zip を展開するか)
SOURCES = [
    # 国土数値情報: 鉄道 2024 年版（駅・路線の形）
    ("N02-24_GML.zip", f"{KSJ}/N02/N02-24/N02-24_GML.zip", True),
    # 国土数値情報: 行政区域 東京都 2025-01-01
    ("N03-20250101_13_GML.zip", f"{KSJ}/N03/N03-2025/N03-20250101_13_GML.zip", True),
    # 国土数値情報: 駅別乗降客数 2025 年整備版（2011-2024 年度）
    ("S12-25_GML.zip", f"{KSJ}/S12/S12-25/S12-25_GML.zip", True),
    # 国土数値情報: 地価公示 東京都 2021 年・2025 年
    ("L01-21_13_GML.zip", f"{KSJ}/L01/L01-21/L01-21_13_GML.zip", True),
    ("L01-25_13_GML.zip", f"{KSJ}/L01/L01-25/L01-25_13_GML.zip", True),
    # 第 13 回大都市交通センサス 初乗り・最終降車駅間移動人員（2021 年）
    ("census13_od.xlsx",
     "https://www.e-stat.go.jp/stat-search/file-download?statInfId=000040443413&fileKind=0", False),
    # 令和 2 年国勢調査 500 m メッシュ 人口及び世帯（JGD2011、1 次メッシュ 5339）
    ("mesh_T001141_pop2020_5339.zip", f"{GIS}?statsId=T001141&code=5339&downloadType=2", True),
    # 令和 3 年経済センサス-活動調査 500 m メッシュ 産業別事業所数・従業者数（JGD2011、5339）
    ("mesh_T001162_emp2021_5339.zip", f"{GIS}?statsId=T001162&code=5339&downloadType=2", True),
    # 国交省 都市部の路線における最混雑区間の混雑率（令和 3 年度）。値は手で line_params.csv に転記
    ("congestion_2021_shiryo3.pdf", "https://www.mlit.go.jp/report/press/content/001492054.pdf", False),
]


def download(name, url, unzip, force):
    # 1 ファイルをダウンロードし、必要なら同名フォルダに展開する
    dest = RAW / name
    if dest.exists() and not force:
        print(f"skip  {name}")
        return
    print(f"get   {name}")
    req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
    with urllib.request.urlopen(req) as r:
        dest.write_bytes(r.read())
    if unzip:
        out = RAW / dest.stem
        out.mkdir(exist_ok=True)
        with zipfile.ZipFile(dest) as z:
            z.extractall(out)


def main():
    force = "--force" in sys.argv
    RAW.mkdir(parents=True, exist_ok=True)
    for name, url, unzip in SOURCES:
        download(name, url, unzip, force)


if __name__ == "__main__":
    main()
