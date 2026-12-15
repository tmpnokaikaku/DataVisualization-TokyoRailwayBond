// 駅名の検索
//
//   右のパネルの検索欄をクリックするか / キーで入力を始める。
//   漢字・ひらがな・カタカナ・ローマ字（shinjuku, sinjuku, tokyo など）で探せる。
//   上下キーで候補を選び、Enter かクリックで決める。決めた駅を中央に寄せて拡大し、印を付ける。
//   Esc で入力をやめる（もう一度 Esc で駅の印を消す）。

String query = "";
boolean searchActive = false;
boolean skipNextTyped = false;              // / キーで入力を始めたとき、その / を入れない
ArrayList<Node> results = new ArrayList<Node>();
int resultIdx = 0;
Node selected = null;                       // 検索で選んだ駅

final int MAX_RESULTS = 8;

// ---------------------------------------------------------------
// 文字の整え方
// ---------------------------------------------------------------

// カタカナをひらがなにする
String toHiragana(String s) {
  StringBuilder b = new StringBuilder();
  for (char c : s.toCharArray()) {
    if (c >= 'ァ' && c <= 'ヶ') c = (char)(c - 0x60);
    b.append(c);
  }
  return b.toString();
}

// ローマ字の表記ゆれをまとめる（ヘボン式と訓令式、長音の書き方の違いを同じ形にする）
String normRomaji(String s) {
  s = s.toLowerCase().replaceAll("[^a-z]", "");
  String[][] rules = {
    {"tsu", "tu"}, {"chi", "ti"}, {"ch", "ty"}, {"shi", "si"}, {"sh", "sy"},
    {"ji", "zi"}, {"j", "zy"}, {"fu", "hu"},
    {"mb", "nb"}, {"mp", "np"},
    {"ou", "o"}, {"oo", "o"}, {"uu", "u"}, {"ee", "e"}
  };
  for (String[] r : rules) s = s.replace(r[0], r[1]);
  return s;
}

boolean isAscii(String s) {
  for (char c : s.toCharArray()) if (c > 127) return false;
  return true;
}

// ---------------------------------------------------------------
// 候補を探す
//   前方一致を先に、その中は乗降客数の多い順
// ---------------------------------------------------------------
void updateResults() {
  results.clear();
  resultIdx = 0;
  String q = query.trim();
  if (q.length() == 0) return;

  String qh = toHiragana(q);
  String qr = isAscii(q) ? normRomaji(q) : "";

  final HashMap<Node, Integer> score = new HashMap<Node, Integer>();
  for (Node a : net.nodes) {
    int sc = -1;
    if (a.name.startsWith(q) || a.yomi.startsWith(qh) || (qr.length() > 0 && a.romaji.startsWith(qr))) {
      sc = 0;
    } else if (a.name.contains(q) || a.yomi.contains(qh) || (qr.length() > 0 && a.romaji.contains(qr))) {
      sc = 1;
    }
    if (sc >= 0) {
      score.put(a, sc);
      results.add(a);
    }
  }
  java.util.Collections.sort(results, new java.util.Comparator<Node>() {
    public int compare(Node p, Node q) {
      int c = Integer.compare(score.get(p), score.get(q));
      if (c != 0) return c;
      return Float.compare(passOrZero(q), passOrZero(p));
    }
  });
  while (results.size() > MAX_RESULTS) results.remove(results.size() - 1);
}

float passOrZero(Node a) {
  float p = a.passFor(false);
  return Float.isNaN(p) ? 0 : p;
}

// 駅を決める: 中央に寄せて拡大する
void chooseStation(Node a) {
  selected = a;
  searchActive = false;
  query = a.name;
  results.clear();
  zoom = max(zoom, 2.5);
  centerOn(a.x, a.y);
}

// ---------------------------------------------------------------
// キー入力（TokyoRailwayBond.pde の keyPressed / keyTyped から呼ぶ）
// ---------------------------------------------------------------
void startSearch(boolean byKey) {
  searchActive = true;
  skipNextTyped = byKey;
  updateResults();
}

// 入力中のキー操作。処理したら true
boolean searchKeyPressed() {
  if (!searchActive) return false;
  if (key == BACKSPACE) {
    if (query.length() > 0) query = query.substring(0, query.length() - 1);
    updateResults();
  } else if (key == ENTER || key == RETURN) {
    if (results.size() > 0) chooseStation(results.get(resultIdx));
  } else if (key == CODED && keyCode == DOWN) {
    if (results.size() > 0) resultIdx = (resultIdx + 1) % results.size();
  } else if (key == CODED && keyCode == UP) {
    if (results.size() > 0) resultIdx = (resultIdx + results.size() - 1) % results.size();
  }
  return true;
}

void keyTyped() {
  if (!searchActive) return;
  if (skipNextTyped) {
    skipNextTyped = false;
    return;
  }
  if (key == CODED || key < 32 || key == 127) return;
  query += key;
  updateResults();
}
