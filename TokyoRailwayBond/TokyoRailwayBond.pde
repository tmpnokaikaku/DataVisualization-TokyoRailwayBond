// TokyoRailwayBond
// 東京 23 区の鉄道網（JR 在来線・東京メトロ・都営地下鉄 4 線）を、
// 地図と「駅間の指標」による力学配置の間で変形させる可視化（たたき台）
//
// 操作:
//   1-5      駅間の指標（配置を決める力）を切り替える
//   q w e r  ノードの色（駅単体の指標）を切り替える
//   右のパネル  ボタン・スライダー・路線一覧（クリックで表示 / 非表示）でも操作できる
//   ドラッグ  駅・区間を動かす。何もないところをドラッグすると表示を動かす
//   ホイール  拡大・縮小（z で元に戻す）
//   /        駅名を検索する（Esc でやめる）
//   g        地図の位置に戻す
//   l        OD・重力モデル残差のペアを線で表示する / 消す
//   space    一時停止 / 再開
//   s        画面を PNG で保存する

// ---------------------------------------------------------------
// 画面の設定
// ---------------------------------------------------------------
final int PANEL_W = 400;      // 右のパネルの幅（拡大率 ui を掛ける前）
final int MARGIN = 40;        // 地図の余白

// 駅間の指標（ビュー）
final String[] VIEW_NAMES = {"所要時間", "駅間OD人員", "重力モデル残差", "推定区間輸送量", "推定混雑度"};
final String[] VIEW_YEARS = {"現行ダイヤ", "2021年", "2021年", "2021年相当", "2021年度"};
final boolean[] VIEW_IS_2021 = {false, true, true, true, true};

// ノードの色（駅単体の指標）
final String[] COLOR_NAMES = {"なし", "地価", "夜間人口", "昼夜間人口比"};

// ---------------------------------------------------------------
// 状態
// ---------------------------------------------------------------
Network net;
Layout layout;
Warp warp;
int view = 0;
int colorInd = 1;
float alpha = 1.0;        // 地理アンカーの強さ（1 = 地図、0 = 力学配置のみ）
float strength = 0.6;     // 駅間の指標による力の強さ
int topK = 300;           // OD・重力モデル残差で使うペアの数
boolean paused = false;
boolean showPairs = false;

PFont fontS, fontM, fontL;

// 表示の座標変換（ワールド座標 m -> 画面 px）
//   fitCx, fitCy, fitScale: 今の配置全体が収まる表示（少しずつ追従させる）
//   zoom, panX, panY: ホイールとドラッグによる拡大・移動（fit からの差）
float fitCx, fitCy, fitScale;
float zoom = 1, panX = 0, panY = 0;
float camCx, camCy, camScale;

// 右のパネルの拡大率（画面の高さに合わせて、パネルの中身が収まるように決める）
float ui = 1;

// 自動スクリーンショット（環境変数 TRB_AUTOSHOT に保存先を入れると動く。確認用）
String autoDir = null;
int[][] autoSeq = {
  // {ビュー, 色, alpha x100, 検索などの操作も試すか}
  {0, 1, 100, 0}, {0, 1, 0, 0}, {1, 3, 0, 0}, {2, 3, 0, 0}, {3, 2, 0, 0}, {4, 1, 0, 0}, {0, 1, 100, 1}
};
int autoIdx = 0;
int autoFrame = 0;
final int AUTO_FRAMES = 600;


// 全画面で起動するか（false にするとウィンドウ。確認用の自動撮影と環境変数 TRB_WINDOWED でもウィンドウ）
final boolean FULLSCREEN = true;

void settings() {
  if (!FULLSCREEN || System.getenv("TRB_AUTOSHOT") != null || System.getenv("TRB_WINDOWED") != null) {
    size(1600, 920);
  } else {
    fullScreen();
  }
  smooth(4);
}


void setup() {
  surface.setTitle("TokyoRailwayBond");

  // 日本語フォント（見つかったものを使う）
  String fname = pickFont(new String[] {"BIZ UDPGothic", "Yu Gothic UI", "Hiragino Sans", "Meiryo",
                                        "Noto Sans CJK JP", "Noto Sans JP", "SansSerif"});
  fontS = createFont(fname, 14);
  fontM = createFont(fname, 16);
  fontL = createFont(fname, 24);

  // データの読み込みと配置の初期化
  net = new Network();
  net.load();
  layout = new Layout(net);
  layout.resetToGeo();
  warp = new Warp(net);
  fitCamera(true);

  // 確認用の自動スクリーンショット
  autoDir = System.getenv("TRB_AUTOSHOT");
  if (autoDir != null) startAutoStep();
}


void draw() {
  background(255);

  // 配置の更新（1 フレームに数回）
  if (!paused) {
    for (int i = 0; i < 3; i++) layout.step();
  }
  // ドラッグ中は表示の縮尺を固定する（掴んだ駅がずれないように）
  updateDrag();
  fitCamera(false);

  // 描画
  drawBasemap();
  drawPairs();
  drawEdges();
  drawNodes();
  drawHover();
  drawPanel();

  // 確認用の自動スクリーンショット
  if (autoDir != null) runAutoStep();
}


// ---------------------------------------------------------------
// フォント選び
// ---------------------------------------------------------------
String pickFont(String[] candidates) {
  String[] all = PFont.list();
  for (String c : candidates) {
    for (String a : all) {
      if (a.equals(c)) return c;
    }
  }
  return "SansSerif";
}


// ---------------------------------------------------------------
// 座標変換
// ---------------------------------------------------------------
float panelW() {
  return PANEL_W * ui;
}

float mapW() {
  return width - panelW();
}

void fitCamera(boolean immediate) {
  // 駅をドラッグしている間は fit を止める（掴んだ駅がマウスからずれないように）
  if (immediate || dragNodes.isEmpty()) {
    // 今の配置の外接矩形が地図の領域に収まるように、中心と縮尺を決める
    float minX = Float.MAX_VALUE, maxX = -Float.MAX_VALUE;
    float minY = Float.MAX_VALUE, maxY = -Float.MAX_VALUE;
    for (Node n : net.nodes) {
      minX = min(minX, n.x); maxX = max(maxX, n.x);
      minY = min(minY, n.y); maxY = max(maxY, n.y);
    }
    float w = mapW() - 2 * MARGIN;
    float h = height - 2 * MARGIN;
    float s = min(w / max(1, maxX - minX), h / max(1, maxY - minY));
    float cx = (minX + maxX) / 2;
    float cy = (minY + maxY) / 2;
    if (immediate) {
      fitCx = cx; fitCy = cy; fitScale = s;
    } else {
      fitCx = lerp(fitCx, cx, 0.08);
      fitCy = lerp(fitCy, cy, 0.08);
      fitScale = lerp(fitScale, s, 0.08);
    }
  }
  camCx = fitCx + panX;
  camCy = fitCy + panY;
  camScale = fitScale * zoom;
}

float sx(float x) {
  return mapW() / 2.0 + (x - camCx) * camScale;
}

float sy(float y) {
  // 北が上になるように y を反転する
  return height / 2.0 - (y - camCy) * camScale;
}

// 画面 px -> ワールド座標 m
float wx(float px) {
  return camCx + (px - mapW() / 2.0) / camScale;
}

float wy(float py) {
  return camCy - (py - height / 2.0) / camScale;
}

// ワールド座標の点を地図の領域の中央に持ってくる
void centerOn(float x, float y) {
  panX = x - fitCx;
  panY = y - fitCy;
}

void resetZoom() {
  zoom = 1;
  panX = 0;
  panY = 0;
}


// ---------------------------------------------------------------
// 操作
// ---------------------------------------------------------------
void keyPressed() {
  // Esc: 検索をやめる -> 選んだ駅の印を消す -> 終了
  if (key == ESC) {
    if (searchActive) {
      searchActive = false;
      key = 0;
    } else if (selected != null) {
      selected = null;
      query = "";
      key = 0;
    }
    return;
  }

  // 検索の入力中は、キーを検索欄に回す
  if (searchKeyPressed()) return;

  if (key == '/') startSearch(true);
  if (key >= '1' && key <= '5') view = key - '1';
  if (key == 'q') colorInd = 0;
  if (key == 'w') colorInd = 1;
  if (key == 'e') colorInd = 2;
  if (key == 'r') colorInd = 3;
  if (key == 'g') layout.resetToGeo();
  if (key == 'z') resetZoom();
  if (key == 'l') showPairs = !showPairs;
  if (key == ' ') paused = !paused;
  if (key == 's') saveFrame("screenshot-####.png");
}

void mousePressed() {
  if (autoDir != null) return;  // 自動撮影中は操作を受け付けない
  if (mouseX < mapW()) {
    searchActive = false;
    startDrag();
  } else {
    panelMousePressed();
  }
}

void mouseDragged() {
  if (autoDir != null) return;
  if (panning) {
    panX -= (mouseX - pmouseX) / camScale;
    panY += (mouseY - pmouseY) / camScale;
  }
  panelMouseDragged();
}

void mouseReleased() {
  dragSlider = -1;
  panning = false;
  for (Node a : dragNodes) a.pinned = false;
  dragNodes.clear();
}

// ホイール: マウスの位置を中心に拡大・縮小する
void mouseWheel(MouseEvent ev) {
  if (autoDir != null || mouseX >= mapW()) return;
  float x0 = wx(mouseX), y0 = wy(mouseY);
  zoom = constrain(zoom * pow(1.15, -ev.getCount()), 0.6, 20);
  camScale = fitScale * zoom;
  // マウスの下にあった点が、拡大後も同じ位置に来るように動かす
  camCx = x0 - (mouseX - mapW() / 2.0) / camScale;
  camCy = y0 + (mouseY - height / 2.0) / camScale;
  panX = camCx - fitCx;
  panY = camCy - fitCy;
}


// ---------------------------------------------------------------
// ドラッグ: 駅（ノード）か区間（エッジ）を掴んで動かす
//   駅を掴むとその駅だけ、区間を掴むと両端の駅を一緒に動かす。
//   掴んでいる間は力で動かさず、離すと力学に戻る。
//   何もないところを掴んだときは、表示を動かす
// ---------------------------------------------------------------
ArrayList<Node> dragNodes = new ArrayList<Node>();
boolean panning = false;
float dragLastX, dragLastY;   // 前のフレームのマウス位置（ワールド座標）

void startDrag() {
  dragNodes.clear();
  Node a = hovered();
  if (a != null) {
    dragNodes.add(a);
  } else {
    Edge e = hoveredEdge();
    if (e != null) {
      dragNodes.add(net.nodes.get(e.u));
      dragNodes.add(net.nodes.get(e.v));
    } else {
      panning = true;
    }
  }
  for (Node n : dragNodes) n.pinned = true;
  dragLastX = wx(mouseX);
  dragLastY = wy(mouseY);
}

void updateDrag() {
  if (dragNodes.isEmpty()) return;
  float x = wx(mouseX), y = wy(mouseY);
  for (Node n : dragNodes) {
    n.x += x - dragLastX;
    n.y += y - dragLastY;
  }
  dragLastX = x;
  dragLastY = y;
}

// マウスから 6 px 以内にある区間（非表示の路線は除く）
Edge hoveredEdge() {
  if (mouseX >= mapW()) return null;
  Edge best = null;
  float bd = 6;
  for (Edge e : net.edges) {
    if (!e.line.visible) continue;
    Node a = net.nodes.get(e.u), b = net.nodes.get(e.v);
    float d = distToSegment(mouseX, mouseY, sx(a.x), sy(a.y), sx(b.x), sy(b.y));
    if (d < bd) {
      bd = d;
      best = e;
    }
  }
  return best;
}

float distToSegment(float px, float py, float x1, float y1, float x2, float y2) {
  float dx = x2 - x1, dy = y2 - y1;
  float l2 = dx * dx + dy * dy;
  float t = l2 > 0 ? constrain(((px - x1) * dx + (py - y1) * dy) / l2, 0, 1) : 0;
  return dist(px, py, x1 + t * dx, y1 + t * dy);
}


// ---------------------------------------------------------------
// 確認用の自動スクリーンショット
// ---------------------------------------------------------------
void startAutoStep() {
  int[] s = autoSeq[autoIdx];
  view = s[0];
  colorInd = s[1];
  alpha = s[2] / 100.0;
  layout.resetToGeo();
  resetZoom();
  autoFrame = 0;

  // 検索・拡大・路線の非表示を試す
  if (s[3] == 1) {
    net.lineById.get("JR_YAMANOTE").visible = false;
    chooseStation(net.nodes.get(59));   // 新宿
    query = "shinj";
    startSearch(false);
  }
}

void runAutoStep() {
  autoFrame++;
  if (autoFrame < AUTO_FRAMES) return;
  saveFrame(autoDir + "/shot_" + autoIdx + ".png");
  autoIdx++;
  if (autoIdx >= autoSeq.length) {
    exit();
    return;
  }
  startAutoStep();
}
