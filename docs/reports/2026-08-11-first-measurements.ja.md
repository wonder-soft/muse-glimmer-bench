# 2026-08-11 — 初回計測

[English](2026-08-11-first-measurements.md) | **日本語**

このリポジトリが初めて出した数字。今日まで `docs/reports/` は空で、
`README.md` と `docs/SETUP.md` の記述はすべて一次資料から起こしたものであり、
動いているサーバから得たものではなかった。

## 計測条件

以下はすべて 1 台のホスト・1 セッションで計測した。

| | |
|---|---|
| GPU | NVIDIA GeForce RTX 5090、32607 MiB、driver 580.126.20、compute cap 12.0 (sm_120) |
| ホスト | Ubuntu 24.04.3、120 コア、RAM 944 GB、CUDA 12.8 |
| サーバ | `llama-server` **version 10365 (9afff1b74)**、GNU 13.3.0 でビルド、`-DGGML_CUDA=ON -DCMAKE_CUDA_ARCHITECTURES=native` |
| 重み | `muse-glimmer-30B-kquant-dynamic.gguf`（19 GB）、`ftype Q4_K - Medium`、`n_params` 27,854,794,240 |
| `SPEC_MODE` | `dflash` — `--spec-type draft-dflash --spec-draft-n-max 15`、ドラフタ `dflash-kquant.gguf`（1.6 GB）、サーバ報告値 `block_size=16, n_extract=5` |
| `CTX_TOTAL` / `N_PARALLEL` | 524288 / 4 → **1 スロットあたり 131,072 トークン**（モデル本来の全ウィンドウ） |
| `WITH_MMPROJ` | 0（ベンチのタスクは全部テキスト） |
| `SAMPLING_PROFILE` | `card` = 1.0 / 0.95 / 64 と `cab` = 0.6 / 0.95 / 20、両方を掲載 |
| `REASONING_STRENGTH` | 主要軸は `high`、スイープは `low`/`medium`/`high`/`xhigh` |
| n | pass@1 は全セル 5、エージェント軸は 18 エピソード |
| ツールチェイン | cargo 1.97.1、go 1.23.4、JDK 21.0.11、scala-cli 1.16.0、python 3.12.3、fastapi 0.141.1、httpx 0.28.1 |

`cargo`・`go`・JDK は比較先の列と完全に同一バージョン。`scala-cli` のみ
比較先の 1.15.0 に対して 1.16.0。

> **これらの数字を他の計測と比較する前に、下の reasoning strength の訂正を
> 読むこと。** 本レポートの数字はすべてその修正**後**に取得している。
> 2026-08-11 より前にこのハーネスが出した数字は、設定値に関わらず実質
> `high` 付近に固定されていた。

## 訂正: reasoning のノブが接続されていなかった

`docs/SETUP.md` §0 には、チャットテンプレート側の reasoning 制御がモデルカードの
`Reasoning strength:` システムプロンプト行より強い、という未検証の第三者情報が
あり、違いを理解する前に数字を公開するなという警告が添えられていた。
**この主張は正しく**、ハーネスは間違っている側にいた。

`chat_template.jinja` に以下がある:

```jinja
{%- macro render_reasoning() -%}
  {%- set rs = reasoning_strength if reasoning_strength is defined and reasoning_strength else 'high' -%}
  {{- 'Reasoning strength: ' + rs + '.' -}}
{%- endmacro -%}
```

テンプレートは呼び出し側が渡した内容の**後ろに**自前の行を追記し、既定値は
`high`。`bench/scripts/` の全ドライバはこの行を手で注入していたので、
実際にレンダリングされていたプロンプトは:

```
<|start|>system<|message|>Reasoning strength: low

Reasoning strength: high.
```

矛盾する 2 つの指示が並び、位置の後ろにあるテンプレート側が勝つ。
`/apply-template` に直接投げて確認済み。

実測した効果（n=5、temp 1.0、固定の文章題に対する completion トークン中央値）:

| ノブ | low | medium | high | xhigh |
|---|---:|---:|---:|---:|
| システムプロンプト行（旧挙動） | 654 | — | 1154 | 1099 |
| `chat_template_kwargs`（修正後） | 602 | 845 | 1193 | 1305 |

システムプロンプト経由でも `low` は動くが、**`high` と `xhigh` が潰れる** —
1154 対 1099 は試行間のばらつきに完全に埋もれる。そしてこの 2 つは、
モデルカードがコーディングとエージェント用途に推奨している当の 2 段階である。
テンプレート kwarg のほうは 4 段階すべてで単調。

システムメッセージを一切送らないベースラインは中央値 1268 トークンで、
テンプレート既定値の `high` と整合する。つまり `REASONING_STRENGTH=off` は
「熟考なし」ではなく「テンプレート既定＝high」を意味する。

5 本のドライバ（`run_coding_task.py`、`bench_throughput.py`、`agent_loop.py`、
`tool_call_fidelity.py`、`spec_decode_accept.py`）はすべて
`chat_template_kwargs.reasoning_strength` を送るように修正し、行の手書き注入を
やめた。

## VRAM とコンテキスト

構造面の目玉: **32GB のコンシューマカード 1 枚に、ドラフタを載せたまま
128K ウィンドウが 4 スロット分そのまま載る。**

| 1 スロット ctx | `CTX_TOTAL` | 起動 | VRAM 使用量 |
|---:|---:|:--|---:|
| 16,384 | 65,536 | ok | 22,118 MiB |
| 32,768 | 131,072 | ok | 22,966 MiB |
| 65,536 | 262,144 | ok | 24,662 MiB |
| **131,072** | **524,288** | **ok** | **28,054 MiB** |

`README.md` は重みとドラフタの後に KV 用として残るのは約 10 GiB と見積もり、
128K × 4 が載るかを未解決の問いとして置いていた。実際は接戦ですらなく、
公式例の `-c 524288 -np 4` が約 4.5 GiB を余らせて起動する。KV は README の
想定よりはるかにコンパクトで、「1 枚に実際に何が載るか」はモデルに有利な形で
決着した。

## 投機的デコード

同一プロンプトで両方向、wall-clock で計測:

| `SPEC_MODE` | decode 中央値 | decode 平均 | 受理率 |
|---|---:|---:|---:|
| `dflash`（n_max 15） | **134.1 tok/s** | 171.1 | 0.2358 |
| `off` | 71.2 tok/s | 71.1 | — |

**中央値で +88%。** 受理率が 23.6% しかない点に注意 — これは
`docs/SETUP.md` §7 が予告していたケースそのもので、1 回の forward で 16 トークン
提案するブロック拡散ドラフタは、トークン単位の受理率が低くても wall-clock では
大きく勝つ。比率だけで判断していたら逆の結論になっていた。

## スループット

`card` サンプリング、`--reasoning-strength low`、max_tokens 1024、サーバ `-np 4`。

| 並列数 | 合計 tok/s | ストリームあたり中央値 | TTFT 中央値 | TTFT 最大 | エラー |
|---:|---:|---:|---:|---:|---:|
| 1 | 94.9 | 97.8 | 0.2 s | 0.5 s | 0 |
| 2 | 141.5 | 75.4 | 0.4 s | 1.1 s | 0 |
| 4 | 171.5 | 44.7 | 0.7 s | 1.3 s | 0 |
| 8 | 180.1 | 47.0 | 10.2 s | 24.6 s | 0 |

スロット 4 に対する並列 8 は並列ではなくキューイング — 合計はほとんど伸びない
一方で TTFT が 14 倍になる。ドライバは実行時にこれを警告する。

## pass@1

各セル n=5。`build` の後に `test`、build 失敗なら test はスキップ。

### `card` プロファイル（1.0 / 0.95 / 64）、reasoning `high`

| タスク | build | test | pass@1 | 各回 |
|---|---:|---:|---:|---|
| rust-axum-rest | 4/5 | 2/5 | 40% | `PFPFB` |
| go-nethttp-rest | 5/5 | 5/5 | **100%** | `PPPPP` |
| python-fastapi-rest | 5/5 | 5/5 | **100%** | `PPPPP` |
| scala-http4s-rest | 0/5 | 0/5 | 0% | `BBBBB` |

### `cab` プロファイル（0.6 / 0.95 / 20）、reasoning `high`

| タスク | build | test | pass@1 | 各回 |
|---|---:|---:|---:|---|
| rust-axum-rest | 2/5 | 0/5 | 0% | `BBFBF` |
| go-nethttp-rest | 5/5 | 4/5 | 80% | `FPPPP` |
| python-fastapi-rest | 5/5 | 5/5 | **100%** | `PPPPP` |
| scala-http4s-rest | 0/5 | 0/5 | 0% | `BBBBB` |

`P` = test 通過、`F` = test 失敗、`B` = build 失敗。

はっきり書いておくべきことが 2 つある。

**`card` が `cab` に勝つ。** モデルを本来の動作点で動かすだけで Rust は
0% → 40%、Go は 80% → 100% になる。方向としては `README.md` の予告どおり
（`card` は Glimmer に有利）だが、Rust での差は「有利」という語感より大きい。
Qwen3.6-27B や DeepSeek-V4-Flash の列と同じ表に置くなら **`cab` の行を使い、
そう明記する**必要がある。

**このリポジトリ自身の n=1 警告が強烈に裏付けられた。** `card` の Rust は
`PFPFB` — 通過・失敗・通過・失敗・build 失敗。1 サンプルなら 0% とも 100% とも
報告できてしまう。

### Scala は本物の失敗

両プロファイルで 0/5、そしてこれはハーネスのせいではない。5 回の実行が
5 種類の異なるコンパイルエラーを出した — `Map[Long, Task]` に対する boolean の
パターンマッチ、import 不足、スコープを誤った `Ok(t)`、
`value circe is not a member of org.http4s.dsl.io`、ほか 1 件。依存は
Maven Central から正常に解決している。この quant では http4s のコードを
コンパイルが通る形で書けない、というだけである。

### Python は偽のゼロで、取り直した

最初の `card` 実行は 5 回すべて `build=fail` で 0/5 だった。原因は
`ModuleNotFoundError: No module named 'fastapi'` — ホストに未インストール
だっただけ。これは `docs/SETUP.md` §1 が説明しているトラップそのもので、
依存の欠落は自己申告せず、タスクがただ失敗し、**その言語が苦手なモデルに
見える**。`fastapi`/`httpx` を入れた後は両プロファイルで 5/5。上の表は
取り直した結果である。

`docs/SETUP.md` §1 は Python 側の要件として `python3` と `pytest` を挙げて
いるが、タスク自体のランタイム依存も挙げるべきである。

## tool calling

単発 30 ケース、`card` サンプリング、reasoning `high`。

| | |
|---|---:|
| JSON 妥当性 | **30/30** |
| スキーマ準拠（`args_detail`） | **検査した 24/24** |
| `max_tokens` による打ち切り | 0 |
| **選択精度** | **14/30（46.7%）** |
| レイテンシ中央値 | 0.92 s |

不正な JSON もスキーマ違反も 1 件も出していない。そして 16 件の失敗
（`wrong_tool` 13 件、`false_positive` 3 件）は**全件が同じ挙動 —
`list_dir` の呼び出し**だった。

これはパーサの問題ではなく、生出力を見れば意図的だとわかる。
「Save the text hello into notes.txt」に対するモデル自身の reasoning:

> Probably just write_file path="notes.txt" content="hello". … Safer to list
> dir first? … Let's list dir to see current directory.

`tool_call_fidelity.py` は**最初の**呼び出しを 1 つの正解ツールと突き合わせて
採点する。多ターンのエージェントループ用に訓練されたモデルにとって、
行動の前に状況を確認するのは妥当な挙動であり、この指標はそれを誤りとして
記録する。したがってこの 46.7% は、単発で答えるモデルの同じ数字とは比較
できず、この注釈なしに「ツール選択が弱い」と読んではいけない。その挙動が
実際にコストになるかを測るのは、次のエージェント軸のほうである。

## エージェント完遂率

前身リポジトリの結論を決めた軸。

| タスク | 完遂 | 不正ターン | ターン数 |
|---|---:|---:|---:|
| agent-fix-bug | 9/9 | 0 | 90 |
| agent-multi-bug | 9/9 | 0 | 122 |
| **合計** | **18/18** | **0** | **212** |

18 エピソード、30 ターン上限、実ファイルシステムのツール、実際の pytest 実行。
**全エピソード完遂、不正な tool call ゼロ**、1 エピソードあたり中央値 10〜13 ターン。

これは前身と完全に一致する: DeepSeek-V4-Flash も Qwen3.6-27B も 18/18・
不正 0 件だった。Muse Glimmer 30B が、コンシューマカード 1 枚でそこに並んだ。

範囲についての注記: `agent_loop.py` の `tests_pass()` は pytest しか実行しない
ので、`bench/tasks/agent-*` の 5 ディレクトリのうちこのドライバで採点できるのは
Python の 2 つだけ。Rust・Go・Scala のエージェントタスクは、モデルが何をしても
テスト失敗と報告される。18/18 は 2 タスク × 9 エピソードであって、18 個の
異なるタスクではない。

## reasoning strength スイープ

このリポジトリが追加した軸。`card` サンプリング、n=5、タスクごとの
completion トークン中央値。

| タスク | strength | pass@1 | トークン中央値 |
|---|---|---:|---:|
| rust-axum-rest | low | 0/5 | 1,786 |
| rust-axum-rest | medium | 1/5 | 2,656 |
| rust-axum-rest | high | 1/5 | 5,848 |
| rust-axum-rest | xhigh | 1/5 | 7,605 |
| go-nethttp-rest | low | 1/5 | 1,985 |
| go-nethttp-rest | medium | 4/5 | 2,651 |
| go-nethttp-rest | high | 4/5 | 5,655 |
| go-nethttp-rest | xhigh | **5/5** | 7,179 |

トークンはきれいにスケールし（`low` から `xhigh` でおよそ 4 倍）、Go では
品質がそれに追随して満点まで届く。一方 Rust では追加の熟考がほとんど何も
買っていない — `medium` 以上はすべて 1/5 のまま、トークンだけが 3 倍近くになる。
Rust を止めている要因は、長く考えることでは解けない。

### トークン予算を揃えた比較

この軸を作った目的がこれ。DeepSeek-V4-Flash は `reasoning_chars = 0` で
タスクあたり 846〜2,326 completion トークンを使った。その帯に入るのは
**`low`**（1,786 / 1,985）、すぐ上に **`medium`**（2,656 / 2,651）。

予算を揃えると Glimmer は Go 1/5〜4/5、Rust 0/5〜1/5 で、自身の `xhigh` の
見出し値をはるかに下回る。Go の 5/5 は 7,179 トークンかかっており、
DeepSeek の上限のおよそ 3.5 倍である。**Glimmer の最良行を DeepSeek の数字の
隣に置く比較は、揃っていない予算を比べている** — この軸はまさにその注釈を
消すために存在する。

## 問いに対して何が言えるか

`README.md` の問いは、エージェント特化の 30B がコンシューマカード 1 枚に
載ったとき、「192 GiB の GPU は RTX 5090 1 枚に対して決定的なものを買って
いない」という結論が変わるか、だった。

そこで最も効いた軸では、変わらない: **18/18、不正 tool call ゼロ**で、
既存 2 モデルと同じ。しかも 32GB 1 枚で、128K ウィンドウを 4 スロット分
提供しながら 134 tok/s。「安いローカル 1 台で足りる」という結論は弱まる
どころか強まった。

同時に、エージェント軸で DeepSeek を明確に**上回っても**いない — 18/18 の
上に伸びしろが無いからである。これらのモデルを分離するには、ここで
引き継いだものより難しいエージェントタスク集合が要る。

生成軸のほうがエージェント軸より結果はまだらで、Python は完璧、`card` の Go も
完璧、Rust は不安定、Scala は完全なゼロだった。

## 留保

- quant は `dynamic` 1 つのみ。`17gb` は未計測なので量子化差の行は無い。
- vLLM 列は無い。FP8 と NVFP4 は GGUF とは別の重みであり、同じ表に混ぜると
  行が何とも比較できなくなる。
- OpenCode 実運用の軸は未実施 — ハーネスは動かしたが実クライアントは触っていない。
- エージェント軸は 5 言語ではなく Python 2 タスク（上の範囲注記を参照）。
- `scala-cli` は比較先の 1.15.0 に対して 1.16.0。
- `00_preflight.sh` のビルド番号チェックが WARN を出す。`build: N` を grep して
  いるが、現行の `llama-server` は `version: N` と表示するため。実害は無いが
  正規表現が古い。

## 成果物

pod 上の `/root/results`。terminate 前に退避し、
`muse-glimmer-bench-artefacts/` に展開済み（252 MB、ビルド生成物は除外）:

```
results/agent18-*.json          エージェントのエピソードとターン単位トレース
results/toolcall-card-high.json tool call 30 件の記録と判定
results/spec-{dflash15,off}.json 投機的デコードの実行ごとカウンタ
results/throughput-card-rlow.json
results/ctx_sweep/summary.csv
results/repeat-{card,cab}-rhigh/  生成 40 件と verify ログ
results/reasoning_knob_probe.json
logs/                            サーバ・bootstrap・ドライバのログ
```
