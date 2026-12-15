// 描画（ネットワーク・ホバー表示・右のパネル）
//
// 表現の割り当て（docs/plan.md）:
//   全ビュー共通  ノードの形 = 乗り入れ路線数 k の (3+k) 角形、大きさ = 乗降客数、エッジの色 = 路線
//   ビューごと    ノードの色 = 駅単体の指標（白 -> 黒）、エッジの太さ = 区間の指標

final float R_MIN = 3, R_MAX = 15;   // ノードの半径（px）

// ノードの色の段階（白 -> 黒）。各段階に同じ数の駅が入るように区切る（5 分位）
final int[] GRAY_LEVELS = {252, 205, 150, 95, 30};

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
    line(sx(a.x), sy(a.y), sx(b.x), sy(b.y));
  }
}

// ---------------------------------------------------------------
// ノード
// ---------------------------------------------------------------
void drawNodes() {
  float[] range = colorRange();
  // 大きい駅を後から描いて上に重ねる
  ArrayList<Node> order = new ArrayList<Node>(net.nodes);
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

  // 大きな駅だけ名前を出す
  textFont(fontS);
  textAlign(LEFT, CENTER);
  fill(30);
  for (Node a : net.nodes) {
    float p = a.passFor(VIEW_IS_2021[view]);
    if (!Float.isNaN(p) && p > 0.18 * net.maxPass) {
      text(a.name, sx(a.x) + nodeRadius(a) + 3, sy(a.y));
    }
  }
}

// ---------------------------------------------------------------
// ホバー: 駅の情報を出す
// ---------------------------------------------------------------
Node hovered() {
  if (mouseX > width - PANEL_W) return null;
  Node best = null;
  float bd = 1e9;
  for (Node a : net.nodes) {
    float d = dist(mouseX, mouseY, sx(a.x), sy(a.y));
    if (d < nodeRadius(a) + 4 && d < bd) {
      bd = d;
      best = a;
    }
  }
  return best;
}

void drawHover() {
  Node a = hovered();
  if (a == null) return;

  // つながっている区間を強調
  for (Edge e : net.edges) {
    if (e.u != a.id && e.v != a.id) continue;
    Node p = net.nodes.get(e.u), q = net.nodes.get(e.v);
    stroke(0);
    strokeWeight(edgeWeight(e) + 2);
    line(sx(p.x), sy(p.y), sx(q.x), sy(q.y));
  }
  noFill();
  stroke(0);
  strokeWeight(2.5);
  ellipse(sx(a.x), sy(a.y), 2 * nodeRadius(a) + 8, 2 * nodeRadius(a) + 8);

  // 情報の枠
  boolean y21 = VIEW_IS_2021[view];
  String[] rows = {
    a.name + "（" + a.nLines + " 路線）",
    "乗降客数 " + fmtNum(a.passFor(y21)) + " 人/日（" + (y21 ? "2021年度" : "2024年度") + "）",
    "地価 " + fmtNum(a.colorValue(1, y21)) + " 円/m2（" + (y21 ? "2021年" : "2025年") + "）",
    "夜間人口 " + fmtNum(a.pop2020) + " 人（2020年）",
    "昼夜間人口比 " + nf(a.daynight, 0, 2) + "（2021/2020年）"
  };
  textFont(fontS);
  float w = 0;
  for (String s : rows) w = max(w, textWidth(s));
  float bx = min(mouseX + 14, width - PANEL_W - w - 20);
  float by = min(mouseY + 14, height - rows.length * 17 - 16);
  fill(255, 235);
  stroke(120);
  strokeWeight(1);
  rect(bx, by, w + 16, rows.length * 17 + 10, 4);
  fill(20);
  textAlign(LEFT, TOP);
  for (int i = 0; i < rows.length; i++) text(rows[i], bx + 8, by + 6 + i * 17);
}

String fmtNum(float v) {
  if (Float.isNaN(v)) return "不明";
  return nfc(round(v));
}

// ---------------------------------------------------------------
// 右のパネル（ボタン・スライダー・凡例）
// ---------------------------------------------------------------
ArrayList<float[]> viewButtons = new ArrayList<float[]>();
ArrayList<float[]> colorButtons = new ArrayList<float[]>();
float[][] sliderRects = new float[3][];
int dragSlider = -1;

void drawPanel() {
  float x0 = width - PANEL_W;
  noStroke();
  fill(246);
  rect(x0, 0, PANEL_W, height);
  stroke(200);
  line(x0, 0, x0, height);

  float x = x0 + 20, y = 22;
  fill(20);
  textFont(fontL);
  textAlign(LEFT, TOP);
  text("TokyoRailwayBond", x, y);
  y += 38;

  // 駅間の指標
  y = sectionTitle("駅間の指標（配置・エッジの太さ）  1-5", x, y);
  viewButtons.clear();
  for (int i = 0; i < VIEW_NAMES.length; i++) {
    float[] r = {x, y, PANEL_W - 40, 24};
    viewButtons.add(r);
    button(r, (i + 1) + "  " + VIEW_NAMES[i], VIEW_YEARS[i], view == i);
    y += 28;
  }
  y += 8;

  // ノードの色
  y = sectionTitle("ノードの色（駅単体の指標）  q w e r", x, y);
  colorButtons.clear();
  for (int i = 0; i < COLOR_NAMES.length; i++) {
    float[] r = {x, y, PANEL_W - 40, 24};
    colorButtons.add(r);
    button(r, COLOR_NAMES[i], colorYear(i), colorInd == i);
    y += 28;
  }
  y += 8;

  // スライダー
  y = sectionTitle("力の調整", x, y);
  y = slider(0, x, y, "地理アンカー α", alpha, nf(alpha, 0, 2) + (alpha >= 0.99 ? "（地図）" : ""));
  y = slider(1, x, y, "指標の力", strength, nf(strength, 0, 2));
  y = slider(2, x, y, "上位ペア数（OD・残差）", (topK - 50) / 950.0, str(topK));
  y += 4;

  // 凡例
  y = sectionTitle("凡例", x, y);
  y = legendShapes(x, y);
  y = legendSize(x, y);
  y = legendGray(x, y);
  y = legendLines(x, y);

  // 状態
  fill(110);
  textFont(fontS);
  textAlign(LEFT, BOTTOM);
  text((paused ? "一時停止中  " : "") + "ドラッグ: 駅・区間を動かす  g: 地図に戻す", x, height - 46);
  text("l: ペアの線  m: 地図を全ビューで歪ませる" + (warpAll ? "（オン）" : ""), x, height - 28);
  text("space: 一時停止  s: 保存  Esc: 終了", x, height - 10);
}

String colorYear(int i) {
  boolean y21 = VIEW_IS_2021[view];
  if (i == 1) return y21 ? "2021年" : "2025年";
  if (i == 2) return "2020年";
  if (i == 3) return "2021/2020年";
  return "";
}

float sectionTitle(String s, float x, float y) {
  fill(60);
  textFont(fontM);
  textAlign(LEFT, TOP);
  text(s, x, y);
  return y + 24;
}

void button(float[] r, String label, String note, boolean on) {
  stroke(on ? 40 : 190);
  strokeWeight(1);
  fill(on ? 40 : 255);
  rect(r[0], r[1], r[2], r[3], 4);
  fill(on ? 255 : 30);
  textFont(fontM);
  textAlign(LEFT, CENTER);
  text(label, r[0] + 10, r[1] + r[3] / 2);
  textAlign(RIGHT, CENTER);
  fill(on ? 220 : 120);
  textFont(fontS);
  text(note, r[0] + r[2] - 10, r[1] + r[3] / 2);
}

float slider(int idx, float x, float y, String label, float t, String valueText) {
  fill(40);
  textFont(fontS);
  textAlign(LEFT, TOP);
  text(label, x, y);
  textAlign(RIGHT, TOP);
  text(valueText, x + PANEL_W - 40, y);
  float[] r = {x, y + 18, PANEL_W - 40, 10};
  sliderRects[idx] = r;
  noStroke();
  fill(215);
  rect(r[0], r[1], r[2], r[3], 5);
  fill(60);
  rect(r[0], r[1], r[2] * constrain(t, 0, 1), r[3], 5);
  return y + 36;
}

float legendShapes(float x, float y) {
  fill(40);
  textFont(fontS);
  textAlign(LEFT, CENTER);
  text("形 = 乗り入れ路線数", x, y + 8);
  for (int k = 1; k <= 5; k++) {
    float cx = x + 140 + (k - 1) * 46;
    fill(255);
    stroke(40);
    strokeWeight(1.2);
    polygonShape(cx, y + 8, 8, 3 + k);
    fill(40);
    text(str(k), cx + 11, y + 8);
  }
  return y + 24;
}

float legendGray(float x, float y) {
  fill(40);
  textFont(fontS);
  textAlign(LEFT, CENTER);
  if (colorInd == 0) {
    text("色 = なし（白）", x, y + 8);
    return y + 24;
  }
  // 5 段階の見本と区切り値（各段階に同じ数の駅）
  float[] breaks = colorRange();
  text("色 = " + COLOR_NAMES[colorInd] + "（駅数で 5 等分）", x, y + 8);
  y += 20;
  float bw = (PANEL_W - 40) / GRAY_LEVELS.length;
  for (int i = 0; i < GRAY_LEVELS.length; i++) {
    fill(GRAY_LEVELS[i]);
    stroke(40);
    strokeWeight(1);
    rect(x + i * bw, y, bw, 14);
  }
  fill(80);
  textAlign(CENTER, TOP);
  for (int i = 0; i < breaks.length; i++) {
    text(shortNum(breaks[i]), x + (i + 1) * bw, y + 16);
  }
  return y + 34;
}

// ノードの大きさの見本
float legendSize(float x, float y) {
  fill(40);
  textFont(fontS);
  textAlign(LEFT, CENTER);
  text("大きさ = 乗降客数（人/日、対数）", x, y + 8);
  y += 18;
  float[] samples = {10000, 30000, 100000, 300000, 1000000};
  float cx = x + R_MAX;
  for (float p : samples) {
    float r = radiusForPass(p);
    fill(255);
    stroke(40);
    strokeWeight(1.2);
    ellipse(cx, y + R_MAX, 2 * r, 2 * r);
    fill(80);
    textAlign(CENTER, TOP);
    text(shortNum(p), cx, y + 2 * R_MAX + 2);
    cx += 2 * R_MAX + 22;
  }
  return y + 2 * R_MAX + 20;
}

String shortNum(float v) {
  if (v >= 100000) return nfc(round(v / 10000)) + "万";
  if (v >= 10000) return nf(v / 10000, 0, 1) + "万";
  if (v >= 10) return nfc(round(v));
  return nf(v, 0, 2);
}

float legendLines(float x, float y) {
  textFont(fontS);
  textAlign(LEFT, CENTER);
  int cols = 2;
  float cw = (PANEL_W - 40) / cols;
  for (int i = 0; i < net.lines.size(); i++) {
    RailLine l = net.lines.get(i);
    float cx = x + (i % cols) * cw;
    float cy = y + (i / cols) * 16 + 6;
    stroke(l.col);
    strokeWeight(4);
    line(cx, cy, cx + 18, cy);
    fill(40);
    text(l.label, cx + 24, cy);
  }
  return y + ((net.lines.size() + cols - 1) / cols) * 16 + 8;
}

// ---------------------------------------------------------------
// パネルのマウス操作
// ---------------------------------------------------------------
boolean inRect(float[] r) {
  return r != null && mouseX >= r[0] && mouseX <= r[0] + r[2] && mouseY >= r[1] - 4 && mouseY <= r[1] + r[3] + 4;
}

void panelMousePressed() {
  for (int i = 0; i < viewButtons.size(); i++) if (inRect(viewButtons.get(i))) view = i;
  for (int i = 0; i < colorButtons.size(); i++) if (inRect(colorButtons.get(i))) colorInd = i;
  dragSlider = -1;
  for (int i = 0; i < sliderRects.length; i++) if (inRect(sliderRects[i])) dragSlider = i;
  panelMouseDragged();
}

void panelMouseDragged() {
  if (dragSlider < 0) return;
  float[] r = sliderRects[dragSlider];
  float t = constrain((mouseX - r[0]) / r[2], 0, 1);
  if (dragSlider == 0) alpha = t;
  if (dragSlider == 1) strength = t;
  if (dragSlider == 2) topK = round(50 + 950 * t);
}

// ---------------------------------------------------------------
// 背景の地図（23 区の区境界と 1 km の格子線）
//   歪ませるとき: 所要時間ビュー（m キーで全ビュー）。地図を MLS でノードの動きに合わせて変形し、
//                 格子線も描く。所要時間ビューでは「時間地図」になる
//   歪ませないとき: 地理座標のまま描き、配置が地図から離れるほど薄くする（不透明度 = α）
// ---------------------------------------------------------------
boolean warpAll = false;

boolean mapWarped() {
  return view == 0 || warpAll;
}

void drawBasemap() {
  boolean warped = mapWarped();
  float op = warped ? 1.0 : alpha;
  if (op <= 0.01) return;
  if (warped) warp.update();

  // 区の面（陸地）と区境界
  fill(238, 236, 230, 255 * op);
  stroke(255, 255 * op);
  strokeWeight(1.5);
  for (int r = 0; r < net.mapRings.size(); r++) {
    float[] ring = net.mapRings.get(r);
    beginShape();
    for (int i = 0; i < ring.length / 2; i++) mapVertex(ring, i, warp.ringStart[r], warped);
    endShape(CLOSE);
  }

  // 格子線（歪ませるときだけ）
  if (warped) {
    noFill();
    stroke(205, 200, 190);
    strokeWeight(0.8);
    for (int g = 0; g < net.mapGrid.size(); g++) {
      float[] ln = net.mapGrid.get(g);
      beginShape();
      for (int i = 0; i < ln.length / 2; i++) mapVertex(ln, i, warp.gridStart[g], warped);
      endShape();
    }
  }

  // 区の名前
  textFont(fontS);
  textAlign(CENTER, CENTER);
  fill(150, 200 * op);
  for (int i = 0; i < net.mapLabelPos.length; i++) {
    float[] p = net.mapLabelPos[i];
    if (p == null) continue;
    int k = warp.labelIdx[i];
    float x = warped ? warp.wx[k] : p[0];
    float y = warped ? warp.wy[k] : p[1];
    text(net.mapWards.get(i), sx(x), sy(y));
  }
}

// 地図の i 番目の点を頂点にする（歪ませるときは warp の結果を使う）
void mapVertex(float[] pts, int i, int start, boolean warped) {
  if (warped) {
    vertex(sx(warp.wx[start + i]), sy(warp.wy[start + i]));
  } else {
    vertex(sx(pts[2 * i]), sy(pts[2 * i + 1]));
  }
}
