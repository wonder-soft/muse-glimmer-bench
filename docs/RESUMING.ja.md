# セッション再開手順

[English](RESUMING.md) | **日本語**

**計測はゼロ。** ハーネスは完成しサービング手順も書いてあるが、
**このリポジトリのスクリプトは実サーバに対して一度も実行しておらず、
GPU も用意していない。** §1 より下はすべて未検証。M0 から始めること。

## 0. 最初に読むもの

| ドキュメント | 内容 |
|---|---|
| [`README.md`](../README.ja.md) | 何を測るか、問い、機材とディスク、計測の作法 |
| [`docs/SETUP.md`](SETUP.ja.md) | ホスト準備から OpenCode まで。**信用する前に §0 を読む** |
| [`opencode/README.md`](../opencode/README.ja.md) | OpenCode 側で何を測るか |
| [wonder-soft/deepseek-v4-flash-bench](https://github.com/wonder-soft/deepseek-v4-flash-bench) | 比較先。その M4 レポートがこのリポジトリの答える対象 |
| [letusfly85/coding-agent-bench](https://github.com/letusfly85/coding-agent-bench) | タスクと評価軸の出どころ。Qwen3.6-27B の列 |

## 1. 現在の到達点

| 項目 | 状態 |
|---|---|
| 機材選定 | **机上で決定。** コンシューマ GPU 1 枚、RTX 5090 32GB 想定。未調達 |
| VRAM / ディスク見積り | **モデルカードからの導出**であって実測ではない。VRAM 約 20〜23 GiB、ディスク約 60 GiB |
| `serving/` スクリプト 00〜03, 02b | **書いたが未実行。** すべて一次ドキュメント由来 |
| `bench/scripts/` | **作成済み。** cab 由来 6 本を適合、4 本が新規または書き直し（§3） |
| `bench/tasks/` | **cab とバイト単位で同一**（deepseek-v4-flash-bench 経由）。**変更しないこと** — 比較可能性の根拠 |
| llama.cpp のビルド要件 | b10353 以降。GGUF リポジトリ README 由来。未検証 |
| reasoning strength の仕組み | システムプロンプトの 1 行。モデルカード由来。**未検証、かつ第三者から異論あり** — SETUP §0 |
| 計測結果 | **無し** |

## 2. 次にやること（この順で）

### M0. 起動を通す

```bash
cd serving
cp llama_env.example.sh llama_env.sh
$EDITOR llama_env.sh            # MODEL_DIR, LLAMA_CPP_DIR, QUANT
./00_preflight.sh               # 赤いまま先に進まない
./01_download_model.sh          # 約 21 GB
./02_serve_llamacpp.sh          # フォアグラウンド
./03_smoke.sh                   # 別シェルから
```

**`03_smoke.sh` の 4 節すべてが通るまで M0 は終わりではない。**
第 3 節（reasoning strength でトークン数が変わる）と第 4 節
（`tool_calls` が `NONE` でない）も含めて。

そのうえで、このリポジトリが代わりにやれないことをやる: **SETUP §0 を
1 項目ずつ潰し、どの主張が成立してどれが崩れたかを `docs/SETUP.md` に
書き戻す。** サーバが起動したことより、その表のほうが M0 の成果物。
前身リポジトリの §0 — 6 つの失敗、どれも真の原因とは別のことを言ってくる —
はあのリポジトリで一番役に立つページで、それは誰かが**実際に起きたことを
書き残したから**存在している。

### M1. reasoning のノブが本物か確認する

M2〜M6 より先。軸が丸ごとこれに依存しており、しかも「ドキュメントに書かれた
機構は 2 つあるうちの弱いほうだ」という未検証の主張が出ているため。

1. `03_smoke.sh` 第 3 節で `low` と `xhigh` のトークン数に明確な差が出ること。
2. チャットテンプレートをダンプし（コマンドは SETUP §0）、
   `chat_template_kwargs` が向きうる分岐が無いか探す。
3. テンプレート側により強い制御があるなら、**軸をそちらに切り替え**、
   変更を SETUP に書く。

ノブがまったく動かないなら、そう報告して reasoning 軸を落とす。
ノイズをスイープしない。deepseek-v4-flash-bench の thinking モードが
未解決のまま残っているのはまさにこの理由で、あのレポートはそれを正直に書いている。

### M2. コンテキスト上限

```bash
bash bench/scripts/ctx_vram_sweep.sh
```

1 スロットあたりと合計を分けて出す。起動できた最大の per-slot 値を
`CTX_TOTAL = per_slot * N_PARALLEL` として `serving/llama_env.sh` に固定し、
`opencode/opencode.json` の `limit.context` には **per-slot の値**を入れる。
別の数字であり、混同すると OpenCode はサーバが黙って切り捨てる長さを送り続ける。

DeepSeek のときほど面白くはならないはず。131,072 がモデルのウィンドウ全体
なので、問いは「1M にどれだけ届かないか」ではなく「カードに載るか」だけ。

### M3. DFlash が受理しているか

```bash
python3 bench/scripts/spec_decode_accept.py --label dflash15 --out "$BENCH_OUT/spec-dflash15.json"
# SPEC_MODE=off で起動し直して
python3 bench/scripts/spec_decode_accept.py --label off --out "$BENCH_OUT/spec-off.json"
```

両方で `decode_tok_s` が同じならドラフタは死んでいる。出力は正しいままなので
他のどこも教えてくれない。前身リポジトリでは MTP が +36% だった。
壊れたサーバ上でタスクを 1 日測る前に、1 時間かける価値がある。

### M4. スループットのベースライン

```bash
python3 bench/scripts/bench_throughput.py --slots "$N_PARALLEL" --out "$BENCH_OUT/throughput.json"
```

サーバの `-np` スロット数を超える並列数を要求しないこと。超えた分はキューに
入り、合計値が GPU とは無関係の理由で頭打ちになる。スクリプトは警告を出すが、
スクロールで見落としやすい。

目安として、DeepSeek-V4-Flash は RTX PRO 6000 ×2 で
**合計 674 tok/s、単発 約 106 tok/s**。30B / 1 枚は合計では決定的に負けるはず。
**単発で負けるかどうか**が、OpenCode 1 セッションの体感を決める問い。

### M5. コーディング性能と、本命の比較

```bash
SAMPLING_PROFILE=card N=5 bash bench/scripts/run_repeat.sh
SAMPLING_PROFILE=cab  N=5 bash bench/scripts/run_repeat.sh
bash bench/scripts/reasoning_sweep.sh
python3 bench/scripts/tool_call_fidelity.py --out "$BENCH_OUT/tool_call.json"
python3 bench/scripts/agent_loop.py \
  --task-dir bench/tasks/agent-multi-bug/project \
  --work-root "$BENCH_OUT/agent/multi-bug" \
  --out "$BENCH_OUT/agent_loop_multi.json" \
  --episodes 5 --pytest-bin "$(command -v python3)"
```

`bench/scripts/run_all.sh` が単一プロファイル分をまとめて回す。

**n=1 で pass@1 を出さない。** cab には n=1 と n=5 で結論が逆転した実績がある。

**レポートの中心に据えるべき行は、一番良い行ではない。**
`reasoning_sweep.sh` の結果のうち、**完了トークン中央値が DeepSeek の
846〜2,326 の帯に入る行**を、`SAMPLING_PROFILE=cab` の DeepSeek と比較する。
それがトークン予算を揃えた比較で、deepseek-v4-flash-bench にはできず
このリポジトリにだけできることでもある。

比較先の数字（同レポート M4、DeepSeek は非 thinking、n=5）:

| | DeepSeek-V4-Flash | Qwen3.6-27B |
|---|---:|---:|
| Go pass@1 | 5/5 | 5/5 |
| Python pass@1 | 4/5 | 5/5 |
| Rust pass@1 | 2/5 | 0/5 |
| Scala pass@1 | 0/5 | 0/5 |
| ツール選択精度 | 28/30 | 27/30 |
| エージェント完遂 | 18/18 | 18/18 |
| 不正な tool call | 0/169 | 0/166 |

モデル規模の差が出たのは Rust。Scala は両者とも失敗。
エージェントループは何も分離しなかった。

### M6. OpenCode 実運用

[`opencode/README.md`](../opencode/README.ja.md)。`agent_loop.py` と
**同じタスク**で回す。そうすれば両者の食い違いが、モデルの限界か
クライアント側の足回りかを切り分ける。

## 3. deepseek-v4-flash-bench との違い

あちらを知っているなら、差分はここだけ。それ以外は意図的に同じ。

| | |
|---|---|
| サーバ | vLLM ではなく llama.cpp `llama-server`。理由: 比較先の Qwen3.6-27B が llama.cpp であり、モデルとスタックを同時に変えると差の帰属が不明になる。vLLM は `02b_serve_vllm.sh` の別列 |
| env ファイル | `vllm_env.sh` ではなく `serving/llama_env.sh`。gitignore の扱いは同じ |
| `temperature: 0` | **全廃。** このモデルは greedy デコード非対応。cab の `tool_call_fidelity.py` と `spec_decode_accept.py` は両方使っていた。Python ドライバ 3 本は `--temperature 0` を拒否する |
| サンプリング | 固定 1 組ではなく 2 プロファイル（`card` 1.0/0.95/64、`cab` 0.6/0.95/20）。出力ディレクトリ名にプロファイルが入り、混ざらない |
| `--reasoning-strength` | 新規。ドライバ 3 本すべてに追加し、システムプロンプト行として注入。`metrics.json` と各サマリに必ず記録 |
| `--max-tokens` | 引き上げ（tool call 4096→16384、エージェントループ 8192→16384）。`high`/`xhigh` では 1 行の tool call の前に熟考するため、打ち切られた応答が "no tool call emitted" として数えられる。モデルの失敗に見えるハーネスの副作用 |
| `ctx_vram_sweep.sh` | llama.cpp 向けに書き直し。**per-slot** をスイープして両方の列を出す（`-c` が `-np` で割られるため） |
| `bench_throughput.sh` | `bench_throughput.py` に置き換え。`vllm bench serve` はこの経路に無く、`--model` を HF repo id として解決しようとする |
| `spec_decode_accept.py` | llama-server のリクエスト単位 `draft_n`/`draft_n_accepted` を優先し、vLLM の `/metrics` を次点で読む |
| `reasoning_sweep.sh` | 新規。品質とトークンの曲線、およびトークン予算を揃えた行 |
| `agent_loop.py --pytest-bin` | cab のハードコード `/workspace/venv/bin/python`（ここには存在せず、毎ターン `run_tests` が失敗する）ではなく `sys.executable` を既定に |
| `bench/tasks/` | **意図的に無変更。** 触らないこと |

## 4. 1 セッションでどこまで進むか

| | | 目安 |
|---|---|---:|
| M0 | ホスト準備・llama.cpp ビルド・取得・初回起動・疎通 | **1〜2.5 時間** |
| M1 | reasoning ノブの検証 + テンプレート確認 | 30〜45 分 |
| M2 | コンテキストスイープ（設定ごとに再起動） | 45 分〜1 時間 |
| M3 | 投機的デコード（`off` 比較で再起動 1 回） | 30〜45 分 |
| M4 | スループット | 30 分 |
| M5 | コーディング: 4 タスク × n=5 × 2 プロファイル + reasoning スイープ | **4〜6 時間** |
| M6 | OpenCode | 1 時間〜 |

**読めないのは M0**。前身リポジトリと同じ。ダウンロードは小さく（約 21 GB）、
day-0 の llama.cpp 対応を謳っているので上振れ幅は本来小さいはず。
ただし未検証であり、「対応済み」が「パッチを当てれば対応」だった前例はある。

**2 時間しか取れないなら M0 と M1 だけを目標にする。** サーバを起こし、
smoke の 4 節を緑にし、reasoning ノブが本物かを確定し、SETUP §0 に結果を
書き戻す。これで 1 セッション。重みとビルドキャッシュは残るので、
次回は M2〜M4 を続けて回せる。

**一番長いのは M5**。しかも前身リポジトリより長い。サンプリング 2 プロファイルと
4 段階の reasoning スイープで実行回数が掛け算になるため。M5 だけで
1 セッション見ておくこと。

## 5. レポートの置き場

`docs/reports/YYYY-MM-DD-<topic>.md`。日英併記、cab / deepseek-v4-flash-bench と
同じ命名。先頭に測定条件のブロック（`run_all.sh` が 0/4 で出力する）。
**書いていない数字は再現できない。**

現在は空。

**ホストを落とす前に `$BENCH_OUT` を退避すること。**

## 6. 言語

ドキュメントは日英併記。既定のファイル名が英語、`*.ja.md` が日本語。
**片方を直したら同じコミットでもう片方も直すこと。** 古い翻訳は無いより悪い。
コードと食い違っていることが黙って伝わってしまうため。
