# セットアップ

[English](SETUP.md) | **日本語**

ホスト準備から OpenCode が動くまで。

> **まず §0。** この文書は当初、一次情報（モデルカード・GGUF リポジトリ・
> vLLM レシピ）だけから起こしたもので、何も実行していなかった。
> 2026-08-11 の実計測と突き合わせ済みで、§0 には
> **何が正しく、何が違い、途中で何が壊れたか**を記録してある。

## 0. 実際に何が起きたか

以下の主張はドキュメントから取り、間違っていたときの被害が大きい順に並べたもの。
2026-08-11 に実サーバ（RTX 5090 32GB、llama.cpp b10365）に対して全件を確認した。
詳細は
[`reports/2026-08-11-first-measurements.ja.md`](reports/2026-08-11-first-measurements.ja.md)。

| 主張 | 出どころ | 結果 |
|---|---|---|
| llama.cpp b10353 以降で対応 | GGUF リポジトリ README | **正しい。** master の b10365 で動く。ただし `00_preflight.sh` は `build: N` を grep するが現行 `llama-server` は `version: N` と出すので WARN になる。手で確認すること |
| `--jinja` が必須 | GGUF リポジトリ README | **正しい。** 付ければ `tool_calls` が配列で返る |
| effort はシステムプロンプトの `Reasoning strength: <level>` | モデルカード / vLLM レシピ | **実務上は誤り（後述）。** 行の内容は正しいが、渡し方が違う |
| greedy デコードは非対応 | vLLM レシピ | 未検証。ドライバは引き続き `temperature 0` を拒否する |
| `-c` は合計、`-np` で分割される | llama.cpp の仕様 | **正しい。** `-c 524288 -np 4` でサーバは `n_ctx_slot = 131072` と報告 |
| `--spec-type draft-dflash --spec-draft-n-max 15` | HF ブログ | **正しい。** サーバログに `block_size=16, n_extract=5`。wall-clock で +88% |
| パーサ名は `muse_glimmer` | vLLM レシピ | 未検証 — vLLM 列はまだ無い |

### reasoning のノブ: 第三者情報のほうが正しかった

§0 には以前、**チャットテンプレート側の reasoning 制御はモデルカードの
`Reasoning strength:` 行より強い**とする未検証のコミュニティ投稿と、
違いを理解する前に数字を公開するなという警告が載っていた。
**それは正しく、このハーネスは間違っている側にいた。**

`chat_template.jinja` に以下がある:

```jinja
{%- macro render_reasoning() -%}
  {%- set rs = reasoning_strength if reasoning_strength is defined and reasoning_strength else 'high' -%}
  {{- 'Reasoning strength: ' + rs + '.' -}}
{%- endmacro -%}
```

テンプレートは渡した内容の**後ろに**自前の行を追記し、既定値は `high`。
したがって行を手で書くと矛盾する 2 つの指示が並び、位置の後ろにある
テンプレート側が勝つ:

```
<|start|>system<|message|>Reasoning strength: low

Reasoning strength: high.
```

実測（n=5、temp 1.0、completion トークン中央値）:

| ノブ | low | medium | high | xhigh |
|---|---:|---:|---:|---:|
| システムプロンプト行 | 654 | — | 1154 | 1099 |
| `chat_template_kwargs` | 602 | 845 | 1193 | 1305 |

手書きの行は `low` は動かすが、**`high` と `xhigh` を分離できない** —
モデルカードがコーディングとエージェント用途に推奨している当の 2 段階である。
ドライバ 5 本はすべて `chat_template_kwargs.reasoning_strength` を送る。

どちらの経路も信用せず、自分でレンダリング結果を見ること。
`/apply-template` が実際のプロンプトを返す:

```bash
curl -s http://127.0.0.1:8080/apply-template -H 'Content-Type: application/json' \
  -d '{"messages":[{"role":"user","content":"hi"}],
       "chat_template_kwargs":{"reasoning_strength":"low"}}' \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["prompt"])'
```

`Reasoning strength:` の行が**ちょうど 1 本**、自分の値で出ていればよい。
deepseek-v4-flash-bench は同じ種類のバグで最重要の軸を落とした —
`chat_template_kwargs.thinking` は存在し、サーバも受け付け、そして何もしなかった。
**スイープを回す前に、ノブがトークン数を動かすことを確認すること。**

### 立ち上げまでに踏んだ失敗

数字が 1 つも出る前に 6 つ壊れた。どれも真の原因を名乗らない。

**ホストの egress が死んでいた。** 1 台目の GPU ボックスは、試した全ホスト
（HF・GitHub・PyPI・Ubuntu・Cloudflare）に対して 0〜9 KB/s しか出ない一方、
小さい API レスポンスは正常に返っていた。21 GB の取得は永久に終わらない。
**ダウンロードの前に**帯域を測ること:

```bash
curl -sSL -o /dev/null -w '%{speed_download} B/s\n' \
  'https://speed.cloudflare.com/__down?bytes=52428800'
```

**HF のダウンロード速度を測るときは `-L` を付ける。** `resolve/main/...` は 302 を
返し、CDN の本体はリダイレクトの先にある。`-L` が無いと約 1 KB の
リダイレクト本文を計測することになり、健全なリンクでも「HF に絞られている」と
結論してしまう。1 台目で実際にこれをやって誤診し、他の 4 ソースで決着した。

**cmake 3.22 は `CUDA_ARCHITECTURES=native` を解釈できない。** Ubuntu 22.04 の
標準がこれで、失敗は**本文が空の** `CMakeDetermineCompilerId` エラーとして出る。
CUDA の導入が壊れているように読めるが、`nvcc` 単体では `.cu` が普通に通る。
cmake 3.24 以上が必要。Ubuntu 24.04 の 3.28 なら問題ない。

**PEP 668 が `pip install` を止める。** 22.04 でも 24.04 でもシステム Python は
"externally managed" で、素の install は中断する。`--break-system-packages` が要る。
`01_download_model.sh` は既にこれで再試行するが、そのスクリプトより前に
`huggingface_hub` を入れる処理は自分で対処する必要がある。

**scala-cli のインストーラは成功を報告して `PATH` に何も残さない。**
`Scala CLI x.y.z is already installed and up-to-date` と表示しつつ、実体は
coursier キャッシュの入れ子パスにいる。symlink を張ること。さもないと
`00_preflight.sh` が警告し、Scala タスクが偽の `build=fail` になる。

**タスク自身のランタイム依存が §1 のリストに無い。** `python-fastapi-rest` は
5 回すべて `build=fail` できれいな `0/5` を返したが、原因は `fastapi` 未導入で、
import チェック内の `ModuleNotFoundError` だった。これは §1 が説明している
トラップそのものであり、その §1 自体が不完全だった — `python3` と `pytest` では
足りない。タスクが import するものを入れること:

```bash
pip install --break-system-packages fastapi httpx uvicorn
```

**`01_download_model.sh` は `MODEL_DIR` を作る前に `df` を実行する。**
新品のホストでは何もダウンロードしないうちに
`df: ...: No such file or directory` で落ちる。先に `mkdir -p "$MODEL_DIR"`。

## 1. ホスト

選んだビルドが載る VRAM の GPU 1 枚（README の表）。目標は RTX 5090 32GB。
比較先の Qwen3.6-27B がその機材だから。

ツールチェイン。`bench/tasks/*/verify.sh` がモデルの書いたコードを
コンパイルするため。**足りなくても「足りない」とは言ってくれない** —
タスクがただ失敗し、その言語が苦手なモデルに見える:

- `cargo`（Rust）
- `go`
- `scala-cli` + JDK
- `python3` と `pytest`（`agent_loop.py` のサンドボックス用）
- **タスク自身のランタイム依存**: `python-fastapi-rest` には `fastapi`・`httpx`・
  `uvicorn`。コンパイラと同じくらい効いており、同じ静かな壊れ方をする（§0 参照）

バージョンを固定してレポートに書く。deepseek-v4-flash-bench は
cargo 1.97.1 / scala-cli 1.15.0 / JDK 21.0.11 / go 1.23.4。
pass@1 を比較可能にしたいなら**これに揃える**こと。
コンパイラのバージョンが違えば通るコードも変わる。

## 2. llama.cpp を建てる

Muse Glimmer 対応は 2026-08-10 の **b10353** でマージされた。それ以前の
ビルドは GGUF を読み込んだうえでテンプレートで落ちるか、壊れた出力を返す。
どちらもバージョンが原因だとは言わない。

```bash
git clone https://github.com/ggml-org/llama.cpp ~/llama.cpp
cd ~/llama.cpp
cmake -B build -DGGML_CUDA=ON -DCMAKE_CUDA_ARCHITECTURES=native
cmake --build build --config Release -j
build/bin/llama-server --version    # 毎回レポートに記録する
```

Blackwell（sm_120）では `-DCMAKE_CUDA_ARCHITECTURES=native` が効く。
古いアーキテクチャ向けのビルドでも PTX JIT 経由で*動いてしまう*ため、
遅いまま気づかずスループットを測ることになる。

## 3. 設定と preflight

```bash
cd serving
cp llama_env.example.sh llama_env.sh    # gitignore 済み。環境固有の値はこちら
$EDITOR llama_env.sh                    # MODEL_DIR, LLAMA_CPP_DIR, QUANT
./00_preflight.sh                       # ここが赤いまま先に進まない
```

編集前に `llama_env.example.sh` のコメントを読むこと。ファイル末尾に
override を追記するなという注意は飾りではない。前身リポジトリで**両方の
書き方を実際に踏んでおり**、どちらもフラットな有効結果に見えるスイープを
1 回分無駄にしている。

## 4. ダウンロード

```bash
./01_download_model.sh                  # quant 1 つ + ドラフタで約 21 GB
BOTH_QUANTS=1 ./01_download_model.sh    # 約 38 GB。quant 間の差も測るなら
```

## 5. 起動

```bash
./02_serve_llamacpp.sh                  # フォアグラウンド。長いベンチは tmux で
```

起動前に 1 スロットあたりのコンテキストを表示する。**その行を読むこと。**
効くのはその値で、`-c` に渡した値ではない。

### 1 スロットあたりコンテキストについて

llama.cpp の `-c` は `-np` スロットで**共有される合計** KV 予算なので、
1 リクエストあたりは `-c / -np`。公式例の `-c 524288 -np 4` は各 131,072、
つまりモデル本来の 128K ウィンドウであって 512K ではない。

壊れ方は 2 通りあり、どちらも無言:

- `-c 131072 -np 4` は各リクエストに 32K しか与えない。長いエージェント
  ループは左から切り捨てられ、エラーは出ない。
- `opencode.json` の `limit.context` に `CTX_TOTAL` を書くと、OpenCode は
  サーバが保持する長さの 4 倍を送り続ける。

`bench/scripts/ctx_vram_sweep.sh` が両方の列を出すのはこのため。

### reasoning strength について

Muse Glimmer に thinking の on/off は無い。熟考の量は**システムプロンプト**の
1 行で決まる:

```
Reasoning strength: high
```

有効値は `low` / `medium` / `high` / `xhigh`。モデルカードはコーディングと
エージェント用途に `high` か `xhigh` を推奨している。`bench/scripts/` の
ドライバはすべて `--reasoning-strength` を取り、この行を注入する。
`off` はシステムメッセージ自体を送らない — テンプレート既定の挙動を見る
唯一の方法。

**スイープの前にノブが動くことを確認する。** `03_smoke.sh` は同じ文章題を
`low` と `xhigh` で投げ、両方の completion トークン数を表示する。
近い値なら、その行はテンプレートに届いていない。`reasoning_sweep.sh` の
数字はすべて単一設定まわりのノイズになる。

### サンプリングプロファイルについて

```bash
SAMPLING_PROFILE=card ...   # temp 1.0 / top_p 0.95 / top_k 64（モデルカード）
SAMPLING_PROFILE=cab  ...   # temp 0.6 / top_p 0.95 / top_k 20（既存の列）
```

両方回す。`card` は Glimmer 本来の動作点、`cab` は Qwen3.6-27B と
DeepSeek-V4-Flash の数字と同じ表に置ける唯一の設定。互いに逆方向へ有利に
働くので、片方だけの公開は方向の決まった誤りになる。

`temperature 0` は使わない。vLLM のレシピは、このモデルで greedy デコードが
非対応であること、同一の temp 0 リクエストが異なる長さで返ったことを
明記している。Python ドライバ 3 本はいずれもこれを拒否する。

## 6. 疎通確認

```bash
./03_smoke.sh                           # 別シェルから
```

4 節あり、**4 つとも通るまでベンチの結果に意味は無い**:

1. `/v1/models` — サーバが起動し、alias が `SERVED_NAME` と一致している。
2. 単発生成 — content が返り、`reasoning_content` を見れば reasoning が
   分離されているか `content` にインラインで混ざっているか分かる。
3. reasoning strength — `low` と `xhigh` で明確にトークン数が違うこと。
4. tool call — `tool_calls` が `NONE` ではなく中身のある配列であること。

(4) が `NONE` なら、表示された `content` を見る。このモデルは JSON ではなく
XML 形式の tool call を出すので、**呼び出しが平文で見えている＝パーサが
無い**（`--jinja` 忘れ、またはビルドが古い）のであって、モデルの失敗ではない。
この区別のためだけに `03_smoke.sh` がある。

## 7. 投機的デコード

コーディングタスクに何時間も使う前に、ドラフタが効いていることを確かめる。

```bash
# SPEC_MODE=dflash（既定）で起動した状態で
python3 bench/scripts/spec_decode_accept.py --label dflash15 --out "$BENCH_OUT/spec-dflash15.json"
# 落として SPEC_MODE=off で起動し直して
python3 bench/scripts/spec_decode_accept.py --label off --out "$BENCH_OUT/spec-off.json"
```

両方で `decode_tok_s` がほぼ同じなら、ドラフタは何もしていない。
出力は正しいままなので、ハーネスの他の部分は誰も気づかない。

DFlash はブロック拡散のドラフタで、1 回の forward で 16 トークンのブロックを
まとめて提案する。したがって**トークン単位の受理率が低くても大きな高速化に
なりうるし、その逆もある**。判断は wall-clock の `decode_tok_s` で行うこと。
比率ではない。

## 8. vLLM（第 2 列）

```bash
./02b_serve_vllm.sh
```

公式レシピより: `--tool-call-parser muse_glimmer` と
`--reasoning-parser muse_glimmer` は**両方必須で、セットで使う**。
reasoning パーサはリクエスト側に `skip_special_tokens=False` を要求する。

重みサイズ: BF16 59.58 GB、FP8 32.78 GB、NVFP4 25.42 GB（Blackwell のみ）。
32 GB 1 枚に載るのは FP8 か NVFP4 だけで、**どちらも GGUF 列と同じ重みではない**。
レポートにはどれを使ったか必ず書く。書かなければその行は何とも比較できない。

## 9. OpenCode

[`opencode/README.md`](../opencode/README.ja.md) を参照。

## 10. レポート

`docs/reports/YYYY-MM-DD-<topic>.md`。cab / deepseek-v4-flash-bench と同じ命名。
測定条件を先頭に書く — llama.cpp のビルド、quant、`SPEC_MODE`、
`CTX_TOTAL`/`N_PARALLEL` と結果の 1 スロットあたりコンテキスト、
`SAMPLING_PROFILE` と実際の temp/top_p/top_k、`REASONING_STRENGTH`、n。
`bench/scripts/run_all.sh` が 0/4 ステップでこのブロックをそのまま出力する。
**書いていない数字は再現できない。**

**ホストを落とす前に `$BENCH_OUT` を退避すること。**
deepseek-v4-flash-bench は 2026-08-02 の生成物を pod ごと失い、
レポートの表を端末のスクロールバックから書き起こす羽目になった。
