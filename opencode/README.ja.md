# OpenCode から local Muse Glimmer に繋ぐ

[English](README.md) | **日本語**

`agent_loop.py` が測るのは自分で書いたループ。ここで測るのは実クライアントが
駆動するループ。壊れ方が違うので、**両者が食い違ったらその食い違い自体が結果**
になる。「モデルができない」のか「クライアント側の足回りがこのモデルに
合っていない」のかを切り分けられる。

## 設定

```bash
cp opencode.json.example opencode.json     # gitignore 済み
export LLAMA_API_KEY=dummy                 # llama-server は無視するが SDK が要求する
opencode
```

その後 `/models` で `glimmer-local/muse-glimmer-30B` を選ぶ。

`limit.context` には **1 スロットあたり**の値、つまり `CTX_TOTAL / N_PARALLEL`
を書くこと。`CTX_TOTAL` ではない。`bench/scripts/ctx_vram_sweep.sh` にある通り
llama.cpp は `-c` を `-np` スロットで分け合うので、合計値を書くと
OpenCode は**サーバが黙って左から切り捨てる**長さのリクエストを送り続ける。

## reasoning strength

専用のフィールドは無い。effort はシステムプロンプトの 1 行
（`Reasoning strength: low|medium|high|xhigh`）なので、OpenCode では
`AGENTS.md` か実行するエージェントの instructions に書く。
**どの値で回したかを必ず記録すること。** `low` のセッションと `high` の
ベンチは比較できないし、後からトランスクリプトを見ても判別できない。

## 何を測るか

`bench/scripts/agent_loop.py` と**同じタスク**
（`bench/tasks/agent-fix-bug`、`bench/tasks/agent-multi-bug`）で回す。
そうしないと直接比較にならない。

| | |
|---|---|
| 完遂 | タスク自身の `verify.sh` で判定する。モデルの「できました」で判定しない |
| ターン数 | 同一タスクの `agent_loop.py` と比較 |
| 不正な tool call | OpenCode は一部を黙ってリトライする。UI ではなくサーバログを見る |
| 体感レイテンシ | ターンごとの最初の可視トークンまでの時間 |
| コンテキスト増加 | 131,072 トークン（1 スロット）に対してどこまで伸びるか |

## 記録

画面録画は測定値にはならないが、数字と並べて持っておく価値はある
（deepseek-v4-flash-bench は `assets/` に置いている）。撮ったら `assets/` に
入れて git-lfs でコミットする。**ホスト固有の情報を画面に入れないこと** —
エンドポイント URL・トークン・内部ホスト名。
