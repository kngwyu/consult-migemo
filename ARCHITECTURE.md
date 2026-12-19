# consult-migemo — アーキテクチャ

Migemo (cmigemo) を Consult に接続するパッケージの設計メモ。

## 1. 問題: consult の入力には 2 つの行き先がある

| コマンド種別 | 例 | 入力の扱い | 必要なアダプタ |
|---|---|---|---|
| 同期リスト | `consult-line`, `consult-line-multi`, `consult-outline`, `consult-imenu`, `consult-mark` | `consult--read` の候補を `completion-styles`（orderless）で Emacs 内フィルタ | orderless style dispatcher |
| 非同期 | `consult-ripgrep`, `consult-grep`, `consult-git-grep`, `consult-fd`, `consult-man`, `consult-find` | 入力がそのまま外部プロセスの引数（`rg -e PATTERN`）になる | `consult--regexp-compiler` の差し替え |

`orderless` は同期リストでしか呼ばれないので、非同期コマンドには
`consult--regexp-compiler`（consult が public な seam として明記している
`defvar`）を使う。1 個のプリミティブ（`migemo-get-pattern`）を 2 つの
アダプタが共有する構造。

```
consult-migemo--pattern (str -> Emacs regexp | nil)
        │
        ├─ consult-migemo-dispatcher        … 同期: orderless-regexp として返す
        └─ consult-migemo-regexp-compiler   … 非同期: 構文変換して外部プロセスへ
```

## 2. プリミティブとキャッシュ

- `consult-migemo--pattern`: `migemo-get-pattern` のラッパ。壊れた regexp を
  返さない（`string-match-p re ""` を `condition-case` で検証）。失敗は `nil`
  = 「リテラル扱い」。
- `consult-migemo--expand-component`: `consult-migemo-min-length` と非 ASCII
  ゲートを通った component だけを展開し、`consult-migemo--cache`
  (`equal` ハッシュ) にキャッシュする。失敗も「リテラル」としてキャッシュ。
- `consult-migemo--available-p`: `migemo` のロード + `executable-find` +
  辞書ファイルの存在を 1 回だけ確認し、結果をキャッシュ。利用不可なら
  `display-warning` を**一度だけ**出す。
- `consult-migemo--resolve-dictionary`: 設定済み `migemo-dictionary` が
  存在すればそれ、無ければ `consult-migemo-dictionary-candidates` の
  最初の存在パスを採用し `migemo-dictionary` を更新する。
  cmigemo は辞書が無くても起動して黙ってゴミを返すため、辞書の存在は
  可用性判定に含める（「一致なし」に見えるのが最悪の失敗モード）。
  さらに、辞書を差し替えたときは起動中の cmigemo プロセスを
  `migemo-kill` で落とし、`consult-migemo--cache` も捨てる。
  起動済みプロセスは起動時の辞書を保持し続けるので、これをしないと
  可用性チェックが「辞書はある」と言いながらプロセスは壊れた辞書で
  答え続ける（ガードが無意味になる）。

## 3. orderless アダプタ（同期コマンド）

`consult-migemo-dispatcher` は `consult-migemo-expand` が非 nil で、
`consult-migemo--expandable-p` が受け付けた component について
`(orderless-regexp . RE)` を返す。それ以外は `nil`（降りる）。

- migemo の出力は Emacs regexp なので、そのまま `orderless-regexp` スタイル
  として使える。構文変換は不要。
- `add-to-list ... t` で `orderless-style-dispatchers` の**末尾**に追加する。
  `orderless-affix-dispatch` などが先に処理する。
- `consult-migemo-mode` は両アダプタをグローバルに導入する。orderless が
  後からロードされるケースは `with-eval-after-load 'orderless` で拾う。
- `embark-export` 後の通常 completions バッファでも、そのバッファの
  `completion-styles` が orderless ならそのまま動く（追加コード不要）。

## 4. compiler アダプタ（非同期コマンド）

`consult-migemo-regexp-compiler (input type ignore-case)`:

1. `consult--split-escaped` で component に分割。
2. `consult-migemo-expand` が非 nil かつ `this-command` が
   `consult-migemo-exclude-commands` に無いとき、非 ASCII component を
   `consult-migemo--expand-component` で展開。
3. 各 component を `consult-migemo--convert-regexp` で `type` の構文に変換。
4. highlighter は**変換前の Emacs regexp**（展開後）から
   `consult--highlight-regexps` で作る。これにより「かんじ」と打って
   「漢字」がヒットしたとき、**漢字側がハイライト**される。

### 4.1 `\s-` → `\s` の正規化（重要）

cmigemo の `--emacs` 出力は、文字間の空白を Emacs の syntax class
`\s-` で表す:

```
$ printf '漢字\n' | cmigemo -q --emacs -d /usr/share/cmigemo/utf-8/migemo-dict
漢\s-*字
```

`consult--convert-regexp` は `\(?:` `\|` `\_<` などは変換する。
`\s-`（syntax class）の扱いは Consult のバージョンで異なり、古い Consult は
そのまま通し、新しい Consult は `[ \n\t\r]` に変換する。古い側では
`\s-*` = 「空白 + 0 個以上のハイフン」なので `漢 字` には当たるが
`漢字` には当たらない。そこで `consult--convert-regexp` に渡す **前** に
`\s-` → `\s` へ正規化する（`漢\s-*字` → `漢\s*字`。検証済み: `rg -P` で
`漢字`, `漢 字`, `漢　字` に一致）。前処理にすることで、どちらの Consult でも
同じ `\s` 出力になる（古い実装はそのまま通し、新しい実装も後続が `*` なので
syntax class として解釈しない）。

この正規化は **`pcre` と `extended` のみ**に適用する。`emacs` 構文では
`\s-` は正しい構文（`\s` 単独は不正）なので、触ると
`consult-line-multi` が壊れる。この型ゲートは load-bearing。

## 5. 展開ゲート（`consult-migemo--expandable-p`）

cmigemo は ASCII も展開する:

```
$ cmigemo -q --emacs -w ichi
\([1一壱壹市弌櫟肆苺莓著１Ｉ]\|i\s-*c\s-*h\s-*i\|い\s-*ち\|...
```

migemo の本来の用途はローマ字 → かな/漢字 なので、これを展開**する**のが
正しい（isearch + `migemo-mode` と同じ挙動）。`ichi` で「市」「位置」に
ヒットする。ゲートは 2 段:

| component | 条件 |
|---|---|
| 非 ASCII | 長さ >= `consult-migemo-min-length`（デフォルト 1） |
| ASCII | `consult-migemo-expand-ascii` が非 nil（デフォルト t）かつ 長さ >= `consult-migemo-ascii-min-length`（デフォルト 2） |

1 文字のローマ字は巨大な文字クラスになる（`a` だけで数百字）ので、
ASCII 側だけ下限を 2 にしている。`consult-migemo-expand-ascii` を nil に
すると ASCII は `consult--default-regexp-compiler` と同一の出力になり、
テスト `consult-migemo-test-compiler-ascii-identical` がそれを固定する。

ゲート判定はキャッシュ参照より**前**に行う。したがって
`consult-migemo-expand-ascii` を切り替えると即座に反映される
（キャッシュには展開結果のみが入る）。

## 6. 状態とインターフェース

- `consult-migemo-expand` (デフォルト `t`): **グローバルで sticky** な
  マスタースイッチ。`consult-migemo-toggle` が反転する。
  compiler はタイマー文脈（minibuffer ではない）で走るため、compiler は
  グローバル値だけを読む（buffer-local を作らない）。
- `consult-migemo-min-length` (デフォルト 1) と
  `consult-migemo-ascii-min-length` (デフォルト 2) が長さの下限。
  `migemo-isearch-min-length` は isearch 用の概念なので使わない。
- `consult-migemo-expand-ascii` (デフォルト `t`): ASCII（ローマ字）展開の
  可否。
- `consult-migemo-exclude-commands`: `this-command` で判定する
  **非同期専用**の除外リスト（`consult-customize` と同じ制約）。
- toggle の反映:
  - 同期: `vertico--exhibit` で即再フィルタ。
  - 非同期: 既に走った `rg` の結果は変わらないので、次の入力変化で反映。
    フィードバックは `minibuffer-message`。静的なプロンプト文字列に状態を
    埋め込まない（デフォルト on にした瞬間に嘘になる）。
- `consult-migemo-keymap` は `consult-migemo-toggle-key`（デフォルト
  `M-m`）を `consult-migemo-toggle` に束縛する **変数**。オプションを
  Customize / `setopt` で変更すると setter (`consult-migemo--set-toggle-key`)
  がキーマップを作り直す。`consult-migemo-mode` が Consult minibuffer の
  ローカルマップに自動で合成するため、ユーザー側でコマンドごとに
  `consult-customize :keymap` する必要はない。既存のローカルマップ
  （ユーザー束縛や Consult の narrowing/preview マップ）を優先する composed
  keymap にするので、ユーザー束縛を上書きしない。
  `consult-migemo-keymap` を直接 splice する使い方も残る。
- `consult-migemo-mode` (`:global t`): 両アダプタの導入/撤去。
  compiler は導入前の `consult--regexp-compiler` を保存し、撤去時に
  自分が入っている場合のみ復元する。Consult のプロンプト表示とキーマップも
  minibuffer-setup フックで自動導入する（6.5）。

## 6.5 プロンプト表示（`consult-migemo-prompt`）

```
[MIGEMO] Search:              ; 有効時
[M-m for migemo] Search:       ; 無効時（実際の束縛から生成）
```

インジケータの文字列は 2 つのオプションでカスタマイズできる:

- `consult-migemo-indicator-on`（デフォルト `[MIGEMO]`）: 有効時。絵文字（`"🔍"`）
  など任意の文字列。空文字列なら表示しない。
- `consult-migemo-toggle-key`（デフォルト `M-m`）: トグルキー。`kbd` が
  受け付ける文字列。変更すると `consult-migemo-keymap` が作り直される。
- `consult-migemo-indicator-off`（デフォルト `[%s for migemo]`）: 無効時。
  `format` パターンで、`%s` に `consult-migemo-toggle` の実際の束縛が入る。
  束縛がどこにも無いときは `%s` に `M-x consult-migemo-toggle` が入る
  （キーを約束しない、という従来の原則を保つ）。

`consult-customize` の値は**フォームとして保存され、コマンド起動ごとに
`eval` し直される**（古い Consult は `consult--customize-get`、Consult 3.10
以降は `consult--customize-args`。`consult-migemo--customize-get` が両方を
吸収する）。したがって `:prompt` に
関数呼び出しを書けば静的な文字列ではなく動的な値になる:

```elisp
(consult-customize consult-line :prompt (consult-migemo-prompt "Search: "))
```

### プロンプトの**長さ**を状態に依存させてはいけない

Emacs は minibuffer をセットアップした時点のプロンプト幅を記録し、
`minibuffer-prompt-end` はその位置を返し続ける。したがって状態に応じて
プロンプト文字列を伸縮させると `minibuffer-prompt-end` がずれ、その位置
（＝ read-only なプロンプトの内側）への挿入が `text-read-only` で落ちる。
実際 `M-m` でプロンプトを書き換えた直後に
`Error in post-command-hook (vertico--exhibit): (text-read-only)` が出た。

そのため `consult-migemo-prompt` は状態を**テキストに書かない**:

- プロンプトにはゼロ幅のプレースホルダ `consult-migemo--status-marker`
  (`\u200b`) を 1 文字だけ埋め込む。状態が変わっても長さは一定。
  プロンプトは `(concat マーカー " " 本体 ": ")` となり、マーカーは先頭に置かれる
  （表示は `[MIGEMO] Search: `）。
- `minibuffer-setup-hook`（深さ 100）で `consult-migemo--setup-prompt` が
  マーカーを探し、その 1 文字を覆う overlay を作って `display` に
  状態文字列を表示する。overlay が無ければゼロ幅なので無害。深さ 100 は
  Consult 自身の minibuffer セットアップより後であるための値。
- `consult-migemo-toggle` は overlay の `display` を差し替えるだけ。
  バッファテキストには一切触れない（read-only も
  `minibuffer-prompt-end` も無傷）。
- キー表記は `consult-migemo--toggle-key` が調べる。minibuffer では
  現在のローカルマップを最優先で `where-is-internal` に掛けるため、
  ユーザーが `consult-customize :keymap` 等で付けた束縛が反映される。
  ローカルマップに無ければ `consult-migemo-keymap` → `vertico-map` →
  `minibuffer-local-map` → global map の順に探すが、ローカルマップが
  同じキーを別コマンドに束縛して上書きしている場合は採用しない
  （`%s` に効かないキーを表示しない）。どこにも実効的な束縛が無ければ
  `%s` に `M-x consult-migemo-toggle` を代入する（キーを約束しない）。
### 自動モード（全 Consult minibuffer、ユーザー設定不要）

`consult-ripgrep` のプロンプトは consult 自身が
`consult--directory-prompt` で組み立てる（`Ripgrep (Project foo): `）
ので、`:prompt` を差し替えるとディレクトリ文脈が消える。また
`consult-migemo-mode` はユーザー定義のラッパーコマンド（`consult-line` や
`consult--grep` を呼ぶだけの関数）も含めて表示・キーを提供すべきで、
コマンドを列挙する `consult-customize` をユーザーに書かせるのは筋が悪い。
そこで `consult-migemo--setup-prompt` は次の順で判定する:

1. プロンプトにマーカーがあれば、その 1 文字を overlay で置換（inline）。
   マーカーはプロンプト先頭にあるので、表示は `[MIGEMO] Search: `。
2. 無ければ、現在の minibuffer が Consult のものか
   （`consult-migemo--consult-minibuffer-p`）を見る。`consult--read` と
   `consult--prompt` はセットアップ時に
   `minibuffer-default-add-function` を buffer-local にするので、深さ 100 の
   フックからはこのローカル束縛の有無で判定できる。Consult なら
   `(point-min)` に**空の overlay** を作り `before-string` でインジケータを
   前置する。`[MIGEMO] Ripgrep (Project foo): `
   Vertico の候補数表示（`vertico--count-ov`）と同じ手法（point-min の
   zero-width overlay + `before-string` + `priority`）。バッファは一切
   変更しないので `minibuffer-prompt-end` も不変。実装上の要点:
   - 同一位置の before-string は **priority 昇順**で表示される（Emacs の
     表示エンジンの仕様）。priority 1000 なら Vertico の候補数
     （priority 1、`1/42   `）の直後かつプロンプトの直前に出る:
     `1/42   [MIGEMO] Ripgrep: `。候補数の固定幅フィールドは崩れない。
   - overlay 文字列は下のバッファテキストの face を継承する。point-min の
     下はプロンプトなので `minibuffer-prompt` face で表示され、face の指定は
     不要。
   - minibuffer の point-min には以降テキストが挿入されない（プロンプトは
     read-only、入力は `minibuffer-prompt-end` 以降）ので、overlay は
     ずれない。0.2.x の後置 overlay は `(end end ... t t)` だったため、
     入力が挿入されると表示位置が入力の後ろへ流れていた。
3. Consult でなくても、互換用に `:keymap` に `consult-migemo-keymap` を
   設定していれば（`consult-migemo--opted-in-p`）同じ前置表示を行う。
4. どちらでもなければ何もしない。

インジケータを表示するときは `consult-migemo-keymap` を現在のローカルマップの
後ろに composed keymap として合成する（`consult-migemo--install-keymap`）。
既存のローカルマップが優先されるのでユーザー束縛は壊さない。これにより
`consult-ripgrep` / `consult-fd` や自作ラッパーは**設定なしで**状態表示と
トグルキー（デフォルト `M-m`）を得て、ディレクトリ文脈も保たれる。
`consult-migemo-prompt` を使った
コマンドはマーカー覆盖の inline 表示になり、見た目は自動表示と同じ
（`[MIGEMO] Search: `）になる。

## 7. カバレッジと非対応

- `consult-line-multi` は `consult--regexp-compiler` を type `emacs` で
  呼ぶ（consult.el:3358）。グローバルな compiler 差し替えで migemo が効く。
  型ゲートにより `\s-` は温存され、有効な Emacs regexp のまま。
- `consult-find` は **非対応**。type は `emacs`/`basic` で、GNU find には
  Emacs syntax class も非キャプチャグループも無い。`basic` は
  `consult--convert-regexp` が素通しするため、migemo pattern は壊れる。
  特別扱いせず、非対応として文書化する。
- `consult-grep`（`extended`）は動作するが、migemo の巨大な alternation と
  `consult--join-regexps` の permutation 結合（3 語で打ち切り）により
  複数語で破綻しやすい。`rg`（`pcre`）を推奨。
- `-F`/`--fixed-strings` 指定時は builder が compiler を通らないので
  migemo は適用されない（正しい挙動）。

### 7.1 効かないように見える落とし穴

- **`consult-async-min-input`（デフォルト 3）**: 非同期コマンドは入力が
  3 文字未満だと builder を呼ばない（`consult--async-split` が `""` を渡す）。
  「漢字」「日本」のような 2 文字の日本語はこれで**一切検索されない**。
  `consult-line` など同期系にはこの下限が無いので「consult-line では効くのに
  consult-ripgrep では効かない」という非対称に見える。2 文字で使いたければ
  `(setq consult-async-min-input 2)`。
- **`consult-migemo-expand` は sticky**: `M-m`（`consult-migemo-toggle`）は
  セッション全体の設定を反転する。以前の設定では `M-m` が「有効化」だった
  ため、癖で押すと**無効化**される。`consult-migemo-verify-setup` の
  `expand (sticky)` 行で確認できる。
- **ASCII 入力の展開**は `consult-migemo-expand-ascii`（デフォルト t）で
  制御する。以前は非 ASCII ゲートで ASCII を常に素通ししていたため、
  `ichi` が「市」「位置」にヒットせず isearch と挙動が食い違っていた。
  1 文字のローマ字は巨大な文字クラス（`a` だけで数百字）に膨れるので、
  `consult-migemo-ascii-min-length`（デフォルト 2）で下限を切る。

## 8. 任意のコマンドスコープ

`consult-migemo-ripgrep` は `consult--ripgrep-make-builder` を包み、
**返される builder の内側**で `consult--regexp-compiler` を `let` 束縛する。
builder の closure は入力変化ごとに後から非同期に呼ばれるため、
`consult--grep` 呼び出しの周りで束縛しても効かない。

## 9. テスト

`test/consult-migemo-tests.el`（ERT）:

- ユニット（外部プロセス不要）: ASCII 素通し、最小長ゲート、失敗の
  キャッシュ、dispatcher の nil / `orderless-regexp`、ASCII 入力の
  byte-identical、highlighter が展開後 regexp 由来であること、
  `\s-` 正規化の型ゲート、辞書解決、可用性チェックと警告 1 回。
  インジケータは、既定文字列、`%s` への束縛の代入（束縛無しなら `M-x`）、
  絵文字・空文字列・`%%` のカスタマイズ、マーカーがプロンプト先頭に置かれる
  こと、prefix overlay が point-min に空で作られ before-string で表示され
  トグルで文字列だけが書き換わり point-min に固定されることを検証する。
- 統合（実 cmigemo + `rg`、`skip-unless` でゲート）: 可用性、
  `consult-migemo--pattern`、`pcre` pipeline（`漢字`/`かんじ`/`カンジ`
  一致、`kanji`/`日本` 不一致）、複数語 lookahead。

実行:

```
emacs -Q --batch -L . \
  -L ~/.emacs.d/straight/build/consult \
  -L ~/.emacs.d/straight/build/compat \
  -L ~/.emacs.d/straight/build/orderless \
  -L ~/.emacs.d/straight/build/migemo \
  -l test/consult-migemo-tests.el -f ert-run-tests-batch-and-exit
```

CI（`.github/workflows/ci.yml`）では Ubuntu 上で `cmigemo` と `ripgrep` を
インストールし、Emacs 29.4 / 30.1 のマトリクスで、MELPA と ELPA から
`consult`・`migemo`・`orderless` を入れて byte-compile と上記テストを実行する。

## 10. 手動チェックリスト

- [ ] `consult-ripgrep` で `かんじ` → 漢字の行がヒットする。
- [ ] `consult-line` で `かんじ` → 漢字の行がヒットする。
- [ ] `consult-line-multi` で `かんじ` → 複数バッファの漢字がヒットする。
- [ ] `M-m`（自動導入されたキーマップ）で toggle → 同期は即再フィルタ、
      非同期は次のキー入力で再検索。
- [ ] `consult-find` は非対応（migemo 無効のまま）。
- [ ] `embark-export` 後も dispatcher が効く。
- [ ] `consult-migemo-verify-setup` が実行ファイル・辞書・seam を報告する。
- [ ] `consult-ripgrep` でプロンプトが `[MIGEMO] Ripgrep (Project foo): `
      と表示され（Vertico 併用時は候補数 `1/42   ` の直後）、minibuffer 内で
      `M-m` を押すと `[M-m for migemo]` に**その場で**変わり、
      `text-read-only` が出ないこと。
- [ ] `(setq consult-migemo-indicator-on "🔍")` などのカスタマイズが
      反映されること（`consult-migemo-verify-setup` の indicator 行でも確認可）。
