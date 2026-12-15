// データの読み込み（data/ の CSV は scripts/build_dataset.py が作る）

class RailLine {
  String id, label, operator;
  int col;
  boolean visible = true;   // 右のパネルの路線一覧のクリックで表示 / 非表示を切り替える
}

class Node {
  int id;
  String name;
  String yomi = "", romaji = "";   // 駅名検索用の読み（ひらがな、検索用に整えたローマ字）
  String[] lines;
  RailLine[] lineRefs;
  int nLines;
  float geoX, geoY;         // 地図上の位置（m）
  float x, y;               // 今の配置（m）
  float pass2021, pass2024; // 乗降客数（人/日）
  float land2021, land2025; // 地価（円/m2）
  float pop2020, emp2021, daynight;
  boolean pinned = false;   // マウスで掴んでいる間は力で動かさない

  // 乗り入れる路線のどれかが表示されていれば表示する
  //   （非表示にした路線だけの駅は消し、他の路線も通る駅は残す）
  boolean visible() {
    for (RailLine l : lineRefs) if (l != null && l.visible) return true;
    return false;
  }

  // 基準年に合わせた乗降客数（ノードの大きさ）
  float passFor(boolean is2021) {
    return is2021 ? pass2021 : pass2024;
  }

  // 基準年に合わせた駅単体の指標（ノードの色）
  float colorValue(int ind, boolean is2021) {
    if (ind == 1) return is2021 ? land2021 : land2025;
    if (ind == 2) return pop2020;
    if (ind == 3) return daynight;
    return Float.NaN;
  }
}

class Edge {
  int u, v;
  RailLine line;
  float dist, time, vol, cong;
  float offset;             // 平行するエッジをずらして描く量（px）
}

class Pair {
  int u, v;
  float value;
  Pair(int u, int v, float value) {
    this.u = u; this.v = v; this.value = value;
  }
}

class Network {
  ArrayList<RailLine> lines = new ArrayList<RailLine>();
  HashMap<String, RailLine> lineById = new HashMap<String, RailLine>();
  ArrayList<Node> nodes = new ArrayList<Node>();
  ArrayList<Edge> edges = new ArrayList<Edge>();
  float[][] time;                               // 全ノードペアの最短所要時間（分）
  ArrayList<Pair> odPairs = new ArrayList<Pair>();   // OD の大きい順
  ArrayList<Pair> gravPairs = new ArrayList<Pair>(); // 重力モデル残差の大きい順
  float maxVol, maxCong, maxPass;
  float minPass = Float.MAX_VALUE;
  ArrayList<float[]> mapRings = new ArrayList<float[]>();  // 背景の地図（区の輪郭。x0,y0,x1,y1,...）
  ArrayList<String> mapWards = new ArrayList<String>();
  ArrayList<float[]> mapGrid = new ArrayList<float[]>();   // 格子線（x0,y0,x1,y1,...）
  float[][] mapLabelPos;                                   // 区名の位置（輪郭ごと。名前を出さない輪郭は null）

  void load() {
    // 路線
    for (TableRow r : loadTable("lines.csv", "header").rows()) {
      RailLine l = new RailLine();
      l.id = r.getString("line_id");
      l.label = r.getString("label");
      l.operator = r.getString("operator");
      l.col = unhex("FF" + r.getString("color").substring(1));
      lines.add(l);
      lineById.put(l.id, l);
    }

    // ノード
    for (TableRow r : loadTable("nodes.csv", "header").rows()) {
      Node n = new Node();
      n.id = r.getInt("id");
      n.name = r.getString("name");
      n.lines = split(r.getString("lines"), ';');
      n.lineRefs = new RailLine[n.lines.length];
      for (int i = 0; i < n.lines.length; i++) n.lineRefs[i] = lineById.get(n.lines[i]);
      n.nLines = r.getInt("n_lines");
      n.geoX = r.getFloat("x");
      n.geoY = r.getFloat("y");
      n.pass2021 = num(r.getString("pass2021"));
      n.pass2024 = num(r.getString("pass2024"));
      n.land2021 = num(r.getString("land2021"));
      n.land2025 = num(r.getString("land2025"));
      n.pop2020 = num(r.getString("pop2020"));
      n.emp2021 = num(r.getString("emp2021"));
      n.daynight = num(r.getString("daynight"));
      nodes.add(n);
      for (float p : new float[] {n.pass2021, n.pass2024}) {
        if (Float.isNaN(p) || p <= 0) continue;
        maxPass = max(maxPass, p);
        minPass = min(minPass, p);
      }
    }

    // エッジ
    for (TableRow r : loadTable("edges.csv", "header").rows()) {
      Edge e = new Edge();
      e.u = r.getInt("u");
      e.v = r.getInt("v");
      e.line = lineById.get(r.getString("line_id"));
      e.dist = r.getFloat("dist_m");
      e.time = r.getFloat("time_min");
      e.vol = r.getFloat("vol2021");
      e.cong = r.getFloat("cong2021");
      edges.add(e);
      maxVol = max(maxVol, e.vol);
      maxCong = max(maxCong, e.cong);
    }
    setEdgeOffsets();

    // ノードペア（所要時間・OD・重力モデル残差）
    int n = nodes.size();
    time = new float[n][n];
    for (TableRow r : loadTable("pairs.csv", "header").rows()) {
      int u = r.getInt("u");
      int v = r.getInt("v");
      float t = num(r.getString("time_min"));
      time[u][v] = t;
      time[v][u] = t;
      float od = num(r.getString("od2021"));
      if (od > 0) odPairs.add(new Pair(u, v, od));
      float g = num(r.getString("grav_resid"));
      if (!Float.isNaN(g) && g > 0) gravPairs.add(new Pair(u, v, g));
    }
    sortPairs(odPairs);
    sortPairs(gravPairs);
    loadBasemap();

    // 駅名の読み（scripts/build_yomi.py が作る）
    for (TableRow r : loadTable("station_yomi.csv", "header").rows()) {
      Node a = nodes.get(r.getInt("id"));
      a.yomi = r.getString("yomi");
      a.romaji = normRomaji(r.getString("romaji"));
    }
    println("nodes " + nodes.size() + ", edges " + edges.size() + ", od " + odPairs.size() + ", grav " + gravPairs.size());
  }

  // 背景の地図（scripts/build_basemap.py が作る）。区ごと・輪郭ごとに点をまとめる
  void loadBasemap() {
    String key = null;
    FloatList pts = new FloatList();
    for (TableRow r : loadTable("basemap.csv", "header").rows()) {
      String k = r.getString("ward") + "#" + r.getString("ring");
      if (!k.equals(key) && key != null) {
        mapRings.add(pts.array());
        mapWards.add(key.split("#")[0]);
        pts = new FloatList();
      }
      key = k;
      pts.append(r.getFloat("x"));
      pts.append(r.getFloat("y"));
    }
    if (key != null) {
      mapRings.add(pts.array());
      mapWards.add(key.split("#")[0]);
    }

    // 格子線
    int cur = -1;
    pts = new FloatList();
    for (TableRow r : loadTable("basemap_grid.csv", "header").rows()) {
      int ln = r.getInt("line");
      if (ln != cur && cur >= 0) {
        mapGrid.add(pts.array());
        pts = new FloatList();
      }
      cur = ln;
      pts.append(r.getFloat("x"));
      pts.append(r.getFloat("y"));
    }
    if (cur >= 0) mapGrid.add(pts.array());

    // 区名の位置: 区ごとに点の数がいちばん多い輪郭の平均位置
    mapLabelPos = new float[mapRings.size()][];
    HashMap<String, Integer> best = new HashMap<String, Integer>();
    for (int i = 0; i < mapRings.size(); i++) {
      String w = mapWards.get(i);
      if (!best.containsKey(w) || mapRings.get(i).length > mapRings.get(best.get(w)).length) best.put(w, i);
    }
    for (int i : best.values()) {
      float[] r = mapRings.get(i);
      float mx = 0, my = 0;
      for (int j = 0; j < r.length; j += 2) {
        mx += r[j];
        my += r[j + 1];
      }
      mapLabelPos[i] = new float[] {mx / (r.length / 2), my / (r.length / 2)};
    }
  }

  // 空欄を NaN として読む
  float num(String s) {
    if (s == null || s.length() == 0) return Float.NaN;
    return Float.parseFloat(s);
  }

  void sortPairs(ArrayList<Pair> ps) {
    java.util.Collections.sort(ps, new java.util.Comparator<Pair>() {
      public int compare(Pair a, Pair b) {
        return Float.compare(b.value, a.value);
      }
    });
  }

  // 同じ 2 駅の間に複数の路線があるとき、少しずつずらして描く
  void setEdgeOffsets() {
    HashMap<String, ArrayList<Edge>> groups = new HashMap<String, ArrayList<Edge>>();
    for (Edge e : edges) {
      String k = min(e.u, e.v) + "-" + max(e.u, e.v);
      if (!groups.containsKey(k)) groups.put(k, new ArrayList<Edge>());
      groups.get(k).add(e);
    }
    for (ArrayList<Edge> g : groups.values()) {
      for (int i = 0; i < g.size(); i++) {
        g.get(i).offset = (i - (g.size() - 1) / 2.0) * 3.5;
      }
    }
  }
}
