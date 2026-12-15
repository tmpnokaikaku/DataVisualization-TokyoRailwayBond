"""
駅間の指標の計算（build_dataset.py から呼ぶ。numpy だけで動く）

- shortest_times: 全ノードペアの最短所要時間と、その経路の乗換回数（同じ事業者内／事業者またぎ）
- fit_gravity_dc: 二重制約の重力モデル（ポアソン尤度でパラメータを格子探索）
- deviance_residual: 符号付きデビアンス残差

方法と確認の記録は docs/plan.md の 3.2 と 6。
"""

import heapq
import math
from collections import defaultdict

import numpy as np


def shortest_times(n_nodes, edges, line_operator, through, transfer_min):
    """
    edges: [{"id", "u", "v", "line", "time_min"}, ...]
    line_operator: 路線 id -> 事業者
    through: {(ノード, frozenset({路線a, 路線b})), ...} 乗換 0 分で直通できる組
    状態 = (ノード, 路線)。同じノードで路線を変えると transfer_min 分（直通の組は 0 分で、乗換に数えない）。
    出発ノードでの乗換はしない（どの路線からでも出発できるため）。
    同じ時間の経路が複数あるときは、乗換の少ない方を選ぶ。

    返り値: T（分）, X（同じ事業者内の乗換回数）, Q（事業者またぎの乗換回数）, path_edges(src, dst)
    """
    state_id = {}
    for e in edges:
        for n in (e["u"], e["v"]):
            state_id.setdefault((n, e["line"]), len(state_id))
    states = list(state_id)

    # 状態 -> [(状態, 時間, エッジ id or -1, 同じ事業者の乗換, 事業者またぎの乗換)]
    sg = defaultdict(list)
    for e in edges:
        a, b = state_id[(e["u"], e["line"])], state_id[(e["v"], e["line"])]
        sg[a].append((b, e["time_min"], e["id"], 0, 0))
        sg[b].append((a, e["time_min"], e["id"], 0, 0))
    node_states = defaultdict(list)
    for (n, l), s in state_id.items():
        node_states[n].append(s)
    for n, ss in node_states.items():
        for a in ss:
            for b in ss:
                if a == b:
                    continue
                la, lb = states[a][1], states[b][1]
                if (n, frozenset((la, lb))) in through:
                    sg[a].append((b, 0.0, -1, 0, 0))
                elif line_operator[la] == line_operator[lb]:
                    sg[a].append((b, transfer_min, -1, 1, 0))
                else:
                    sg[a].append((b, transfer_min, -1, 0, 1))

    INF = (math.inf, 0, 0)
    T = np.full((n_nodes, n_nodes), np.inf)
    X = np.zeros((n_nodes, n_nodes))
    Q = np.zeros((n_nodes, n_nodes))
    pred_all = {}
    for src in range(n_nodes):
        dist = {s: (0.0, 0, 0) for s in node_states[src]}
        pred = {}
        pq = [(0.0, 0, 0, s) for s in node_states[src]]
        while pq:
            d, x, q, s = heapq.heappop(pq)
            if (d, x + q, q) > (dist[s][0], dist[s][1] + dist[s][2], dist[s][2]):
                continue
            for s2, w, eid, dx, dq in sg[s]:
                if eid == -1 and states[s][0] == src:
                    continue
                nd = (d + w, x + dx, q + dq)
                old = dist.get(s2, INF)
                if (nd[0], nd[1] + nd[2], nd[2]) < (old[0], old[1] + old[2], old[2]):
                    dist[s2] = nd
                    pred[s2] = (s, eid)
                    heapq.heappush(pq, (nd[0], nd[1], nd[2], s2))
        for n2, ss in node_states.items():
            best = min((dist.get(s, INF) for s in ss), key=lambda t: (t[0], t[1] + t[2], t[2]))
            T[src, n2], X[src, n2], Q[src, n2] = best
        T[src, src], X[src, src], Q[src, src] = 0.0, 0, 0
        pred_all[src] = (dist, pred)

    def path_edges(src, dst):
        # src -> dst の最短経路が通るエッジ id（到達できなければ None）
        dist, pred = pred_all[src]
        cand = [s for s in node_states[dst] if s in dist]
        if not cand:
            return None
        s = min(cand, key=lambda s: (dist[s][0], dist[s][1] + dist[s][2], dist[s][2]))
        out = []
        while s in pred:
            s, eid = pred[s]
            if eid >= 0:
                out.append(eid)
        return out

    return T, X, Q, path_edges


def _balance(F, M, n_iter):
    # 対称の二重制約: O_hat = a_i a_j F_ij の行和が M_i に一致するよう a を求める
    a = np.where(M > 0, 1.0, 0.0)
    for _ in range(n_iter):
        rs = a * (F @ a)
        a = a * np.sqrt(np.divide(M, rs, out=np.zeros_like(M), where=rs > 0))
    return np.outer(a, a) * F


def fit_gravity_dc(O, T, X, Q, betas, c_sames, c_crosses, n_iter=300):
    """
    O: 対称の OD 行列（往復平均、対角 0）。行和 M_i = 範囲内の OD の合計を保つ
    O_hat_ij = a_i a_j T_ij^(-beta) exp(-c_same X_ij - c_cross Q_ij)
    パラメータはポアソン対数尤度 sum O log O_hat - sum O_hat が最大のものを格子から選ぶ。
    返り値: dict(beta, c_same, c_cross, O_hat, loglik, r2, on_edge)
      r2 = 上三角の OD についての 1 - 残差平方和 / 全平方和
      on_edge = 選んだ値が格子の端にあるパラメータ名（格子を広げる目安）
    """
    M = O.sum(axis=1)
    Ts = np.where(T > 0, T, 1.0)
    logT = np.log(Ts)
    best = None
    for b in betas:
        base = -b * logT
        for cs in c_sames:
            for cc in c_crosses:
                F = np.exp(base - cs * X - cc * Q)
                np.fill_diagonal(F, 0.0)
                Oh = _balance(F, M, n_iter)
                m = (O > 0) & (Oh > 0)
                ll = (O[m] * np.log(Oh[m])).sum() - Oh.sum()
                if best is None or ll > best[0]:
                    best = (ll, b, cs, cc, Oh)
    ll, b, cs, cc, Oh = best
    iu = np.triu_indices(len(O), 1)
    o, e = O[iu], Oh[iu]
    r2 = 1 - ((o - e) ** 2).sum() / ((o - o.mean()) ** 2).sum()
    on_edge = [name for name, v, grid in (("beta", b, betas), ("c_same", cs, c_sames), ("c_cross", cc, c_crosses))
               if len(grid) > 1 and v in (min(grid), max(grid))]
    return dict(beta=b, c_same=cs, c_cross=cc, O_hat=Oh, loglik=ll, r2=r2, on_edge=on_edge)


def deviance_residual(O, O_hat, min_od):
    """
    符号付きデビアンス残差 sign(O - O_hat) sqrt(2 (O log(O/O_hat) - (O - O_hat)))。
    実測 O が min_od 未満の組は nan（小さい OD の組の揺らぎを除く）。
    """
    with np.errstate(divide="ignore", invalid="ignore"):
        term = np.where(O > 0, O * np.log(np.where(O > 0, O, 1.0) / O_hat), 0.0)
        dev = 2.0 * (term - (O - O_hat))
        r = np.sign(O - O_hat) * np.sqrt(np.maximum(dev, 0.0))
    r[(O < min_od) | ~(O_hat > 0)] = np.nan
    np.fill_diagonal(r, np.nan)
    return r
