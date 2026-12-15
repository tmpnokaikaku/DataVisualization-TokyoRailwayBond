// TokyoRailwayBond
// 東京 23 区の鉄道網（JR 在来線・東京メトロ・都営地下鉄 4 線）を、
// 地図と「駅間の指標」による力学配置の間で変形させる可視化（たたき台）
//
// 操作:
//   1-5      駅間の指標（配置を決める力）を切り替える
//   q w e r  ノードの色（駅単体の指標）を切り替える
//   右のパネル  ボタンとスライダーでも操作できる
//   g        地図の位置に戻す
//   l        OD・重力モデル残差のペアを線で表示する / 消す
//   m        背景の地図を全ビューで歪ませる / 所要時間ビューだけにする
//   space    一時停止 / 再開
//   s        画面を PNG で保存する

// ---------------------------------------------------------------
// 画面の設定
// ---------------------------------------------------------------
final int PANEL_W = 400;      // 右のパネルの幅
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

// 表示の座標変換（ワールド座標 m -> 画面 px）。少しずつ追従させる
float camCx, camCy, camScale;

// 自動スクリーンショット（環境変数 TRB_AUTOSHOT に保存先を入れると動く。確認用）
String autoDir = null;
int[][] autoSeq = {
  // {ビュー, 色, alpha x100}
  {0, 1, 100}, {0, 1, 0}, {1, 3, 0}, {2, 3, 0}, {3, 2, 0}, {4, 1, 0}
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
  fontS = createFont(fname, 12);
  fontM = createFont(fname, 15);
  fontL = createFont(fname, 22);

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
  if (dragNodes.isEmpty()) fitCamera(false);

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
void fitCamera(boolean immediate) {
  // 今の配置の外接矩形が地図の領域に収まるように、中心と縮尺を決める
  float minX = Float.MAX_VALUE, maxX = -Float.MAX_VALUE;
  float minY = Float.MAX_VALUE, maxY = -Float.MAX_VALUE;
  for (Node n : net.nodes) {
    minX = min(minX, n.x); maxX = max(maxX, n.x);
    minY = min(minY, n.y); maxY = max(maxY, n.y);
  }
  float w = width - PANEL_W - 2 * MARGIN;
  float h = height - 2 * MARGIN;
  float s = min(w / max(1, maxX - minX), h / max(1, maxY - minY));
  float cx = (minX + maxX) / 2;
  float cy = (minY + maxY) / 2;
  if (immediate) {
    camCx = cx; camCy = cy; camScale = s;
  } else {
    camCx = lerp(camCx, cx, 0.08);
    camCy = lerp(camCy, cy, 0.08);
    camScale = lerp(camScale, s, 0.08);
  }
}

float sx(float x) {
  return (width - PANEL_W) / 2.0 + (x - camCx) * camScale;
}

float sy(float y) {
  // 北が上になるように y を反転する
  return height / 2.0 - (y - camCy) * camScale;
}


// ---------------------------------------------------------------
// 操作
// ---------------------------------------------------------------
void keyPressed() {
  if (key >= '1' && key <= '5') view = key - '1';
  if (key == 'q') colorInd = 0;
  if (key == 'w') colorInd = 1;
  if (key == 'e') colorInd = 2;
  if (key == 'r') colorInd = 3;
  if (key == 'g') layout.resetToGeo();
  if (key == 'l') showPairs = !showPairs;
  if (key == 'm') warpAll = !warpAll;
  if (key == ' ') paused = !paused;
  if (key == 's') saveFrame("screenshot-####.png");
}

void mousePressed() {
  if (autoDir != null) return;  // 自動撮影中は操作を受け付けない
  if (mouseX < width - PANEL_W) {
    startDrag();
  } else {
    panelMousePressed();
  }
}

void mouseDragged() {
  if (autoDir != null) return;
  panelMouseDragged();
}

void mouseReleased() {
  dragSlider = -1;
  for (Node a : dragNodes) a.pinned = false;
  dragNodes.clear();
}


// ---------------------------------------------------------------
// ドラッグ: 駅（ノード）か区間（エッジ）を掴んで動かす
//   駅を掴むとその駅だけ、区間を掴むと両端の駅を一緒に動かす。
//   掴んでいる間は力で動かさず、離すと力学に戻る
// ---------------------------------------------------------------
ArrayList<Node> dragNodes = new ArrayList<Node>();
float dragLastX, dragLastY;   // 前のフレームのマウス位置（ワールド座標）

float wx(float px) {
  return camCx + (px - (width - PANEL_W) / 2.0) / camScale;
}

float wy(float py) {
  return camCy - (py - height / 2.0) / camScale;
}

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

// マウスから 6 px 以内にある区間
Edge hoveredEdge() {
  Edge best = null;
  float bd = 6;
  for (Edge e : net.edges) {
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
  autoFrame = 0;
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
