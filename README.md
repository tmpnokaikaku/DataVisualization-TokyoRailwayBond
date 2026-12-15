# TokyoRailwayBond

東京 23 区の鉄道網（JR 在来線・東京メトロ・都営地下鉄 4 線）を、地図と「駅間の指標」による力学配置の間で変形させる可視化。
方針は `docs/plan.md`。

## 動かす

Processing 4 で `TokyoRailwayBond/` を開いて実行する。必要なデータは `TokyoRailwayBond/data/` に入っている。
全画面で起動する（Esc で終了）。ウィンドウで開くときは `TokyoRailwayBond.pde` の `FULLSCREEN` を `false` にする。

| 操作 | 内容 |
|---|---|
| 1-5 / パネルのボタン | 駅間の指標（所要時間・駅間OD人員・重力モデル残差・推定区間輸送量・推定混雑度） |
| q w e r / パネルのボタン | ノードの色（なし・地価・夜間人口・昼夜間人口比） |
| スライダー | 地理アンカー α（1 = 地図）、指標の力、上位ペア数 |
| 路線一覧をクリック | その路線の表示・非表示（他の路線も通る駅は残る） |
| / または検索欄 | 駅名の検索（漢字・かな・ローマ字）。Enter かクリックで、その駅を中央に寄せて拡大 |
| ホイール / z | 拡大・縮小 / 元に戻す |
| g / l / space / s | 地図に戻す / ペアの線 / 一時停止 / 画面保存 |
| マウスを駅に重ねる | 駅の値を表示 |
| 駅・区間をドラッグ | その駅（区間なら両端）を動かす。離すと力学に戻る。何もないところのドラッグは表示の移動 |

## データを作り直す

```sh
~/University/.venv/bin/python scripts/fetch_data.py     # 生データを data/raw/ に取得（約 500 MB）
~/University/.venv/bin/python scripts/build_dataset.py  # TokyoRailwayBond/data/ の CSV を作る
~/University/.venv/bin/python scripts/build_basemap.py  # 背景の地図（basemap.csv、basemap_grid.csv）を作る
~/University/.venv/bin/python scripts/build_yomi.py     # 駅名の読み（station_yomi.csv、検索用）を作る
```

- 手で入れる値は `data/manual/line_params.csv`（路線の色・平均速度の元になる所要時間・2021 年度の公表混雑率）。
- 加工の記録（まとめた駅、直した区間、回帰係数など）は `TokyoRailwayBond/data/build_report.txt`。

## フォルダ

| パス | 中身 |
|---|---|
| `TokyoRailwayBond/` | Processing スケッチと、読み込む CSV |
| `scripts/` | データの取得・加工（Python） |
| `data/raw/` | 生データ（スクリプトで取得。共有不要） |
| `data/manual/` | 手で入れた値 |
| `docs/` | 方針（plan.md）と調査記録 |
