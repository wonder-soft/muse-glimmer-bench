# muse-glimmer-bench

[English](README.md) | **日本語**

**Meta の Muse Glimmer 30B を OpenCode のバックエンドとして実用できるか**を
自前の GPU 上で判定し、あわせて
[deepseek-v4-flash-bench](https://github.com/wonder-soft/deepseek-v4-flash-bench)
が出した結論が変わるかを確かめるためのベンチマーク。

タスクと評価軸は deepseek-v4-flash-bench 経由で
[letusfly85/coding-agent-bench](https://github.com/letusfly85/coding-agent-bench)（cab）
から**無改変で**持ち込んでいる。`bench/tasks/` は両者とバイト単位で同一なので、
既存の Qwen3.6-27B・Qwen3-Coder-Next 80B・DeepSeek-V4-Flash の数字と
そのまま並べられる。

> **現状: 初回計測済み**（2026-08-11、RTX 5090 32GB、llama.cpp b10365）—
> [`docs/reports/2026-08-11-first-measurements.ja.md`](docs/reports/2026-08-11-first-measurements.ja.md)。
> 要点: **エージェント 18/18、不正 tool call 0 件**、32GB 1 枚で 128K を
> 4 スロット提供、DFlash は +88%。この計測で reasoning strength のノブが
> 接続されていなかったことも判明した — 2026-08-11 より前にこのハーネスが
> 出した数字は、設定値に関わらず `high` 付近に固定されていた。
> [`docs/SETUP.ja.md`](docs/SETUP.ja.md) §0 を参照。
>
> 未計測: vLLM 列、`17gb` quant、OpenCode 実運用軸。

## 問い

deepseek-v4-flash-bench は「192 GiB の GPU は RTX 5090 1 枚の 27B に対して
何かを買っているのか」を問い、**決定的には買っていない**と答えた。
DeepSeek-V4-Flash（284B MoE）は Rust と「自分のコンパイルエラーを直す能力」で
勝ち、Python でわずかに負け、**エージェントループでは統計的に区別がつかなかった**
（両者 18/18 完遂、不正な tool call 0 件）。10 倍のハードウェア費用は、
エージェント運用で一番効く軸には現れなかった。

この結果には明らかな続きがある。Qwen3.6-27B は「たまたまコードも書ける汎用
モデル」だが、Muse Glimmer は**エージェント用途に作られた** 30B で、しかも
同じ「コンシューマ GPU 1 枚」の枠に収まる。つまり:

**小さいモデル側がエージェント特化になったとき、あの比較は実質的に変わるのか。**

Glimmer も 18/18 なら「安いローカル 1 台で足りる」という結論はかなり固まる。
エージェント軸で DeepSeek を上回るなら、それはより面白い別の話になる。
どちらに転んでも GPU 時間を使う価値がある。

## 対象

| | |
|---|---|
| モデル | `meta-models/Muse-Glimmer-30B` — 29.6B dense（デコーダ 28B + ViT-G/14 知覚エンコーダ 約 1.8B）、52 層、128K ctx、Apache 2.0 |
| 使う重み | `meta-models/Muse-Glimmer-30B-GGUF` — `muse-glimmer-30B-kquant-dynamic.gguf`（19.7 GB）または `-17gb.gguf`（16.8 GB） |
| ドラフタ | `dflash-kquant.gguf`（1.6 GB）— DFlash ブロック拡散、16 トークン単位 |
| 機材 | コンシューマ GPU 1 枚。**RTX 5090 32GB** が目標（比較先の Qwen3.6-27B がこの機材だから） |
| サーバ | llama.cpp `llama-server`、ビルド **b10353 以降** |
| クライアント | OpenCode（OpenAI 互換プロバイダとして接続） |

## なぜ vLLM ではなく llama.cpp か

deepseek-v4-flash-bench は vLLM のリポジトリだが、こちらは意図的に違う。

一番比較したい列 — cab の Qwen3.6-27B / RTX 5090 — は **llama.cpp + Q4_K_M
GGUF** で測られている。Glimmer を vLLM で出すと**モデルと推論スタックを同時に
変える**ことになり、レイテンシやスループットの差が何に由来するのか分けられない。
だから主経路は `serving/02_serve_llamacpp.sh`。

`serving/02b_serve_vllm.sh` は**別の第 2 列**として置いてある。理由は 2 つ。
DeepSeek-V4-Flash とスタックを揃えた唯一の比較になること、そして tool call /
reasoning のパーサ（`muse_glimmer`）が vLLM 側にしか無いので、
**モデルの生の出力形式を確認できるのがここだけ**であること。
2 つの経路の行を 1 つの表に混ぜないこと。

## 1 枚に何が載るか

モデルカードの VRAM 表より:

| ビルド | テキストのみ | + vision | + vision + ドラフタ |
|---|---:|---:|---:|
| `kquant-17gb` | 約 17 GiB | 約 19 GiB | 約 20 GiB |
| `kquant-dynamic` | 約 20 GiB | 約 22 GiB | 約 23 GiB |

ベンチのタスクは全部テキストなので `WITH_MMPROJ=0` が既定で、知覚エンコーダは
読み込まない。その分の VRAM は KV に回したほうがいい。32 GB のカードなら
`dynamic` + ドラフタで KV とアクティベーションに残るのは約 10 GiB。
それが実際に何トークンになるかを出すのが `bench/scripts/ctx_vram_sweep.sh`。

ディスク: 約 60 GiB（両方の quant・ドラフタ・エンコーダ・ベンチ生成物）。

## 構成

```
serving/
  llama_env.example.sh   全スクリプトが source する設定。コピーして llama_env.sh に
  00_preflight.sh        VRAM・llama.cpp ビルド・ディスク・ツールチェイン。落とす前に
  01_download_model.sh   GGUF とドラフタを MODEL_DIR へ
  02_serve_llamacpp.sh   主経路: llama-server + DFlash
  02b_serve_vllm.sh      副経路: vLLM + muse_glimmer パーサ
  03_smoke.sh            /v1/models・生成・reasoning ノブ・tool call の疎通
bench/
  scripts/
    ctx_vram_sweep.sh      [書き直し] 実際に載る 1 スロットあたりコンテキスト
    bench_throughput.py    [新規] stdlib のみの並列スイープ。両サーバで動く
    spec_decode_accept.py  [書き直し] DFlash の受理率と decode tok/s
    reasoning_sweep.sh     [新規] 4 段階での品質とトークンのトレードオフ
    run_coding_task.py     生成タスクを投げて生成物をファイル化（cab から）
    run_repeat.sh          N 回繰り返して pass@1（cab から）
    run_repair.sh          ビルドエラーを返して再生成（cab から）
    run_prompt_variants.sh プロンプト変種比較（cab から）
    tool_call_fidelity.py  単発 tool call の JSON/スキーマ/選択精度（cab から）
    agent_loop.py          実サンドボックス上の多ターンループ（cab から）
  tasks/                   cab とバイト単位で同一。既存の測定値と比較可能
opencode/
  opencode.json.example  OpenCode をローカルサーバに向ける設定
docs/
  SETUP.md               ホスト準備から OpenCode 接続まで
  RESUMING.md            別セッションへの引き継ぎ
  reports/               計測レポート（空）
results/                 生成物・生ログ（要約のみコミット）
```

ドキュメントはすべて日英併記。既定のファイル名が英語、`*.ja.md` が日本語。
**片方を直したら同じコミットでもう片方も直す。** 古い翻訳は無いより悪い。
コードと食い違っていることが黙って伝わってしまうため。

## 評価軸

cab の 6 軸 + deepseek-v4-flash-bench から引き継ぐ 2 軸 + 新規 1 軸。

| 軸 | 何を見るか | 出どころ |
|---|---|---|
| スループット | 単発 tok/s と並列時の合計 tok/s、TTFT | cab |
| VRAM / コンテキスト | 重みとドラフタの隣に何トークン載るか（1 スロットあたり） | cab（llama.cpp 向けに書き直し） |
| 一発正答率 | 生成コードが無修正で build / test を通るか | cab |
| 指示追従 | 出力フォーマット（ファイル分割）を守れるか | cab |
| tool calling | tool call の JSON 妥当性・スキーマ準拠・選択精度 | cab |
| エージェント完遂率 | 実ファイルを操作する多ターンループを完遂できるか | cab |
| 投機的デコード受理率 | DFlash が本当に受理しているか | deepseek-v4-flash-bench |
| OpenCode 実運用 | 実際の OpenCode セッションでタスクが終わるか | deepseek-v4-flash-bench |
| **reasoning strength** | **low/medium/high/xhigh での品質とトークンのトレードオフ** | **新規** |

## 計測の作法

cab と deepseek-v4-flash-bench から引き継ぐ 4 つ。どれも実際に間違えた経験に基づく。

**pass@1 を 1 試行で測らない。** cab の初回計測では n=1 の結果が n=5 と正反対に
なった（Rust: n=1 pass → n=5 で 0/5、Go: n=1 fail → n=5 で 5/5）。量子化間の差より
試行間の分散のほうが大きい。`run_repeat.sh` を使う。

**サンプリング設定を揃える。** 揃えずに比較すると、モデルの差ではなく
サンプリングの差を測ることになる。

**出力がおかしいとき、まずハーネスを疑う。** 過去に「Q2 量子化で壊れた」と
見えた事象の真因が、モデルの出力形式を読めないパーサだったことがある。
`03_smoke.sh` で生の API を叩いて、モデルが正常なことを確かめてから
ハーネスの結果を解釈する。

**投機的デコードは静かに死ぬ。** ドラフタが壊れても**出力は正しいまま速度だけ
失う**ので、測らないと気づけない。`spec_decode_accept.py` を `SPEC_MODE=dflash`
と `SPEC_MODE=off` の両方で回して差を見ること。

このリポジトリで足す 3 つ。すべてこのモデル固有。

**`temperature: 0` を絶対に送らない。** vLLM のレシピは、このモデルで
greedy デコードはサポートされないこと、temperature 0 の同一リクエストが
異なる長さ（70〜86 トークン）で返ったことを明記している。cab の
`tool_call_fidelity.py` と `spec_decode_accept.py` はどちらも temperature 0 を
使っていたので変更した。3 つのドライバはいずれも `--temperature 0` を
**拒否する**ようにしてある。

**サンプリングプロファイルは両方出すか、どちらも出さないか。** モデルカードは
temp 1.0 / top_p 0.95 / top_k 64。cab と deepseek-v4-flash-bench は
0.6 / 0.95 / 20。前者は Glimmer を本来の動作点で動かした値、後者だけが既存の
列と同じ表に置ける値。`SAMPLING_PROFILE=card|cab` で切り替わり、出力
ディレクトリ名にも入る。**2 つのプロファイルは逆方向に有利に働く**ので、
片方だけを出すのは方向の決まった誤りになる。

**すべての数字に reasoning strength を併記する。** Muse Glimmer に thinking の
on/off は無く、effort はシステムプロンプトの
`Reasoning strength: low|medium|high|xhigh` の 1 行で決まる。
deepseek-v4-flash-bench の M4 比較には永久に注釈が付いている — DeepSeek は
reasoning トークン 0 で、比較相手の Qwen は出力の約 8 割が thinking だったから。
ここではその注釈を回避できる。`reasoning_sweep.sh` がそのための道具で、
品質とトークンの曲線を出し、DeepSeek の 846〜2,326 完了トークンの帯に入る
strength を特定して**トークン予算を揃えた行**を作る。

## 参照

- [meta-models/Muse-Glimmer-30B](https://huggingface.co/meta-models/Muse-Glimmer-30B)
- [meta-models/Muse-Glimmer-30B-GGUF](https://huggingface.co/meta-models/Muse-Glimmer-30B-GGUF)
- [vLLM Recipes — Muse-Glimmer-30B](https://recipes.vllm.ai/meta-models/Muse-Glimmer-30B)
- [Introducing Muse Glimmer — Meta AI Research](https://research.meta.ai/blog/introducing-muse-glimmer-open-agentic-model)
- [Meta is back with Muse Glimmer — Hugging Face blog](https://huggingface.co/blog/muse-glimmer)
- [wonder-soft/deepseek-v4-flash-bench](https://github.com/wonder-soft/deepseek-v4-flash-bench) — 比較先であり、このハーネスの出どころ
- [letusfly85/coding-agent-bench](https://github.com/letusfly85/coding-agent-bench) — タスクと評価軸の出どころ

## License

Apache-2.0。`LICENSE` を参照。
