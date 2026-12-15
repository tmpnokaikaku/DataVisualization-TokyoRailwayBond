// 力学配置
//
// 全ビュー共通の土台:
//   - 弱い路線バネ（全区間で同じ自然長・強さ）
//   - 全駅どうしの斥力
//   - 地理アンカー（強さ alpha）
// その上に、選んだ駅間の指標の力を 1 種類だけ足す:
//   - 所要時間      配置上の距離を最短時間に近づける（ストレス最小化）
//   - 駅間OD人員    OD 上位 topK 組に、log(OD) に比例する引力
//   - 重力モデル残差  残差が正の上位 topK 組に、残差に比例する引力
//   - 推定区間輸送量  路線バネの強さを輸送量に比例させる
//   - 推定混雑度    路線バネの強さを混雑度に比例させる
//
// 力は「1 ステップで動く距離（m）」として足し合わせ、上限をかけて動かす（過減衰の動き）

class Layout {
  Network net;
  int n;
  float L0;           // 路線バネの自然長（地図上の区間長の中央値、m）
  float timeScale;    // 所要時間（分）-> 距離（m）の換算
  float[] fx, fy;

  // 力の係数
  final float K_BASE = 0.02;     // 共通の路線バネ
  final float K_REP = 0.02;      // 斥力（距離 L0 のときに L0 の何割動かすか）
  final float REP_CUT = 3.0;     // 斥力を計算する距離の上限（L0 の倍数）
  final float K_ANCHOR = 0.08;   // 地理アンカー
  final float K_STRESS = 0.25;   // 所要時間
  final float K_PAIR = 0.04;     // OD・重力モデル残差
  final float K_EDGE = 0.10;     // 推定区間輸送量・推定混雑度
  final float MAX_STEP = 0.1;    // 1 ステップで動ける距離の上限（L0 の倍数）

  Layout(Network net) {
    this.net = net;
    n = net.nodes.size();
    fx = new float[n];
    fy = new float[n];

    // 自然長: 地図上の区間長の中央値
    float[] ds = new float[net.edges.size()];
    for (int i = 0; i < ds.length; i++) {
      Edge e = net.edges.get(i);
      Node a = net.nodes.get(e.u), b = net.nodes.get(e.v);
      ds[i] = dist(a.geoX, a.geoY, b.geoX, b.geoY);
    }
    L0 = sort(ds)[ds.length / 2];

    // 所要時間の換算: 全ペアで「地図上の距離の合計 / 所要時間の合計」
    double sd = 0, st = 0;
    for (int i = 0; i < n; i++) {
      for (int j = i + 1; j < n; j++) {
        Node a = net.nodes.get(i), b = net.nodes.get(j);
        sd += dist(a.geoX, a.geoY, b.geoX, b.geoY);
        st += net.time[i][j];
      }
    }
    timeScale = (float)(sd / st);
    println("L0 = " + L0 + " m, timeScale = " + timeScale + " m/min");
  }

  void resetToGeo() {
    for (Node a : net.nodes) {
      a.x = a.geoX;
      a.y = a.geoY;
    }
  }

  void step() {
    java.util.Arrays.fill(fx, 0);
    java.util.Arrays.fill(fy, 0);

    // --- 共通の土台 ---
    // 弱い路線バネ
    for (Edge e : net.edges) spring(e.u, e.v, L0, K_BASE, false);

    // 斥力
    float cut = REP_CUT * L0;
    for (int i = 0; i < n; i++) {
      Node a = net.nodes.get(i);
      for (int j = i + 1; j < n; j++) {
        Node b = net.nodes.get(j);
        float dx = a.x - b.x, dy = a.y - b.y;
        float d = sqrt(dx * dx + dy * dy);
        if (d > cut) continue;
        d = max(d, 0.05 * L0);
        float f = K_REP * L0 * sq(L0 / d);
        float ux = dx / d, uy = dy / d;
        fx[i] += f * ux; fy[i] += f * uy;
        fx[j] -= f * ux; fy[j] -= f * uy;
      }
    }

    // 地理アンカー
    for (int i = 0; i < n; i++) {
      Node a = net.nodes.get(i);
      fx[i] += alpha * K_ANCHOR * (a.geoX - a.x);
      fy[i] += alpha * K_ANCHOR * (a.geoY - a.y);
    }

    // --- 駅間の指標の力 ---
    if (view == 0) stressForce();
    if (view == 1) pairForce(net.odPairs, true);
    if (view == 2) pairForce(net.gravPairs, false);
    if (view == 3) for (Edge e : net.edges) spring(e.u, e.v, L0, strength * K_EDGE * e.vol / net.maxVol, false);
    if (view == 4) for (Edge e : net.edges) spring(e.u, e.v, L0, strength * K_EDGE * e.cong / net.maxCong, false);

    // --- 移動（上限つき） ---
    float maxStep = MAX_STEP * L0;
    for (int i = 0; i < n; i++) {
      Node a = net.nodes.get(i);
      if (a.pinned) continue;  // マウスで掴んでいる駅は動かさない
      float m = sqrt(fx[i] * fx[i] + fy[i] * fy[i]);
      float s = m > maxStep ? maxStep / m : 1;
      a.x += fx[i] * s;
      a.y += fy[i] * s;
    }

    // α = 1 のときは地図の位置そのものにする
    if (alpha >= 0.99) {
      for (Node a : net.nodes) {
        if (a.pinned) continue;
        a.x = lerp(a.x, a.geoX, 0.3);
        a.y = lerp(a.y, a.geoY, 0.3);
      }
    }
  }

  // バネ: 距離を自然長 rest に近づける。pullOnly なら縮める向きだけ
  void spring(int i, int j, float rest, float k, boolean pullOnly) {
    if (k <= 0) return;
    Node a = net.nodes.get(i), b = net.nodes.get(j);
    float dx = b.x - a.x, dy = b.y - a.y;
    float d = max(sqrt(dx * dx + dy * dy), 1);
    float diff = d - rest;
    if (pullOnly && diff < 0) return;
    float f = k * diff;
    float ux = dx / d, uy = dy / d;
    fx[i] += f * ux; fy[i] += f * uy;
    fx[j] -= f * ux; fy[j] -= f * uy;
  }

  // 所要時間: 各駅の目標位置を、ほかの全駅から見た「所要時間ぶん離れた位置」の重み付き平均とする
  // （重み 1/D^2。ストレス最小化の局所版）
  void stressForce() {
    for (int i = 0; i < n; i++) {
      Node a = net.nodes.get(i);
      float tx = 0, ty = 0, ws = 0;
      for (int j = 0; j < n; j++) {
        if (i == j) continue;
        Node b = net.nodes.get(j);
        float D = net.time[i][j] * timeScale;
        if (D <= 0) continue;
        float dx = a.x - b.x, dy = a.y - b.y;
        float d = max(sqrt(dx * dx + dy * dy), 1);
        float w = 1.0 / (D * D);
        tx += w * (b.x + D * dx / d);
        ty += w * (b.y + D * dy / d);
        ws += w;
      }
      fx[i] += strength * K_STRESS * (tx / ws - a.x);
      fy[i] += strength * K_STRESS * (ty / ws - a.y);
    }
  }

  // OD・重力モデル残差: 上位 topK 組に引力（縮める向きだけ）
  void pairForce(ArrayList<Pair> ps, boolean useLog) {
    int k = min(topK, ps.size());
    if (k == 0) return;
    float vmax = useLog ? log(ps.get(0).value) : ps.get(0).value;
    float vmin = useLog ? log(ps.get(k - 1).value) : ps.get(k - 1).value;
    for (int i = 0; i < k; i++) {
      Pair p = ps.get(i);
      float v = useLog ? log(p.value) : p.value;
      // 上位 k 組の中で 0.2..1 に正規化した強さ
      float w = 0.2 + 0.8 * (vmax > vmin ? (v - vmin) / (vmax - vmin) : 1);
      spring(p.u, p.v, L0, strength * K_PAIR * w, true);
    }
  }
}
