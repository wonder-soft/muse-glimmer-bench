# results/

[English](README.md) | **日本語**

ベンチ生成物。現在は空 — まだ何も計測していない。

## 何をコミットするか

| | |
|---|---|
| `YYYY-MM-DD-<topic>-results.tgz` | **計測 1 回につき 1 アーカイブ、git-lfs で** |
| 生ログ・ビルド成果物のばら置き | **gitignore** — 展開したままコミットしない |

この方針は deepseek-v4-flash-bench から引き継いだもの。あちらでは
最初の計測の生成物を pod ごと失い、レポートの表を端末のスクロールバックから
書き起こす羽目になった時点で方針を変えている。アーカイブは安い。
公開した数字の根拠を失うのは安くない。

アーカイブの中身（1 回分）: モデルの生応答（`raw/answer.md`、
`raw/reasoning.md`）、実際にビルドした抽出済みソース、全試行の `verify.log`、
`metrics.json`、実行ログ。**ビルド成果物は除外する** — 前身リポジトリでは
Rust の `target/` だけで 1.6 GB、他すべてで 22 MB だった。

最初のアーカイブの前に git-lfs を設定する:

```bash
git lfs install
git lfs track "*.tgz"
git add .gitattributes
```

**ホストを落とす前に `$BENCH_OUT` を退避すること。**
このディレクトリの中身は後から再構成できない。

## コミットする数字に必ず添える条件

`bench/scripts/run_all.sh` が 0/4 ステップでこのブロックを出力する。
そのままコピーすること。

- llama.cpp のビルド番号（`llama-server --version`）
- `QUANT`（どの GGUF か）と `WITH_MMPROJ`
- `SPEC_MODE` と `SPEC_DRAFT_N_MAX`
- `CTX_TOTAL` / `N_PARALLEL`、**および結果の 1 スロットあたりコンテキスト**
- `SAMPLING_PROFILE` と実際の `TEMP` / `TOP_P` / `TOP_K` / `MAX_TOKENS`
- `REASONING_STRENGTH`
- 試行回数 n

最後の 2 つがこのリポジトリで増えた項目であり、DeepSeek や Qwen の表から
来た読者が**尋ねようと思いつかない** 2 つでもある。どちらかを省くと、
比較できない行が比較できるように見える。

**条件の書いていない数字は再現できない。**
