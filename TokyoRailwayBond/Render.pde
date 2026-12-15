// 描画（背景の地図・ネットワーク・ホバー表示・右のパネル）
//
// 表現の割り当て（docs/plan.md）:
//   全ビュー共通  ノードの形 = 乗り入れ路線数 k の (3+k) 角形、大きさ = 乗降客数、エッジの色 = 路線
//   ビューごと    ノードの色 = 駅単体の指標（5 段階の灰色）、エッジの太さ = 区間の指標

final float R_MIN = 3, R_MAX = 15;   // ノードの半径（px）

// ノードの色の段階（白 -> 黒）。各段階に同じ数の駅が入るように区切る（5 分位）
final int[] GRAY_LEVELS = {252, 205, 150, 95, 30};

// 文字の色（濃い = 本文、薄い = 補足）
final int INK = 30, INK2 = 95;

// ---------------------------------------------------------------
// ノードの大きさ
//   乗降客数は 0.9 万～153 万人/日と 170 倍の幅があり、中央値は 5 万人ほど。
//   面積比例（最大値基準）だと大半の駅が同じ大きさに見えるので、対数で半径を決める
// ---------------------------------------------------------------
float radiusForPass(float p) {
  if (Float.isNaN(p) || p <= 0) return R_MIN;
  float t = (log(p) - log(net.minPass)) / (log(net.maxPass) - log(net.minPass));
  return R_MIN + (R_MAX - R_MIN) * constrain(t, 0, 1);
}

float nodeRadius(Node a) {
  return radiusForPass(a.passFor(VIEW_IS_2021[view]));
}

// ---------------------------------------------------------------
// ノードの色
// ---------------------------------------------------------------
float colorRaw(Node a) {
  float v = a.colorValue(colorInd, VIEW_IS_2021[view]);
  if (Float.isNaN(v) || v <= 0) return Float.NaN;
  return v;
}

// 5 段階の区切り値（4 個）。値の小さい順に並べて、駅の数で 5 等分する
float[] colorRange() {
  FloatList vs = new FloatList();
  for (Node a : net.nodes) {
    float v = colorRaw(a);
    if (!Float.isNaN(v)) vs.append(v);
  }
  vs.sort();
  float[] breaks = new float[GRAY_LEVELS.length - 1];
  for (int i = 0; i < breaks.length; i++) {
    breaks[i] = vs.size() > 0 ? vs.get((int)((i + 1) * vs.size() / (float)GRAY_LEVELS.length)) : 0;
  }
  return breaks;
}

int colorClass(float v, float[] breaks) {
  int c = 0;
  while (c < breaks.length && v >= breaks[c]) c++;
  return c;
}

int nodeFill(Node a, float[] breaks) {
  if (colorInd == 0) return color(255);
  float v = colorRaw(a);
  if (Float.isNaN(v)) return color(255, 0);
  return color(GRAY_LEVELS[colorClass(v, breaks)]);
}

// (3+k) 角形を描く
void polygonShape(float x, float y, float r, int sides) {
  beginShape();
  for (int i = 0; i < sides; i++) {
    float a = -HALF_PI + TWO_PI * i / sides;
    vertex(x + r * cos(a), y + r * sin(a));
  }
  endShape(CLOSE);
}

// 白いふち取りを付けた文字（線や地図の上でも読めるように）
void haloText(String s, float x, float y, int ink) {
  fill(255, 235);
  for (int dx = -1; dx <= 1; dx++) {
    for (int dy = -1; dy <= 1; dy++) {
      if (dx != 0 || dy != 0) text(s, x + dx * 1.5, y + dy * 1.5);
    }
  }
  fill(ink);
  text(s, x, y);
}

// ---------------------------------------------------------------
// 背景の地図（23 区の区境界と 1 km の格子線）
//   すべてのビューで、地図を MLS でノードの動きに合わせて歪ませて描く（Warp.pde）。
//   所要時間ビューでは「時間地図」になる。OD などのビューでは駅が寄り集まるので地図も大きく崩れる
// ---------------------------------------------------------------
void drawBasemap() {
  warp.update();

  // 区の面（陸地）と区境界
  fill(238, 236, 230);
  stroke(255);
  strokeWeight(1.5);
  for (int r = 0; r < net.mapRings.size(); r++) {
    float[] ring = net.mapRings.get(r);
    int st = warp.ringStart[r];
    beginShape();
    for (int i = 0; i < ring.length / 2; i++) vertex(sx(warp.wx[st + i]), sy(warp.wy[st + i]));
    endShape(CLOSE);
  }

  // 格子線（歪みが分かるように）
  noFill();
  stroke(212, 208, 198);
  strokeWeight(0.8);
  for (int g = 0; g < net.mapGrid.size(); g++) {
    float[] ln = net.mapGrid.get(g);
    int st = warp.gridStart[g];
    beginShape();
    for (int i = 0; i < ln.length / 2; i++) vertex(sx(warp.wx[st + i]), sy(warp.wy[st + i]));
    endShape();
  }

  // 区の名前（目立たせない）
  textFont(fontS);
  textAlign(CENTER, CENTER);
  fill(150);
  for (int i = 0; i < net.mapLabelPos.length; i++) {
    if (net.mapLabelPos[i] == null) continue;
    int k = warp.labelIdx[i];
    text(net.mapWards.get(i), sx(warp.wx[k]), sy(warp.wy[k]));
  }
}

// ---------------------------------------------------------------
// エッジ
// ---------------------------------------------------------------
float edgeWeight(Edge e) {
  if (view == 3) return 1 + 11 * e.vol / net.maxVol;
  if (view == 4) return 1 + 11 * e.cong / net.maxCong;
  return 2.5;
}

void drawEdges() {
  strokeCap(ROUND);
  for (Edge e : net.edges) {
    if (!e.line.visible) continue;
    Node a = net.nodes.get(e.u), b = net.nodes.get(e.v);
    float x1 = sx(a.x), y1 = sy(a.y), x2 = sx(b.x), y2 = sy(b.y);
    // 平行するエッジは法線方向にずらす
    float dx = x2 - x1, dy = y2 - y1;
    float d = max(1, sqrt(dx * dx + dy * dy));
    float ox = -dy / d * e.offset, oy = dx / d * e.offset;
    stroke(e.line.col);
    strokeWeight(edgeWeight(e));
    line(x1 + ox, y1 + oy, x2 + ox, y2 + oy);
  }
}

// OD・重力モデル残差のペアを薄い線で描く（l キー）
void drawPairs() {
  if (!showPairs || (view != 1 && view != 2)) return;
  ArrayList<Pair> ps = view == 1 ? net.odPairs : net.gravPairs;
  stroke(0, 35);
  strokeWeight(1);
  for (int i = 0; i < min(topK, ps.size()); i++) {
    Pair p = ps.get(i);
    Node a = net.nodes.get(p.u), b = net.nodes.get(p.v);
    if (!a.visible() || !b.visible()) continue;
    line(sx(a.x), sy(a.y), sx(b.x), sy(b.y));
  }
}

// ---------------------------------------------------------------
// ノード
// ---------------------------------------------------------------
void drawNodes() {
  float[] range = colorRange();

  // 大きい駅を後から描いて上に重ねる
  ArrayList<Node> order = new ArrayList<Node>();
  for (Node a : net.nodes) if (a.visible()) order.add(a);
  java.util.Collections.sort(order, new java.util.Comparator<Node>() {
    public int compare(Node p, Node q) {
      return Float.compare(nodeRadius(p), nodeRadius(q));
    }
  });
  for (Node a : order) {
    float r = nodeRadius(a);
    fill(nodeFill(a, range));
    boolean missing = Float.isNaN(a.passFor(VIEW_IS_2021[view]));
    stroke(missing ? 150 : 40);
    strokeWeight(1.2);
    polygonShape(sx(a.x), sy(a.y), r, 3 + a.nLines);
  }

  drawStationLabels(order);
}

// 駅名: 乗降客数の多い駅から順に、他の名前と重ならないものだけ出す。
// 拡大すると、より小さい駅まで出す
void drawStationLabels(ArrayList<Node> visibleNodes) {
  ArrayList<Node> cand = new ArrayList<Node>(visibleNodes);
  java.util.Collections.reverse(cand);   // 大きい駅から
  if (selected != null) cand.add(0, selected);

  float minPass = 0.12 * net.maxPass / (zoom * zoom);
  ArrayList<float[]> placed = new ArrayList<float[]>();
  textFont(fontS);
  textAlign(LEFT, CENTER);
  for (Node a : cand) {
    float p = a.passFor(VIEW_IS_2021[view]);
    if (a != selected && (Float.isNaN(p) || p < minPass)) continue;
    float x = sx(a.x) + nodeRadius(a) + 4, y = sy(a.y);
    if (x > mapW() || y < 0 || y > height) continue;

    // 重なりの判定（名前の矩形どうし）
    float[] box = {x - 2, y - 9, x + textWidth(a.name) + 2, y + 9};
    boolean hit = false;
    for (float[] b : placed) {
      if (box[0] < b[2] && b[0] < box[2] && box[1] < b[3] && b[1] < box[3]) {
        hit = true;
        break;
      }
    }
    if (hit && a != selected) continue;
    placed.add(box);
    haloText(a.name, x, y, INK);
  }
}

// ---------------------------------------------------------------
// ホバー: 駅の情報を出す（検索で選んだ駅は、ホバーしていないときに出す）
// ---------------------------------------------------------------
Node hovered() {
  if (mouseX >= mapW()) return null;
  Node best = null;
  float bd = 1e9;
  for (Node a : net.nodes) {
    if (!a.visible()) continue;
    float d = dist(mouseX, mouseY, sx(a.x), sy(a.y));
    if (d < nodeRadius(a) + 4 && d < bd) {
      bd = d;
      best = a;
    }
  }
  return best;
}

void drawHover() {
  // 検索で選んだ駅の印
  if (selected != null) {
    float r = nodeRadius(selected) + 7;
    noFill();
    stroke(215, 60, 40);
    strokeWeight(3);
    ellipse(sx(selected.x), sy(selected.y), 2 * r, 2 * r);
  }

  Node a = hovered();
  boolean isHover = a != null;
  if (a == null) a = selected;
  if (a == null) return;

  // つながっている区間を強調（ホバー中だけ）
  if (isHover) {
    for (Edge e : net.edges) {
      if (e.u != a.id && e.v != a.id) continue;
      if (!e.line.visible) continue;
      Node p = net.nodes.get(e.u), q = net.nodes.get(e.v);
      stroke(0);
      strokeWeight(edgeWeight(e) + 2);
      line(sx(p.x), sy(p.y), sx(q.x), sy(q.y));
    }
    noFill();
    stroke(0);
    strokeWeight(2.5);
    ellipse(sx(a.x), sy(a.y), 2 * nodeRadius(a) + 8, 2 * nodeRadius(a) + 8);
  }

  // 情報の枠
  boolean y21 = VIEW_IS_2021[view];
  String lineNames = "";
  for (RailLine l : a.lineRefs) if (l != null) lineNames += (lineNames.length() > 0 ? "・" : "") + l.label;
  String[] rows = {
    a.name + "（" + a.yomi + "）",
    lineNames,
    "乗降客数 " + fmtNum(a.passFor(y21)) + " 人/日（" + (y21 ? "2021年度" : "2024年度") + "）",
    "地価 " + fmtNum(a.colorValue(1, y21)) + " 円/m2（" + (y21 ? "2021年" : "2025年") + "）",
    "夜間人口 " + fmtNum(a.pop2020) + " 人（2020年）",
    "昼夜間人口比 " + nf(a.daynight, 0, 2) + "（2021/2020年）"
  };
  textFont(fontS);
  float w = 0;
  for (String s : rows) w = max(w, textWidth(s));
  float lh = 20;
  float ax = sx(a.x), ay = sy(a.y);
  float bx = min(ax + 18, mapW() - w - 24);
  float by = min(ay + 18, height - rows.length * lh - 20);
  fill(255, 245);
  stroke(150);
  strokeWeight(1);
  rect(bx, by, w + 20, rows.length * lh + 12, 4);
  textAlign(LEFT, TOP);
  for (int i = 0; i < rows.length; i++) {
    fill(i == 0 ? INK : (i == 1 ? INK2 : INK));
    text(rows[i], bx + 10, by + 7 + i * lh);
  }
}

String fmtNum(float v) {
  if (Float.isNaN(v)) return "不明";
  return nfc(round(v));
}

// ---------------------------------------------------------------
// 右のパネル（検索・ボタン・スライダー・凡例・路線一覧）
//   パネルの中は幅 PANEL_W の座標で描き、画面の高さに合わせて ui 倍する
// ---------------------------------------------------------------
float[] searchRect;
ArrayList<float[]> resultRects = new ArrayList<float[]>();
ArrayList<float[]> viewButtons = new ArrayList<float[]>();
ArrayList<float[]> colorButtons = new ArrayList<float[]>();
ArrayList<float[]> lineRects = new ArrayList<float[]>();
float[] showAllRect;
float[][] sliderRects = new float[3][];
int dragSlider = -1;

// パネルの座標でのマウス位置
float pmx() {
  return (mouseX - mapW()) / ui;
}

float pmy() {
  return mouseY / ui;
}

void drawPanel() {
  pushMatrix();
  translate(mapW(), 0);
  scale(ui);
  float ph = height / ui;   // パネルの高さ（パネルの座標）

  noStroke();
  fill(246);
  rect(0, 0, PANEL_W, ph);
  stroke(205);
  strokeWeight(1);
  line(0, 0, 0, ph);

  float x = 20, y = 18;
  float cw = PANEL_W - 40;
  fill(INK);
  textFont(fontL);
  textAlign(LEFT, TOP);
  text("TokyoRailwayBond", x, y);
  y += 40;

  // 駅名の検索欄（候補はいちばん最後に重ねて描く）
  searchRect = new float[] {x, y, cw, 30};
  stroke(searchActive ? 60 : 190);
  strokeWeight(searchActive ? 1.5 : 1);
  fill(255);
  rect(x, y, cw, 30, 4);
  textFont(fontS);
  textAlign(LEFT, CENTER);
  if (query.length() == 0 && !searchActive) {
    fill(150);
    text("駅名を検索（/ キー）", x + 10, y + 15);
  } else {
    fill(INK);
    text(query, x + 10, y + 15);
    if (searchActive && frameCount / 30 % 2 == 0) {
      float cx = x + 10 + textWidth(query) + 1;
      stroke(INK);
      line(cx, y + 7, cx, y + 23);
    }
  }
  float searchBottom = y + 30;
  y += 44;

  // 駅間の指標
  y = sectionTitle("駅間の指標（配置・エッジの太さ）", "1-5", x, y);
  viewButtons.clear();
  for (int i = 0; i < VIEW_NAMES.length; i++) {
    float[] r = {x, y, cw, 28};
    viewButtons.add(r);
    button(r, (i + 1) + "  " + VIEW_NAMES[i], VIEW_YEARS[i], view == i);
    y += 32;
  }
  y += 10;

  // ノードの色（2 列）
  y = sectionTitle("ノードの色（駅単体の指標）", "q w e r", x, y);
  colorButtons.clear();
  float bw = (cw - 8) / 2;
  for (int i = 0; i < COLOR_NAMES.length; i++) {
    float[] r = {x + (i % 2) * (bw + 8), y + (i / 2) * 32, bw, 28};
    colorButtons.add(r);
    button(r, COLOR_NAMES[i], "", colorInd == i);
  }
  y += 64 + 10;

  // スライダー
  y = sectionTitle("力の調整", "", x, y);
  y = slider(0, x, y, "地理アンカー α", alpha, nf(alpha, 0, 2) + (alpha >= 0.99 ? "（地図）" : ""));
  y = slider(1, x, y, "指標の力", strength, nf(strength, 0, 2));
  y = slider(2, x, y, "上位ペア数（OD・残差）", (topK - 50) / 950.0, str(topK));
  y += 6;

  // 凡例
  y = sectionTitle("凡例", "", x, y);
  y = legendShapes(x, y);
  y = legendSize(x, y);
  y = legendGray(x, y);
  y += 6;

  // 路線（クリックで表示・非表示）
  y = legendLines(x, y);

  // 操作の説明（下に寄せる）
  String[] help = {
    "ドラッグ: 駅・区間を動かす（空白部は表示を移動）",
    "ホイール: 拡大縮小  z: 拡大を戻す  g: 地図に戻す",
    "l: ペアの線  space: 一時停止" + (paused ? "中" : "") + "  s: 保存  Esc: 終了"
  };
  float hy = max(y + 6, ph - help.length * 19 - 10);
  fill(INK2);
  textFont(fontS);
  textAlign(LEFT, TOP);
  for (int i = 0; i < help.length; i++) text(help[i], x, hy + i * 19);

  // 中身の高さから、次のフレームの拡大率を決める
  float contentH = y + 6 + help.length * 19 + 12;
  ui = constrain(height / contentH, 0.7, 1.3);

  // 検索の候補（他の部品の上に重ねる）
  drawResults(x, searchBottom, cw);

  popMatrix();
}

void drawResults(float x, float y, float w) {
  resultRects.clear();
  if (!searchActive || query.length() == 0) return;
  float rh = 28;
  int n = max(1, results.size());
  fill(255);
  stroke(150);
  strokeWeight(1);
  rect(x, y + 2, w, n * rh + 6, 4);
  textFont(fontS);
  if (results.isEmpty()) {
    fill(INK2);
    textAlign(LEFT, CENTER);
    text("見つかりません", x + 10, y + 5 + rh / 2);
    return;
  }
  for (int i = 0; i < results.size(); i++) {
    Node a = results.get(i);
    float[] r = {x + 3, y + 5 + i * rh, w - 6, rh};
    resultRects.add(r);
    if (i == resultIdx) {
      noStroke();
      fill(232);
      rect(r[0], r[1], r[2], r[3], 3);
    }
    fill(INK);
    textAlign(LEFT, CENTER);
    text(a.name, r[0] + 8, r[1] + rh / 2);
    fill(INK2);
    textAlign(RIGHT, CENTER);
    text(a.yomi + (a.visible() ? "" : "（非表示の路線）"), r[0] + r[2] - 8, r[1] + rh / 2);
  }
}

String colorYear(int i) {
  boolean y21 = VIEW_IS_2021[view];
  if (i == 1) return y21 ? "2021年" : "2025年";
  if (i == 2) return "2020年";
  if (i == 3) return "2021/2020年";
  return "";
}

// 見出し（右にキー操作の補足）
float sectionTitle(String s, String keys, float x, float y) {
  fill(INK);
  textFont(fontM);
  textAlign(LEFT, TOP);
  text(s, x, y);
  if (keys.length() > 0) {
    fill(INK2);
    textFont(fontS);
    textAlign(RIGHT, TOP);
    text(keys, x + PANEL_W - 40, y + 2);
  }
  return y + 26;
}

void button(float[] r, String label, String note, boolean on) {
  stroke(on ? 45 : 195);
  strokeWeight(1);
  fill(on ? 45 : 255);
  rect(r[0], r[1], r[2], r[3], 4);
  fill(on ? 255 : INK);
  textFont(fontM);
  textAlign(LEFT, CENTER);
  text(label, r[0] + 10, r[1] + r[3] / 2);
  textAlign(RIGHT, CENTER);
  fill(on ? 215 : INK2);
  textFont(fontS);
  text(note, r[0] + r[2] - 10, r[1] + r[3] / 2);
}

float slider(int idx, float x, float y, String label, float t, String valueText) {
  fill(INK);
  textFont(fontS);
  textAlign(LEFT, TOP);
  text(label, x, y);
  textAlign(RIGHT, TOP);
  text(valueText, x + PANEL_W - 40, y);
  float[] r = {x, y + 22, PANEL_W - 40, 6};
  sliderRects[idx] = r;
  noStroke();
  fill(215);
  rect(r[0], r[1], r[2], r[3], 3);
  fill(70);
  float kx = r[0] + r[2] * constrain(t, 0, 1);
  rect(r[0], r[1], kx - r[0], r[3], 3);
  // つまみ
  fill(255);
  stroke(70);
  strokeWeight(1.5);
  ellipse(kx, r[1] + r[3] / 2, 14, 14);
  return y + 40;
}

float legendShapes(float x, float y) {
  fill(INK);
  textFont(fontS);
  textAlign(LEFT, CENTER);
  text("形 = 乗り入れ路線数", x, y + 9);
  for (int k = 1; k <= 5; k++) {
    float cx = x + 150 + (k - 1) * 44;
    fill(255);
    stroke(40);
    strokeWeight(1.2);
    polygonShape(cx, y + 9, 8, 3 + k);
    fill(INK);
    text(str(k), cx + 12, y + 9);
  }
  return y + 28;
}

// ノードの大きさの見本
float legendSize(float x, float y) {
  fill(INK);
  textFont(fontS);
  textAlign(LEFT, CENTER);
  text("大きさ = 乗降客数（人/日、対数）", x, y + 9);
  y += 22;
  float[] samples = {10000, 30000, 100000, 300000, 1000000};
  float cx = x + R_MAX;
  for (float p : samples) {
    float r = radiusForPass(p);
    fill(255);
    stroke(40);
    strokeWeight(1.2);
    ellipse(cx, y + R_MAX, 2 * r, 2 * r);
    fill(INK2);
    textAlign(CENTER, TOP);
    text(shortNum(p), cx, y + 2 * R_MAX + 3);
    cx += 2 * R_MAX + 34;
  }
  return y + 2 * R_MAX + 26;
}

float legendGray(float x, float y) {
  fill(INK);
  textFont(fontS);
  textAlign(LEFT, CENTER);
  if (colorInd == 0) {
    text("色 = なし（白）", x, y + 9);
    return y + 28;
  }
  // 5 段階の見本と区切り値（各段階に同じ数の駅）
  float[] breaks = colorRange();
  text("色 = " + COLOR_NAMES[colorInd] + "（" + colorYear(colorInd) + "、駅数で 5 等分）", x, y + 9);
  y += 22;
  float bw = (PANEL_W - 40) / GRAY_LEVELS.length;
  for (int i = 0; i < GRAY_LEVELS.length; i++) {
    fill(GRAY_LEVELS[i]);
    stroke(40);
    strokeWeight(1);
    rect(x + i * bw, y, bw, 14);
  }
  fill(INK2);
  textAlign(CENTER, TOP);
  for (int i = 0; i < breaks.length; i++) {
    text(shortNum(breaks[i]), x + (i + 1) * bw, y + 17);
  }
  return y + 38;
}

String shortNum(float v) {
  if (v >= 100000) return nfc(round(v / 10000)) + "万";
  if (v >= 10000) return nf(v / 10000, 0, 1) + "万";
  if (v >= 10) return nfc(round(v));
  return nf(v, 0, 2);
}

// 路線の一覧。クリックで表示・非表示を切り替える
float legendLines(float x, float y) {
  boolean anyHidden = false;
  for (RailLine l : net.lines) if (!l.visible) anyHidden = true;

  fill(INK);
  textFont(fontM);
  textAlign(LEFT, TOP);
  text("路線（クリックで表示・非表示）", x, y);
  showAllRect = null;
  if (anyHidden) {
    textFont(fontS);
    float tw = textWidth("すべて表示") + 16;
    showAllRect = new float[] {x + PANEL_W - 40 - tw, y - 2, tw, 22};
    stroke(195);
    strokeWeight(1);
    fill(255);
    rect(showAllRect[0], showAllRect[1], showAllRect[2], showAllRect[3], 4);
    fill(INK);
    textAlign(CENTER, CENTER);
    text("すべて表示", showAllRect[0] + tw / 2, showAllRect[1] + 11);
  }
  y += 28;

  textFont(fontS);
  textAlign(LEFT, CENTER);
  lineRects.clear();
  int cols = 2;
  float cw = (PANEL_W - 40) / cols;
  float rh = 22;
  for (int i = 0; i < net.lines.size(); i++) {
    RailLine l = net.lines.get(i);
    float cx = x + (i % cols) * cw;
    float cy = y + (i / cols) * rh;
    lineRects.add(new float[] {cx, cy, cw - 6, rh});
    // ホバー中の行に薄い背景
    if (inRect(new float[] {cx, cy, cw - 6, rh})) {
      noStroke();
      fill(234);
      rect(cx - 3, cy, cw - 4, rh, 3);
    }
    stroke(l.visible ? l.col : color(205));
    strokeWeight(5);
    strokeCap(ROUND);
    line(cx + 2, cy + rh / 2, cx + 20, cy + rh / 2);
    fill(l.visible ? INK : 165);
    text(l.label, cx + 28, cy + rh / 2);
  }
  return y + ((net.lines.size() + cols - 1) / cols) * rh + 6;
}

// ---------------------------------------------------------------
// パネルのマウス操作（パネルの座標で判定する）
// ---------------------------------------------------------------
boolean inRect(float[] r) {
  float mx = pmx(), my = pmy();
  return r != null && mx >= r[0] && mx <= r[0] + r[2] && my >= r[1] && my <= r[1] + r[3];
}

boolean inSlider(float[] r) {
  float mx = pmx(), my = pmy();
  return r != null && mx >= r[0] - 8 && mx <= r[0] + r[2] + 8 && my >= r[1] - 10 && my <= r[1] + r[3] + 10;
}

void panelMousePressed() {
  // 検索の候補（他の部品の上に重なっているので先に判定）
  for (int i = 0; i < resultRects.size(); i++) {
    if (inRect(resultRects.get(i))) {
      chooseStation(results.get(i));
      return;
    }
  }
  if (inRect(searchRect)) {
    startSearch(false);
    return;
  }
  searchActive = false;

  for (int i = 0; i < viewButtons.size(); i++) if (inRect(viewButtons.get(i))) view = i;
  for (int i = 0; i < colorButtons.size(); i++) if (inRect(colorButtons.get(i))) colorInd = i;
  for (int i = 0; i < lineRects.size(); i++) {
    if (inRect(lineRects.get(i))) net.lines.get(i).visible = !net.lines.get(i).visible;
  }
  if (inRect(showAllRect)) for (RailLine l : net.lines) l.visible = true;

  dragSlider = -1;
  for (int i = 0; i < sliderRects.length; i++) if (inSlider(sliderRects[i])) dragSlider = i;
  panelMouseDragged();
}

void panelMouseDragged() {
  if (dragSlider < 0) return;
  float[] r = sliderRects[dragSlider];
  float t = constrain((pmx() - r[0]) / r[2], 0, 1);
  if (dragSlider == 0) alpha = t;
  if (dragSlider == 1) strength = t;
  if (dragSlider == 2) topK = round(50 + 950 * t);
}
