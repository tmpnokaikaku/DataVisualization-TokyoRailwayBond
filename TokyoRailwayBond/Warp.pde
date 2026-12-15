// 背景の地図を、ノードの動きに合わせて歪ませる（移動最小二乗法 MLS、アフィン版）
//
// 参考: Schaefer, McPhail, Warren "Image Deformation Using Moving Least Squares" (2006)
//
// 制御点: 各駅の地図上の位置 p_j（動かない）と今の位置 q_j。
// 地図の点 v の行き先 f(v) は、重み w_j = 1 / |p_j - v|^2 で、
// p_j を q_j に最もよく写すアフィン変換を v に当てたもの。
// アフィン版では f(v) = sum_j c_vj * q_j と q について線形になり、係数 c_vj は p_j だけで決まる。
// そこで c_vj を起動時に 1 回計算し、毎フレームは積和だけで行き先を求める。
// すべての駅が地図の位置にあるとき（q = p）、f(v) = v になる。

class Warp {
  Network net;
  int nPts, nNodes;
  float[] px, py;       // 地図の点（元の位置）
  float[] wx, wy;       // 歪ませた位置
  float[][] coef;       // 係数 c_vj
  int[] ringStart, gridStart, labelIdx;

  final float EPS = 50;  // 駅に重なる点で重みが無限大にならないようにする距離（m）

  Warp(Network net) {
    this.net = net;
    nNodes = net.nodes.size();

    // 地図の点をひとつの配列に並べる（区の輪郭 -> 格子線 -> 区名の位置）
    FloatList xs = new FloatList(), ys = new FloatList();
    ringStart = new int[net.mapRings.size()];
    for (int r = 0; r < net.mapRings.size(); r++) {
      ringStart[r] = xs.size();
      float[] ring = net.mapRings.get(r);
      for (int i = 0; i < ring.length; i += 2) {
        xs.append(ring[i]);
        ys.append(ring[i + 1]);
      }
    }
    gridStart = new int[net.mapGrid.size()];
    for (int g = 0; g < net.mapGrid.size(); g++) {
      gridStart[g] = xs.size();
      float[] ln = net.mapGrid.get(g);
      for (int i = 0; i < ln.length; i += 2) {
        xs.append(ln[i]);
        ys.append(ln[i + 1]);
      }
    }
    labelIdx = new int[net.mapLabelPos.length];
    for (int i = 0; i < net.mapLabelPos.length; i++) {
      labelIdx[i] = -1;
      if (net.mapLabelPos[i] == null) continue;
      labelIdx[i] = xs.size();
      xs.append(net.mapLabelPos[i][0]);
      ys.append(net.mapLabelPos[i][1]);
    }
    px = xs.array();
    py = ys.array();
    nPts = px.length;
    wx = new float[nPts];
    wy = new float[nPts];

    // 係数の計算
    coef = new float[nPts][nNodes];
    double[] w = new double[nNodes];
    for (int k = 0; k < nPts; k++) {
      // 重みと、重み付き重心 p*
      double W = 0, cx = 0, cy = 0;
      for (int j = 0; j < nNodes; j++) {
        Node a = net.nodes.get(j);
        double dx = a.geoX - px[k], dy = a.geoY - py[k];
        w[j] = 1.0 / Math.max(dx * dx + dy * dy, EPS * EPS);
        W += w[j];
        cx += w[j] * a.geoX;
        cy += w[j] * a.geoY;
      }
      cx /= W;
      cy /= W;

      // S = sum w p^T p（p^ = p - p*）とその逆行列
      double s11 = 0, s12 = 0, s22 = 0;
      for (int j = 0; j < nNodes; j++) {
        Node a = net.nodes.get(j);
        double hx = a.geoX - cx, hy = a.geoY - cy;
        s11 += w[j] * hx * hx;
        s12 += w[j] * hx * hy;
        s22 += w[j] * hy * hy;
      }
      double det = s11 * s22 - s12 * s12;
      double i11 = s22 / det, i12 = -s12 / det, i22 = s11 / det;

      // c_j = (v - p*) S^-1 (w_j p^_j)^T + w_j / W
      double dvx = px[k] - cx, dvy = py[k] - cy;
      for (int j = 0; j < nNodes; j++) {
        Node a = net.nodes.get(j);
        double hx = a.geoX - cx, hy = a.geoY - cy;
        double A = w[j] * (dvx * (i11 * hx + i12 * hy) + dvy * (i12 * hx + i22 * hy));
        coef[k][j] = (float)(A + w[j] / W);
      }
    }
    println("warp points " + nPts);
  }

  // 今のノードの位置から、地図の点の行き先を求める
  void update() {
    float[] qx = new float[nNodes], qy = new float[nNodes];
    for (int j = 0; j < nNodes; j++) {
      qx[j] = net.nodes.get(j).x;
      qy[j] = net.nodes.get(j).y;
    }
    for (int k = 0; k < nPts; k++) {
      float[] c = coef[k];
      float x = 0, y = 0;
      for (int j = 0; j < nNodes; j++) {
        x += c[j] * qx[j];
        y += c[j] * qy[j];
      }
      wx[k] = x;
      wy[k] = y;
    }
  }
}
