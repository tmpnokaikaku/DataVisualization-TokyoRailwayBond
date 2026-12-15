"""
data/raw/ の生データから、Processing スケッチ用の CSV を作る。

使い方:
    ~/University/.venv/bin/python scripts/fetch_data.py     # 先に生データを取得
    ~/University/.venv/bin/python scripts/build_dataset.py

出力（TokyoRailwayBond/data/）:
    lines.csv  路線（色・平均速度・公表混雑率）
    nodes.csv  ノード（駅。乗換駅は 1 つにまとめる）と駅単体の指標
    edges.csv  エッジ（隣り合う駅の区間）と区間の指標
    pairs.csv  全ノードペアの所要時間、OD、重力モデル残差
    build_report.txt  加工の記録（対応付けできなかった駅名、回帰係数など）

方法は docs/plan.md に従う。
"""

import csv
import heapq
import json
import math
import re
import statistics
from collections import defaultdict
from pathlib import Path

import numpy as np
import openpyxl
from shapely.geometry import Point, box, shape
from shapely.ops import unary_union

from pair_metrics import deviance_residual, fit_gravity_dc, shortest_times

ROOT = Path(__file__).resolve().parent.parent
RAW = ROOT / "data" / "raw"
MANUAL = ROOT / "data" / "manual"
OUT = ROOT / "TokyoRailwayBond" / "data"

# ---------------------------------------------------------------
# 定数（plan.md の決めごと）
# ---------------------------------------------------------------
MERGE_SAME_NAME_M = 350      # 同じ駅名をまとめる距離
MERGE_MANUAL_M = 700         # 手で直す駅（池袋など）に許す距離
# 350 m を超えても 1 ノードにまとめる駅名（同じ駅名で乗換駅として扱われているもの）
MANUAL_MERGE_NAMES = {"池袋", "新宿", "東京", "大手町", "両国", "飯田橋"}
CATCHMENT_M = 800            # 駅の周りの範囲（半径）
TRANSFER_MIN = 5.0           # 乗換時間（分）
# JR は公式線名で路線を分けているので、直通運転している線どうしの乗り継ぎは乗換 0 分にする
# （駅名, 路線 a, 路線 b）。山手線の一周（品川・東京・田端）、京浜東北線（東京）、横須賀・総武快速線（東京）、
# 埼京線（池袋）、中央・総武緩行線（御茶ノ水）、常磐線の上野発着（日暮里）
THROUGH = [("品川", "JR_TOKAIDO", "JR_YAMANOTE"), ("東京", "JR_TOKAIDO", "JR_TOHOKU"),
           ("東京", "JR_TOKAIDO", "JR_SOBU"), ("田端", "JR_TOHOKU", "JR_YAMANOTE"),
           ("池袋", "JR_AKABANE", "JR_YAMANOTE"), ("御茶ノ水", "JR_CHUO", "JR_SOBU"),
           ("日暮里", "JR_JOBAN", "JR_TOHOKU")]
# 国土数値情報に無い区間（ノードの単位で足す）。中央線は東京が起点だが、データでは神田から西しかない
MANUAL_NODE_EDGES = [("東京", "神田", "JR_CHUO")]
# 重力モデル（二重制約）: 残差を出す OD の下限（人/日）と、パラメータの探索範囲
GRAVITY_MIN_OD = 20
GRAVITY_BETAS = np.round(np.arange(0.2, 1.61, 0.1), 2)
GRAVITY_C_SAME = np.round(np.arange(0.25, 2.51, 0.25), 2)
GRAVITY_C_CROSS = np.round(np.arange(0.25, 3.01, 0.25), 2)

# 平面座標への変換（23 区の中心付近を原点とする正距円筒図法。単位 m）
LON0, LAT0 = 139.75, 35.69
KX = math.cos(math.radians(LAT0)) * 111320.0
KY = 110574.0


def to_xy(lon, lat):
    return ((lon - LON0) * KX, (lat - LAT0) * KY)


def norm_name(s):
    # 駅名の表記ゆれをそろえる（括弧書き・空白・ヶ/ケ）
    s = re.sub(r"[（(〈<].*?[）)〉>]", "", s)
    s = s.replace("ヶ", "ケ").replace("ヵ", "カ").replace("　", "").replace(" ", "")
    return s


report = []


def log(*a):
    msg = " ".join(str(x) for x in a)
    print(msg)
    report.append(msg)


# ---------------------------------------------------------------
# 1. 路線の設定（手入力の値）を読む
# ---------------------------------------------------------------
lines = {}
n02_to_line = {}
with open(MANUAL / "line_params.csv", encoding="utf-8") as f:
    for r in csv.DictReader(f):
        r["speed_kmh"] = float(r["ref_km"]) / float(r["ref_min"]) * 60.0
        lines[r["line_id"]] = r
        for n in r["n02_lines"].split(";"):
            n02_to_line[(r["operator"], n)] = r["line_id"]
log(f"路線数: {len(lines)}")

# ---------------------------------------------------------------
# 2. 23 区のポリゴン
# ---------------------------------------------------------------
n03 = json.load(open(RAW / "N03-20250101_13_GML" / "N03-20250101_13.geojson", encoding="utf-8"))
ku_poly = unary_union([shape(f["geometry"]) for f in n03["features"]
                       if (f["properties"]["N03_004"] or "").endswith("区")])

# ---------------------------------------------------------------
# 3. 駅と線路（対象路線だけ）
# ---------------------------------------------------------------
n02_dir = RAW / "N02-24_GML" / "UTF-8"
st_feats = json.load(open(n02_dir / "N02-24_Station.geojson", encoding="utf-8"))["features"]
sec_feats = json.load(open(n02_dir / "N02-24_RailroadSection.geojson", encoding="utf-8"))["features"]

stations = []  # 路線ごとの駅
for f in st_feats:
    p = f["properties"]
    key = (p["N02_004"], p["N02_003"])
    if key not in n02_to_line or p["N02_002"] == "1":
        continue
    g = shape(f["geometry"])
    c = g.centroid
    stations.append(dict(
        sid=len(stations), op=p["N02_004"], n02line=p["N02_003"], line=n02_to_line[key],
        name=p["N02_005"], nname=norm_name(p["N02_005"]), grp=p["N02_005g"],
        lon=c.x, lat=c.y, xy=to_xy(c.x, c.y), coords=[tuple(map(float, xy)) for xy in g.coords],
        in23=ku_poly.contains(c)))
log(f"対象路線の駅（路線ごと、23 区外を含む）: {len(stations)}")


# ---------------------------------------------------------------
# 4. 線路の形から、同じ路線で隣り合う駅と線路沿いの距離を求める
# ---------------------------------------------------------------
def vkey(c):
    return (round(c[0], 6), round(c[1], 6))


def seg_len(a, b):
    ax, ay = to_xy(*a)
    bx, by = to_xy(*b)
    return math.hypot(ax - bx, ay - by)


adjacent = {}  # (sid_a, sid_b) -> 距離 m（sid_a < sid_b）
for (op, n02line), line_id in n02_to_line.items():
    # 線路のグラフ（頂点 = 座標、辺 = 線分）
    graph = defaultdict(dict)

    def add_line(coords):
        for a, b in zip(coords, coords[1:]):
            ka, kb = vkey(a), vkey(b)
            if ka == kb:
                continue
            d = seg_len(a, b)
            graph[ka][kb] = min(d, graph[ka].get(kb, 1e18))
            graph[kb][ka] = graph[ka][kb]

    for f in sec_feats:
        p = f["properties"]
        if p["N02_004"] == op and p["N02_003"] == n02line:
            add_line(f["geometry"]["coordinates"])
    sts = [s for s in stations if s["op"] == op and s["n02line"] == n02line]
    for s in sts:
        add_line(s["coords"])

    # 駅の頂点が線路とつながっていなければ、最も近い線路の頂点（30 m 以内）に結ぶ
    verts = list(graph.keys())
    vxy = np.array([to_xy(*v) for v in verts])
    owner = {}
    for s in sts:
        ks = {vkey(c) for c in s["coords"]}
        for k in ks:
            owner.setdefault(k, set()).add(s["sid"])
        if all(len(graph[k]) <= 1 for k in ks):
            for k in ks:
                d = np.hypot(*(vxy - np.array(to_xy(*k))).T)
                d[d < 1e-6] = 1e18
                j = int(np.argmin(d))
                if d[j] < 30:
                    graph[k][verts[j]] = d[j]
                    graph[verts[j]][k] = d[j]

    # 各駅から線路をたどり、別の駅に着いたらそこで止める（その駅が隣の駅）
    for s in sts:
        start = {vkey(c) for c in s["coords"]}
        dist = {k: 0.0 for k in start}
        pq = [(0.0, k) for k in start]
        while pq:
            d, k = heapq.heappop(pq)
            if d > dist.get(k, 1e18):
                continue
            others = owner.get(k, set()) - {s["sid"]}
            if others and k not in start:
                for t in others:
                    a, b = sorted((s["sid"], t))
                    adjacent[(a, b)] = min(d, adjacent.get((a, b), 1e18))
                continue
            for k2, w in graph[k].items():
                nd = d + w
                if nd < dist.get(k2, 1e18):
                    dist[k2] = nd
                    heapq.heappush(pq, (nd, k2))
log(f"隣り合う駅の組（路線ごと、23 区外を含む）: {len(adjacent)}")

# 駅に寄らない並行線（急行線など）をたどると、途中駅を飛ばした区間ができる。
# 同じ路線のほかの駅を経由しても 1.2 倍以内の距離で行ける区間は、飛ばし区間として取り除く
REDUNDANT_RATIO = 1.2
#（1 つの駅が複数の地物に分かれていることがあるので、駅名の単位で判定する）
sid_info = {s["sid"]: s for s in stations}
by_line = defaultdict(dict)
for (a, b), d in adjacent.items():
    na, nb = sorted((sid_info[a]["nname"], sid_info[b]["nname"]))
    if na == nb:
        continue
    k = (sid_info[a]["n02line"], sid_info[a]["op"])
    by_line[k][(na, nb)] = min(d, by_line[k].get((na, nb), 1e18))
removed = []
for key, ed in by_line.items():
    g = defaultdict(dict)
    for (a, b), d in ed.items():
        g[a][b] = d
        g[b][a] = d
    for (a, b), d in sorted(ed.items(), key=lambda x: -x[1]):
        # この区間を使わない最短距離
        dist = {a: 0.0}
        pq = [(0.0, a)]
        while pq:
            x, k = heapq.heappop(pq)
            if x > dist.get(k, 1e18) or x > d * REDUNDANT_RATIO:
                continue
            for k2, w in g[k].items():
                if (k, k2) in ((a, b), (b, a)):
                    continue
                if x + w < dist.get(k2, 1e18):
                    dist[k2] = x + w
                    heapq.heappush(pq, (x + w, k2))
        if dist.get(b, 1e18) <= d * REDUNDANT_RATIO:
            del g[a][b], g[b][a]
            removed.append((key, a, b))


def drop_pair(n02line, op, x, y):
    # 駅名 x, y の間の区間（同じ路線）をすべて除く
    hit = [k for k in adjacent
           if sid_info[k[0]]["n02line"] == n02line and sid_info[k[0]]["op"] == op
           and {sid_info[k[0]]["nname"], sid_info[k[1]]["nname"]} == {norm_name(x), norm_name(y)}]
    for k in hit:
        del adjacent[k]
    return len(hit)


for (n02line, op), a, b in removed:
    drop_pair(n02line, op, a, b)
log(f"飛ばし区間として除いた組: {len(removed)}")
log("  " + ", ".join(f"{a}-{b}" for _, a, b in removed))

# 手で直す区間（線路の形からは正しく求まらないもの）
# - 尾久は宇都宮・高崎線だけの駅で、隣の停車駅は上野と赤羽
# - 西大井と大井町の間に旅客列車は走らない
# - 総武線の馬喰町（快速線）の隣は新日本橋と錦糸町
MANUAL_REMOVE = [("東北線", "尾久", "東十条"), ("東北線", "尾久", "王子"), ("東北線", "尾久", "上中里"),
                 ("東北線", "尾久", "日暮里"), ("東海道線", "西大井", "大井町"),
                 ("総武線", "馬喰町", "浅草橋"), ("総武線", "馬喰町", "両国")]
MANUAL_ADD = [("東北線", "尾久", "赤羽"), ("東北線", "尾久", "上野"), ("総武線", "馬喰町", "錦糸町")]


def sid_of(n02line, name):
    return next(s["sid"] for s in stations
                if s["op"] == "東日本旅客鉄道" and s["n02line"] == n02line and s["name"] == name)


for line_name, x, y in MANUAL_REMOVE:
    if drop_pair(line_name, "東日本旅客鉄道", x, y):
        log(f"  手で除いた区間: {x}-{y}（{line_name}）")
for line_name, x, y in MANUAL_ADD:
    a, b = sorted((sid_of(line_name, x), sid_of(line_name, y)))
    # 線路沿いの距離は求めず、直線距離の 1.1 倍で近似する
    adjacent[(a, b)] = math.dist(sid_info[a]["xy"], sid_info[b]["xy"]) * 1.1
    log(f"  手で足した区間: {x}-{y}（{line_name}）")

# ---------------------------------------------------------------
# 5. 23 区内の駅を、乗換駅ごとに 1 ノードにまとめる
# ---------------------------------------------------------------
inside = [s for s in stations if s["in23"]]
parent = {s["sid"]: s["sid"] for s in inside}


def find(a):
    while parent[a] != a:
        parent[a] = parent[parent[a]]
        a = parent[a]
    return a


merge_log = []
for i, a in enumerate(inside):
    for b in inside[i + 1:]:
        d = math.dist(a["xy"], b["xy"])
        same = a["nname"] == b["nname"]
        lim = MERGE_MANUAL_M if a["nname"] in MANUAL_MERGE_NAMES else MERGE_SAME_NAME_M
        if same and d <= lim:
            if d > MERGE_SAME_NAME_M:
                merge_log.append(f"  手で直した統合: {a['name']} ({a['line']} / {b['line']}) {d:.0f} m")
            parent[find(a["sid"])] = find(b["sid"])
        elif same and d <= 1500:
            merge_log.append(f"  同名だが別ノード: {a['name']} ({a['line']} / {b['line']}) {d:.0f} m")
for m in sorted(set(merge_log)):
    log(m)

groups = defaultdict(list)
for s in inside:
    groups[find(s["sid"])].append(s)

nodes = []
sid_to_node = {}
for root, ss in groups.items():
    nid = len(nodes)
    lon = sum(s["lon"] for s in ss) / len(ss)
    lat = sum(s["lat"] for s in ss) / len(ss)
    names = defaultdict(int)
    for s in ss:
        names[s["name"]] += 1
    nodes.append(dict(
        id=nid, name=max(names, key=names.get), nname=ss[0]["nname"], lon=lon, lat=lat,
        xy=to_xy(lon, lat), lines=sorted({s["line"] for s in ss}), ops=sorted({s["op"] for s in ss})))
    for s in ss:
        sid_to_node[s["sid"]] = nid
log(f"ノード数: {len(nodes)}")

# ---------------------------------------------------------------
# 6. エッジ（両端が 23 区内の隣り合う駅）
# ---------------------------------------------------------------
sid_line = {s["sid"]: s["line"] for s in stations}
edge_map = {}
for (a, b), d in adjacent.items():
    if a not in sid_to_node or b not in sid_to_node:
        continue
    u, v = sorted((sid_to_node[a], sid_to_node[b]))
    if u == v:
        continue
    line_id = sid_line[a]
    key = (u, v, line_id)
    edge_map[key] = min(d, edge_map.get(key, 1e18))

node_by_name = {n["name"]: n["id"] for n in nodes}
for x, y, line_id in MANUAL_NODE_EDGES:
    u, v = sorted((node_by_name[x], node_by_name[y]))
    if any(k[0] == u and k[1] == v and k[2] == line_id for k in edge_map):
        log(f"  手で足す予定の区間 {x}-{y}（{line_id}）は既にある")
        continue
    # 線路沿いの距離は求めず、直線距離の 1.1 倍で近似する
    edge_map[(u, v, line_id)] = math.dist(nodes[u]["xy"], nodes[v]["xy"]) * 1.1
    for n in (u, v):
        if line_id not in nodes[n]["lines"]:
            nodes[n]["lines"] = sorted(nodes[n]["lines"] + [line_id])
    log(f"  手で足した区間（ノード）: {x}-{y}（{line_id}）{edge_map[(u, v, line_id)]:.0f} m")

edges = []
for (u, v, line_id), d in sorted(edge_map.items()):
    t = d / 1000.0 / lines[line_id]["speed_kmh"] * 60.0
    edges.append(dict(id=len(edges), u=u, v=v, line=line_id, dist_m=d, time_min=t, vol=0.0))
log(f"エッジ数: {len(edges)}")
for e in edges:
    if e["dist_m"] > 3000:
        log(f"  長い区間: {nodes[e['u']]['name']}-{nodes[e['v']]['name']} ({e['line']}) {e['dist_m']:.0f} m")

# 孤立ノード・連結成分の確認
adj_nodes = defaultdict(set)
for e in edges:
    adj_nodes[e["u"]].add(e["v"])
    adj_nodes[e["v"]].add(e["u"])
seen, comps = set(), []
for n in nodes:
    if n["id"] in seen:
        continue
    stack, comp = [n["id"]], []
    seen.add(n["id"])
    while stack:
        x = stack.pop()
        comp.append(x)
        for y in adj_nodes[x]:
            if y not in seen:
                seen.add(y)
                stack.append(y)
    comps.append(comp)
comps.sort(key=len, reverse=True)
log(f"連結成分: {[len(c) for c in comps]}")
for c in comps[1:]:
    log("  主成分から離れたノード: " + ", ".join(f"{nodes[i]['name']}({'/'.join(nodes[i]['lines'])})" for i in c))

# ---------------------------------------------------------------
# 7. 乗降客数（2021 年度・2024 年度）
#    重複コードが 1（重複なし）の値を、ノードごとに合計する
# ---------------------------------------------------------------
YEAR_COLS = {2021: (46, 49), 2024: (58, 61)}  # (重複コード, 乗降客数) の属性番号
s12 = json.load(open(RAW / "S12-25_GML" / "S12-25_GML" / "UTF-8" / "S12-25_NumberOfPassengers.geojson",
                     encoding="utf-8"))["features"]
scope_ops = {r["operator"] for r in lines.values()}
for n in nodes:
    n["pass2021"] = 0
    n["pass2024"] = 0
unmatched_s12 = []
for f in s12:
    p = f["properties"]
    if p["S12_002"] not in scope_ops or (p["S12_002"], p["S12_003"]) not in n02_to_line:
        continue
    c = shape(f["geometry"]).centroid
    if not ku_poly.contains(c):
        continue
    xy = to_xy(c.x, c.y)
    nn = norm_name(p["S12_001"])
    cand = [n for n in nodes if n["nname"] == nn and math.dist(n["xy"], xy) < MERGE_MANUAL_M]
    if not cand:
        unmatched_s12.append(p["S12_001"])
        continue
    n = min(cand, key=lambda n: math.dist(n["xy"], xy))
    for y, (dup, val) in YEAR_COLS.items():
        if p[f"S12_{dup:03d}"] == 1 and p[f"S12_{val:03d}"]:
            n[f"pass{y}"] += p[f"S12_{val:03d}"]
log(f"乗降客数で対応付けできなかった駅: {sorted(set(unmatched_s12))}")
# 対象外の事業者（東急など）の駅にまとめて計上されている駅は 0 になる。欠損として扱う
for y in YEAR_COLS:
    missing = [n["name"] for n in nodes if n[f"pass{y}"] == 0]
    log(f"乗降客数が欠損のノード({y}): {missing}")
    for n in nodes:
        if n[f"pass{y}"] == 0:
            n[f"pass{y}"] = float("nan")

# ---------------------------------------------------------------
# 8. 地価（半径 800 m 以内の公示地点の中央値。無ければ最寄りの地点）
# ---------------------------------------------------------------
def load_land(path, year_key, price_key):
    pts = []
    for f in json.load(open(path, encoding="utf-8"))["features"]:
        p = f["properties"]
        lon, lat = f["geometry"]["coordinates"]
        pts.append((to_xy(lon, lat), float(p[price_key])))
    return pts


land = {
    2021: load_land(RAW / "L01-21_13_GML" / "L01-21_13_GML" / "L01-21_13.geojson", "L01_005", "L01_006"),
    2025: load_land(RAW / "L01-25_13_GML" / "L01-25_13_GML" / "L01-25_13.geojson", "L01_007", "L01_008"),
}
for y, pts in land.items():
    arr = np.array([p[0] for p in pts])
    val = np.array([p[1] for p in pts])
    nearest_only = 0
    for n in nodes:
        d = np.hypot(arr[:, 0] - n["xy"][0], arr[:, 1] - n["xy"][1])
        within = val[d <= CATCHMENT_M]
        if len(within):
            n[f"land{y}"] = float(np.median(within))
        else:
            n[f"land{y}"] = float(val[int(np.argmin(d))])
            nearest_only += 1
    log(f"地価 {y}: 円内に地点が無く最寄り地点を使ったノード {nearest_only}")


# ---------------------------------------------------------------
# 9. メッシュ人口・従業者数（半径 800 m の円に面積比で配分）
# ---------------------------------------------------------------
def mesh4_bounds(code):
    # 4 次メッシュ（500 m）コード -> (lon0, lat0, lon1, lat1)
    c = str(code)
    lat = int(c[0:2]) / 1.5
    lon = int(c[2:4]) + 100
    lat += int(c[4]) * (5 / 60)
    lon += int(c[5]) * (7.5 / 60)
    lat += int(c[6]) * (30 / 3600)
    lon += int(c[7]) * (45 / 3600)
    q = int(c[8])
    if q in (3, 4):
        lat += 15 / 3600
    if q in (2, 4):
        lon += 22.5 / 3600
    return lon, lat, lon + 22.5 / 3600, lat + 15 / 3600


def load_mesh(txt, col):
    vals = {}
    with open(txt, encoding="cp932") as f:
        rows = list(csv.reader(f))
    head = rows[0]
    j = head.index(col)
    for r in rows[2:]:
        if not r or not r[0].isdigit():
            continue
        v = r[j]
        vals[r[0]] = float(v) if v not in ("", "*", "-") else 0.0
    return vals


pop = load_mesh(RAW / "mesh_T001141_pop2020_5339" / "tblT001141H5339.txt", "T001141001")
emp = load_mesh(RAW / "mesh_T001162_emp2021_5339" / "tblT001162H5339.txt", "T001162022")
mesh_poly = {}
for code in set(pop) | set(emp):
    lon0, lat0, lon1, lat1 = mesh4_bounds(code)
    x0, y0 = to_xy(lon0, lat0)
    x1, y1 = to_xy(lon1, lat1)
    mesh_poly[code] = box(x0, y0, x1, y1)
codes = list(mesh_poly)
centers = np.array([mesh_poly[c].centroid.coords[0] for c in codes])
for n in nodes:
    circle = Point(n["xy"]).buffer(CATCHMENT_M, 64)
    d = np.hypot(centers[:, 0] - n["xy"][0], centers[:, 1] - n["xy"][1])
    sp, se = 0.0, 0.0
    for i in np.where(d < CATCHMENT_M + 600)[0]:
        poly = mesh_poly[codes[i]]
        frac = poly.intersection(circle).area / poly.area
        if frac > 0:
            sp += pop.get(codes[i], 0.0) * frac
            se += emp.get(codes[i], 0.0) * frac
    n["pop2020"] = sp
    n["emp2021"] = se
    n["daynight"] = se / sp if sp > 0 else float("nan")
log(f"昼夜間人口比（従業者/夜間人口）: 最小 {min(n['daynight'] for n in nodes):.2f} 最大 {max(n['daynight'] for n in nodes):.2f}")

# ---------------------------------------------------------------
# 10. 所要時間: 全ノードペアの最短時間と乗換回数（pair_metrics.shortest_times）
#     状態 = (ノード, 路線)。同じノードで路線を変えると 5 分。JR の直通の組（THROUGH）は 0 分で乗換に数えない
# ---------------------------------------------------------------
through = set()
for name, la, lb in THROUGH:
    n = node_by_name[name]
    if la not in nodes[n]["lines"] or lb not in nodes[n]["lines"]:
        raise SystemExit(f"THROUGH の路線がノードに無い: {name} {la} {lb}")
    through.add((n, frozenset((la, lb))))
line_operator = {lid: L["operator"] for lid, L in lines.items()}
N = len(nodes)
T, XT, QT, path_edges = shortest_times(N, edges, line_operator, through, TRANSFER_MIN)
log(f"所要時間: 最大 {np.nanmax(T[np.isfinite(T)]):.1f} 分、到達できないペア {int((~np.isfinite(T)).sum())}")
iu = np.triu_indices(N, 1)
log(f"乗換回数（全ペア）: 同じ事業者内 平均 {XT[iu].mean():.2f}、事業者またぎ 平均 {QT[iu].mean():.2f}")
for x, y in [("秋葉原", "渋谷"), ("品川", "上野"), ("東京", "新宿"), ("上野", "新宿")]:
    u, v = node_by_name[x], node_by_name[y]
    log(f"  {x}-{y}: {T[u, v]:.1f} 分、乗換 {int(XT[u, v])} + 事業者またぎ {int(QT[u, v])}")


# ---------------------------------------------------------------
# 11. 駅間 OD（2021 年）をノードペアに集計
# ---------------------------------------------------------------
OD_OP = {"東日本旅客鉄道": "東日本旅客鉄道", "東京地下鉄": "東京地下鉄", "東京都交通局": "東京都"}
name_op_to_node = {}
for s in inside:
    name_op_to_node.setdefault((s["op"], s["nname"]), sid_to_node[s["sid"]])

wb = openpyxl.load_workbook(RAW / "census13_od.xlsx", read_only=True)
ws = wb["首都圏"]
od = defaultdict(float)  # (出発ノード, 到着ノード) -> 人/日
n_rows = n_used = n_secret = 0
unmatched_od = defaultdict(int)
for r in ws.iter_rows(min_row=3, values_only=True):
    if not r[0]:
        continue
    n_rows += 1
    ends = []
    for cell in r[:2]:
        op, _, name = cell.partition(" ")
        if op not in OD_OP:
            ends.append(None)
            continue
        key = (OD_OP[op], norm_name(name))
        ends.append(name_op_to_node.get(key))
        if key not in name_op_to_node:
            unmatched_od[key] += 1
    if ends[0] is None or ends[1] is None or ends[0] == ends[1]:
        continue
    if r[2] == "*":
        n_secret += 1
        continue
    od[(ends[0], ends[1])] += float(r[2])
    n_used += 1
log(f"OD: 全 {n_rows} 行、使用 {n_used} 行（両端が範囲内）、範囲内で秘匿 {n_secret} 行は 0 扱い")
log(f"OD 合計（範囲内、人/日）: {sum(od.values()):.0f}")
# 範囲内のはずの駅名で対応しなかったもの（範囲外の駅も混ざるので参考）
inside_names = {(s['op'], s['nname']) for s in inside}
log(f"OD の駅名で対応付けできなかった範囲内の駅: {sorted(k for k in inside_names if k not in name_op_to_node)}")

# ---------------------------------------------------------------
# 12. 推定区間輸送量（OD を最短時間経路に全量配分）と推定混雑度
# ---------------------------------------------------------------
for (a, b), v in od.items():
    pe = path_edges(a, b)
    if pe is None:
        continue
    for eid in pe:
        edges[eid]["vol"] += v

for line_id, L in lines.items():
    es = [e for e in edges if e["line"] == line_id]
    vmax = max((e["vol"] for e in es), default=0)
    for e in es:
        e["cong"] = float(L["cong2021"]) * e["vol"] / vmax if vmax > 0 else 0.0
    if es:
        top = max(es, key=lambda e: e["vol"])
        log(f"  {L['label']}: 推定の最大区間 {nodes[top['u']]['name']}-{nodes[top['v']]['name']} "
            f"{top['vol']:.0f} 人/日 -> 公表 {L['cong2021']}%（{L['cong_section']}）")

# ---------------------------------------------------------------
# 13. 重力モデル（二重制約、pair_metrics.fit_gravity_dc）
#     O_hat_ij = a_i a_j T_ij^(-beta) exp(-c_same X_ij - c_cross Q_ij)
#     a は各駅の範囲内の OD の合計（行和）を保つように決める。乗降客数は使わない
#     （OD は定期外・範囲内だけなので、定期を含む乗降客数とは母集団が違うため）。
#     残差は符号付きデビアンス残差（OD が GRAVITY_MIN_OD 人/日以上の組だけ）
# ---------------------------------------------------------------
sym = {}
for (a, b), v in od.items():
    u, w = sorted((a, b))
    sym[(u, w)] = sym.get((u, w), 0.0) + v / 2.0
O = np.zeros((N, N))
for (u, w), v in sym.items():
    O[u, w] = O[w, u] = v
grav = fit_gravity_dc(O, T, XT, QT, GRAVITY_BETAS, GRAVITY_C_SAME, GRAVITY_C_CROSS)
G_hat = grav["O_hat"]
G_res = deviance_residual(O, G_hat, GRAVITY_MIN_OD)
log(f"重力モデル（二重制約）: beta={grav['beta']:.2f} c_same={grav['c_same']:.2f} c_cross={grav['c_cross']:.2f} "
    f"対数尤度={grav['loglik']:.0f} R2={grav['r2']:.3f} 残差を出した組={int(np.isfinite(G_res[iu]).sum())}")
if grav["on_edge"]:
    log(f"  注意: 探索範囲の端の値: {grav['on_edge']}（GRAVITY_* の範囲を広げる）")
order = np.argsort(-np.nan_to_num(G_res[iu], nan=-np.inf))
log("  残差の上位: " + ", ".join(f"{nodes[iu[0][i]]['name']}-{nodes[iu[1][i]]['name']}"
                                 f"({O[iu][i]:.0f}/{G_hat[iu][i]:.0f})" for i in order[:15]))
order = np.argsort(np.nan_to_num(G_res[iu], nan=np.inf))
log("  残差の下位: " + ", ".join(f"{nodes[iu[0][i]]['name']}-{nodes[iu[1][i]]['name']}"
                                 f"({O[iu][i]:.0f}/{G_hat[iu][i]:.0f})" for i in order[:10]))

# ---------------------------------------------------------------
# 14. 書き出し
# ---------------------------------------------------------------
OUT.mkdir(parents=True, exist_ok=True)


def fmt(x, nd=3):
    if isinstance(x, float):
        if not math.isfinite(x):
            return ""
        return f"{x:.{nd}f}"
    return x


with open(OUT / "lines.csv", "w", newline="", encoding="utf-8") as f:
    w = csv.writer(f)
    w.writerow(["line_id", "label", "operator", "color", "speed_kmh", "cong2021"])
    for L in lines.values():
        w.writerow([L["line_id"], L["label"], L["operator"], L["color"], fmt(L["speed_kmh"], 1), L["cong2021"]])

with open(OUT / "nodes.csv", "w", newline="", encoding="utf-8") as f:
    w = csv.writer(f)
    w.writerow(["id", "name", "lon", "lat", "x", "y", "n_lines", "lines", "pass2021", "pass2024",
                "land2021", "land2025", "pop2020", "emp2021", "daynight"])
    for n in nodes:
        w.writerow([n["id"], n["name"], fmt(n["lon"], 6), fmt(n["lat"], 6), fmt(n["xy"][0], 1),
                    fmt(n["xy"][1], 1), len(n["lines"]), ";".join(n["lines"]), fmt(float(n["pass2021"]), 0),
                    fmt(float(n["pass2024"]), 0), fmt(n["land2021"], 0), fmt(n["land2025"], 0), fmt(n["pop2020"], 0),
                    fmt(n["emp2021"], 0), fmt(n["daynight"], 3)])

with open(OUT / "edges.csv", "w", newline="", encoding="utf-8") as f:
    w = csv.writer(f)
    w.writerow(["id", "u", "v", "line_id", "dist_m", "time_min", "vol2021", "cong2021"])
    for e in edges:
        w.writerow([e["id"], e["u"], e["v"], e["line"], fmt(e["dist_m"], 0), fmt(e["time_min"], 2),
                    fmt(e["vol"], 0), fmt(e["cong"], 1)])

with open(OUT / "pairs.csv", "w", newline="", encoding="utf-8") as f:
    w = csv.writer(f)
    w.writerow(["u", "v", "time_min", "n_transfer", "n_transfer_cross", "od2021", "grav_pred", "grav_resid"])
    for u in range(N):
        for v in range(u + 1, N):
            w.writerow([u, v, fmt(float(T[u, v]), 2), int(XT[u, v]), int(QT[u, v]), fmt(sym.get((u, v), 0.0), 1),
                        fmt(float(G_hat[u, v]), 1), fmt(float(G_res[u, v]), 3)])

(OUT / "build_report.txt").write_text("\n".join(report) + "\n", encoding="utf-8")
print("done ->", OUT)
