# Changelog

All notable changes to this project are documented in this file.

## 0.3.0

- Support both older Consult (1.8) and current MELPA Consult (3.10+).
  `consult-migemo--convert-regexp` now normalizes cmigemo's `\s-`
  before conversion, so the result is `\s` regardless of whether
  Consult itself rewrites syntax classes.  `consult-migemo--opted-in-p`
  falls back to `consult--customize-args` when `consult--customize-get`
  is no longer provided.
- Require Emacs 29.1 (previously 28.1), matching the minimum Emacs
  version of current MELPA Consult.  CI now tests Emacs 29.4 and 30.1.
- Make the minibuffer toggle key configurable with the new option
  `consult-migemo-toggle-key` (default `"M-m"`).  Changing it through
  Customize or `setopt` rebuilds `consult-migemo-keymap`.
  `consult-migemo--toggle-key` now prefers the current minibuffer's
  local map and ignores bindings shadowed by a different command, so
  the off indicator reflects the key that will actually run
  `consult-migemo-toggle`.
- Show the status indicator **before** the minibuffer prompt instead of
  after it, e.g. `[MIGEMO] Ripgrep (Project foo): ` for every Consult
  command and `[MIGEMO] Search: ` for prompts built with
  `consult-migemo-prompt`.  The indicator is now drawn by an empty
  overlay at the start of the minibuffer (`before-string`, the same
  technique Vertico uses for its candidate count), so the prompt text
  and `minibuffer-prompt-end` stay untouched, the indicator no longer
  drifts behind the input as you type, and it is rendered in the
  `minibuffer-prompt` face.  With Vertico, it appears right after the
  candidate count and directly before the prompt.
- Make the indicator configurable.  New options
  `consult-migemo-indicator-on` (default `[MIGEMO]`) and
  `consult-migemo-indicator-off` (default `[%s for migemo]`, a `format`
  pattern where `%s` is replaced with the key bound to
  `consult-migemo-toggle`, or `M-x consult-migemo-toggle` when it is
  unbound) accept any string, including emoji or shorter notation; an
  empty string hides the indicator.
- `consult-migemo-verify-setup` now reports both configured indicators.

## 0.2.0

- Make `consult-migemo-mode` self-configuring for Consult minibuffers.
  It now installs `consult-migemo-keymap` (`M-m`) and the status
  indicator automatically in every Consult minibuffer, including
  user-defined wrappers around Consult commands.  Per-command
  `consult-customize` calls for `:keymap` and `:prompt` are no longer
  required, and existing customizations keep working.
- Detect Consult minibuffers from Consult's buffer-local
  `minibuffer-default-add-function` at `minibuffer-setup-hook` depth
  100, after Consult has completed its own minibuffer setup.

## 0.1.0

Initial release.

- Add `consult-migemo-mode`, a global minor mode connecting migemo
  (cmigemo) to Consult.
- Add an orderless style dispatcher (`consult-migemo-dispatcher`) that
  expands input components into Emacs regexps for synchronous
  commands such as `consult-line`, `consult-line-multi`,
  `consult-outline`, and `consult-imenu`.
- Add `consult-migemo-regexp-compiler`, a drop-in replacement for
  `consult--default-regexp-compiler` that expands components
  for asynchronous commands such as `consult-ripgrep`, `consult-grep`,
  `consult-fd`, and `consult-man`.
- Normalize cmigemo's Emacs syntax class `\s-` to `\s` for PCRE and
  POSIX ERE output, so patterns like `漢\s-*字` match `漢字` with
  `rg -P`. The `emacs`/`basic` syntaxes are left untouched.
- Only expand components containing non-ASCII characters. ASCII input
  is passed through byte-for-byte, so plain searches are unaffected and
  `--smart-case` keeps working.
- Expand ASCII (romanized) input by default, matching isearch with
  `migemo-mode`, so `ichi` reaches `市` and `位置`. New options
  `consult-migemo-expand-ascii` (default `t`) and
  `consult-migemo-ascii-min-length` (default `2`, since a single roman
  letter expands to an enormous character class) control it.
- Build the highlight function from the migemo-expanded Emacs regexps,
  so kana input highlights the matched kanji.
- Add `consult-migemo-expand`, `consult-migemo-min-length`,
  `consult-migemo-expand-ascii`, `consult-migemo-ascii-min-length`,
  `consult-migemo-exclude-commands`, and
  `consult-migemo-dictionary-candidates` customization options.
- Add `consult-migemo-toggle` and `consult-migemo-keymap` (`M-m`),
  which users splice into Consult commands via `consult-customize`.
- Add `consult-migemo-prompt` and `consult-migemo-status`, so a prompt
  can show `[Migemo is on]` / `[M-m for migemo]` (with the actual
  binding).  The indicator is an overlay over a zero-width placeholder,
  so the prompt length is independent of the state and `M-m` can update
  it without corrupting `minibuffer-prompt-end`.  Commands that splice
  `consult-migemo-keymap' get the same indicator appended after their
  prompt (e.g. `Ripgrep (Project foo): [Migemo is on]`), so
  `consult-ripgrep` and `consult-fd` need no `:prompt` override and keep
  their directory context.
- Add `consult-migemo-verify-setup` for diagnostics.
- Add `consult-migemo-ripgrep`, a command-scoped wrapper that always
  uses migemo expansion.
- Cache expansions, resolve the migemo dictionary from common install
  locations, and warn once when migemo is unavailable.  Switching the
  dictionary restarts a running cmigemo process and drops the
  expansion cache, since a live cmigemo keeps answering from the
  dictionary it was started with.
