"""
駅名の読み（駅名検索用）を CSV にする。

使い方:
    ~/University/.venv/bin/python scripts/build_yomi.py

入力: TokyoRailwayBond/data/nodes.csv（build_dataset.py の出力）
出力: TokyoRailwayBond/data/station_yomi.csv
    id      ノード番号
    name    駅名
    yomi    読み（ひらがな）
    romaji  読みのローマ字（ヘボン式、小文字）

読みは pykakasi で付け、誤るものは FIX で直す（2026-12-15 に全 251 駅を目で確認）。
"""

import csv
from pathlib import Path

import pykakasi

ROOT = Path(__file__).resolve().parent.parent
NODES = ROOT / "TokyoRailwayBond" / "data" / "nodes.csv"
OUT = ROOT / "TokyoRailwayBond" / "data" / "station_yomi.csv"

# pykakasi が誤る読み
FIX = {
    "新高円寺": "しんこうえんじ",
    "南阿佐ヶ谷": "みなみあさがや",
    "阿佐ヶ谷": "あさがや",
    "新中野": "しんなかの",
    "四ツ谷": "よつや",
    "西ヶ原": "にしがはら",
    "月島": "つきしま",
    "江戸川橋": "えどがわばし",
    "赤羽橋": "あかばねばし",
    "三ノ輪": "みのわ",
    "新富町": "しんとみちょう",
    "宝町": "たからちょう",
    "岩本町": "いわもとちょう",
    "小川町": "おがわまち",
    "菊川": "きくかわ",
    "戸越": "とごし",
    "中延": "なかのぶ",
    "馬込": "まごめ",
    "西高島平": "にしたかしまだいら",
    "新高島平": "しんたかしまだいら",
    "高島平": "たかしまだいら",
    "蓮根": "はすね",
    "西大島": "にしおおじま",
    "東大島": "ひがしおおじま",
    "大島": "おおじま",
    "新江古田": "しんえごた",
    "豊島園": "としまえん",
    "若松河田": "わかまつかわだ",
    "金町": "かなまち",
    "新日本橋": "しんにほんばし",
    "上中里": "かみなかざと",
    "浮間舟渡": "うきまふなど",
    "雑司が谷": "ぞうしがや",
}


def main():
    kks = pykakasi.kakasi()
    with open(NODES, encoding="utf-8") as f:
        rows = list(csv.DictReader(f))

    with open(OUT, "w", newline="", encoding="utf-8") as fo:
        w = csv.writer(fo)
        w.writerow(["id", "name", "yomi", "romaji"])
        for r in rows:
            name = r["name"]
            yomi = FIX.get(name) or "".join(t["hira"] for t in kks.convert(name))
            romaji = "".join(t["hepburn"] for t in kks.convert(yomi)).lower()
            w.writerow([r["id"], name, yomi, romaji])
    print(f"{len(rows)} 駅 -> {OUT}")


if __name__ == "__main__":
    main()
