;;; consult-migemo.el --- Migemo integration for Consult -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Yuji Kanagawa

;; Author: Yuji Kanagawa <yuji.kngw.80s.revive@gmail.com>
;; Version: 0.3.0
;; Package-Requires: ((emacs "29.1") (consult "1.8") (migemo "1.9"))
;; Keywords: matching, convenience, i18n

;; This file is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This file is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; Connect migemo (cmigemo) to Consult.
;;
;; Consult has two kinds of input handling, and this package provides
;; one adapter for each of them:
;;
;;   - Synchronous commands (`consult-line', `consult-outline',
;;     `consult-imenu', ...) filter an in-Emacs candidate list through
;;     `completion-styles'.  A style dispatcher for `orderless'
;;     (`consult-migemo-dispatcher') expands components into Emacs
;;     regular expressions.
;;
;;   - Asynchronous commands (`consult-ripgrep', `consult-grep',
;;     `consult-fd', ...) pass the input to an external process.
;;     A replacement for `consult--regexp-compiler'
;;     (`consult-migemo-regexp-compiler') expands and converts the input
;;     to the regexp syntax the process understands.
;;
;; Enabling `consult-migemo-mode' installs both adapters globally.
;;
;; ASCII (romanized) components are expanded as well, because that is
;; what migemo is for: "ichi" reaches "市" and "位置", just like isearch
;; with `migemo-mode'.  Set `consult-migemo-expand-ascii' to nil to
;; search ASCII literally; `consult-migemo-ascii-min-length' keeps
;; one-character searches out, since those expand to an enormous
;; character class.
;;
;; Usage:
;;
;;   (require 'consult-migemo)
;;   (consult-migemo-mode 1)
;;
;; In Consult minibuffers the mode automatically provides a key (by
;; default `M-m', see `consult-migemo-toggle-key') for
;; `consult-migemo-toggle' and shows the migemo state before the
;; prompt, e.g. "[MIGEMO] Ripgrep (Project foo): ".  This covers every
;; Consult command, including user-defined wrappers that call
;; `consult--read' underneath, so no per-command `consult-customize'
;; calls are required.  `consult-migemo-keymap' is still available for
;; manual splicing or overriding; bindings in the command's own local
;; map take precedence over it.
;;
;; The indicator text is configurable through
;; `consult-migemo-indicator-on' (default "[MIGEMO]") and
;; `consult-migemo-indicator-off' (default "[%s for migemo]", where %s
;; is the actual toggle key).  Any string works, including an emoji;
;; an empty string hides the indicator.
;;
;; Prompts can embed the indicator explicitly via `consult-migemo-prompt':
;;
;;   (consult-customize consult-line
;;                      :prompt (consult-migemo-prompt "Search: "))
;;
;; which renders "[MIGEMO] Search: " or "[M-m for migemo] Search: "
;; (with the actual binding).

;;; Code:

(require 'cl-lib)
(require 'consult)
(require 'seq)
(require 'subr-x)

(declare-function migemo-get-pattern "migemo" (word))
(declare-function migemo-kill "migemo" ())
(defun consult-migemo--consult-version ()
  "Return the version string of the loaded Consult, or \"unknown\".

The header is parsed directly: the byte-compiled file carries no
library headers, and `lm-version' depends on user settings that are
not guaranteed to be sane at diagnostic time."
  (let ((lib (locate-library "consult")))
    (if (not lib)
        "unknown"
      (let ((src (concat (file-name-sans-extension lib) ".el")))
        (or (with-temp-buffer
              (when (file-readable-p src)
                (insert-file-contents src)
                (goto-char (point-min))
                (when (re-search-forward "^;; Version:[ \t]*\\([^ \t\n]+\\)" nil t)
                  (match-string 1))))
            "unknown")))))
(defvar migemo-command)
(defvar migemo-dictionary)
(defvar migemo-process)

(defgroup consult-migemo nil
  "Migemo integration for Consult."
  :group 'consult
  :prefix "consult-migemo-")

;;;; Customization

(defcustom consult-migemo-expand t
  "Whether `consult-migemo' expands input with migemo.

This is a global (sticky) switch.  `consult-migemo-toggle' flips it
for the rest of the session, it does not merely override the
current minibuffer."
  :type 'boolean)

(defcustom consult-migemo-expand-ascii t
  "Whether to expand ASCII components with migemo.

Migemo's point is romanized input, so \"ichi\" should reach \"市\" and
\"位置\".  This matches what isearch does with `migemo-mode', which
has no such distinction.

Set this to nil to search ASCII input literally; the pattern for a
short romanized word is a large alternation, which is pointless in
text that contains no Japanese.  The length gate
`consult-migemo-ascii-min-length' keeps one-character searches out."
  :type 'boolean)

(defcustom consult-migemo-min-length 1
  "Minimum length of a non-ASCII component before it is expanded.

See `consult-migemo-ascii-min-length' for ASCII components."
  :type 'natnum)

(defcustom consult-migemo-ascii-min-length 2
  "Minimum length of an ASCII component before it is expanded.

One-character romaji expands to an enormous character class (\"a\"
alone covers hundreds of kanji), which floods the candidate list and
makes the command line unwieldy.  Two characters are enough for
useful words and keep single-key narrowing usable."
  :type 'natnum)

(defcustom consult-migemo-exclude-commands nil
  "Commands for which migemo expansion is disabled.

This is checked inside `consult-migemo-regexp-compiler' via
`this-command', which is only meaningful for asynchronous commands
\(the compiler runs in a timer context).  Synchronous commands are
controlled by `consult-migemo-expand' alone."
  :type '(repeat symbol))

(defcustom consult-migemo-dictionary-candidates
  '("/opt/homebrew/share/migemo/utf-8/migemo-dict"
    "/usr/local/share/migemo/utf-8/migemo-dict"
    "/usr/share/migemo/utf-8/migemo-dict"
    "/usr/local/share/cmigemo/utf-8/migemo-dict"
    "/usr/share/cmigemo/utf-8/migemo-dict")
  "Dictionary paths tried when `migemo-dictionary' does not exist.

Cmigemo starts even without a dictionary and silently returns
useless patterns, so an existing dictionary is part of the
availability check."
  :type '(repeat file))

(defcustom consult-migemo-indicator-on "[MIGEMO]"
  "Indicator shown before the prompt while migemo expansion is on.

Any string works, including an emoji such as \"🔍\".  An empty
string hides the indicator; `consult-migemo-toggle' remains available."
  :type 'string)

(defcustom consult-migemo-indicator-off "[%s for migemo]"
  "Indicator shown before the prompt while migemo expansion is off.

This is a `format' pattern: `%s' is replaced by the key sequence
bound to `consult-migemo-toggle' (normally the value of
`consult-migemo-toggle-key'), so the default reads \"[M-m for
migemo]\".  Write `%%' for a literal percent sign.

When the command is not bound to any key, `%s' is replaced by \"M-x
consult-migemo-toggle\" instead, so the indicator never promises a
key that does not work.  An empty string hides the indicator."
  :type 'string)

(defvar consult-migemo-toggle-key)

(defun consult-migemo--make-keymap ()
  "Create the minibuffer keymap binding `consult-migemo-toggle-key'."
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd consult-migemo-toggle-key)
      #'consult-migemo-toggle)
    map))

(defun consult-migemo--set-toggle-key (symbol value)
  "Set SYMBOL to VALUE and rebuild `consult-migemo-keymap'."
  (set-default symbol value)
  (when (boundp 'consult-migemo-keymap)
    (setq consult-migemo-keymap (consult-migemo--make-keymap))))

(defcustom consult-migemo-toggle-key "M-m"
  "Key sequence that runs `consult-migemo-toggle' in Consult minibuffers.

The value is a key description string accepted by `kbd', such as
\"M-m\" or \"C-c m\".  Changing this option through Customize or
`setopt' rebuilds `consult-migemo-keymap'.  A binding in the
minibuffer's own local map takes precedence over this key, just as
with any other key in `consult-migemo-keymap'."
  :type 'string
  :set #'consult-migemo--set-toggle-key)

;;;; Internal state

(defvar consult-migemo--cache (make-hash-table :test #'equal)
  "Cache mapping input components to migemo regexps.")

(defvar consult-migemo--saved-regexp-compiler nil
  "Previous value of `consult--regexp-compiler' saved by the mode.")

(defvar consult-migemo--availability-checked nil
  "Non-nil if the migemo availability has been checked.")

(defvar consult-migemo--available nil
  "Cached result of the migemo availability check.")

(defvar consult-migemo--warned nil
  "Non-nil if the unavailability warning has been shown.")

(defconst consult-migemo--non-ascii-re "[^\x00-\x7f]"
  "Regexp matching a non-ASCII character.")

;;;; Availability and primitives

(defun consult-migemo--resolve-dictionary ()
  "Return an existing migemo dictionary path, or nil.

Prefer the configured `migemo-dictionary'.  If it does not exist but
one of `consult-migemo-dictionary-candidates' does, update
`migemo-dictionary' to that candidate and return it.

A running cmigemo process keeps the dictionary it was started with,
so switching the dictionary kills the process and drops the cached
patterns; the next `migemo-get-pattern' call restarts it.  Without
this the process would keep answering from a nonexistent dictionary
and silently return garbage."
  (let* ((configured (and (boundp 'migemo-dictionary) migemo-dictionary))
         (found (if (and (stringp configured) (file-exists-p configured))
                    configured
                  (seq-find #'file-exists-p
                            consult-migemo-dictionary-candidates))))
    (when (and found (not (equal found configured)))
      (setq migemo-dictionary found)
      (when (and (boundp 'migemo-process)
                 migemo-process
                 (eq (process-status migemo-process) 'run))
        (migemo-kill))
      (clrhash consult-migemo--cache))
    found))

(defun consult-migemo--available-p ()
  "Return non-nil if migemo can be used.

The result is cached.  Availability requires the `migemo' library,
the migemo executable and an existing dictionary.  A warning is
displayed once when migemo is unavailable."
  (unless consult-migemo--availability-checked
    (setq consult-migemo--availability-checked t)
    (setq consult-migemo--available
          (and (require 'migemo nil t)
               (stringp migemo-command)
               (executable-find migemo-command)
               (consult-migemo--resolve-dictionary)))
    (unless consult-migemo--available
      (unless consult-migemo--warned
        (setq consult-migemo--warned t)
        (display-warning
         'consult-migemo
         (concat "Migemo is not available (missing migemo library, `"
                 (if (boundp 'migemo-command) migemo-command "cmigemo")
                 "' executable or dictionary); "
                 "input will be searched literally.")
         :warning))))
  consult-migemo--available)

(defun consult-migemo--pattern (str)
  "Return the migemo regexp for STR, or nil.
The returned value is an Emacs regexp.  Nil means that STR should be
used literally (unavailable migemo, empty or invalid pattern)."
  (when (and (stringp str)
             (> (length str) 0)
             (consult-migemo--available-p))
    (condition-case nil
        (let ((re (migemo-get-pattern str)))
          (when (and (stringp re)
                     (not (string-empty-p re))
                     ;; Signals `invalid-regexp' for broken patterns.
                     (progn (string-match-p re "") t))
            re))
      (error nil))))

(defun consult-migemo--expandable-p (x)
  "Return non-nil if component X should be expanded with migemo.

Non-ASCII components use `consult-migemo-min-length'; ASCII
components additionally require `consult-migemo-expand-ascii' and
`consult-migemo-ascii-min-length'."
  (if (string-match-p consult-migemo--non-ascii-re x)
      (>= (length x) consult-migemo-min-length)
    (and consult-migemo-expand-ascii
         (>= (length x) consult-migemo-ascii-min-length))))

(defun consult-migemo--expand-component (x)
  "Expand component X with migemo, or return X unchanged.

Expansion is decided by `consult-migemo--expandable-p'.  Results,
including failures which fall back to the literal, are cached, so
the cmigemo process is asked at most once per distinct component.
The gate is checked before the cache, so disabling
`consult-migemo-expand-ascii' takes effect immediately."
  (if (not (consult-migemo--expandable-p x))
      x
    (or (gethash x consult-migemo--cache)
        (puthash x (or (consult-migemo--pattern x) x)
                 consult-migemo--cache))))

;;;; orderless adapter (synchronous commands)

(defun consult-migemo-dispatcher (component _index _total)
  "Orderless style dispatcher expanding COMPONENT with migemo.

Return nil, declining the component, unless `consult-migemo-expand'
is non-nil and `consult-migemo--expandable-p' accepts COMPONENT.
The expansion result is used as an `orderless-regexp' style so that
the Emacs regexp returned by migemo is matched directly."
  (when consult-migemo-expand
    (let ((re (consult-migemo--expand-component component)))
      (unless (equal re component)
        (cons 'orderless-regexp re)))))

;;;; compiler adapter (asynchronous commands)

(defun consult-migemo--has-compiler-seam ()
  "Return non-nil if the required Consult internals are available."
  (and (boundp 'consult--regexp-compiler)
       (fboundp 'consult--convert-regexp)
       (fboundp 'consult--split-escaped)
       (fboundp 'consult--valid-regexp-p)
       (fboundp 'consult--highlight-regexps)))

(defun consult-migemo--convert-regexp (re type)
  "Convert Emacs regexp RE to regexp syntax TYPE, fixing migemo output.

Cmigemo's `--emacs' output uses the Emacs syntax class `\\s-' for
whitespace (e.g. \"漢\\s-*字\").  That is valid Emacs regexp syntax but
meaningless for PCRE and POSIX ERE, where it reads \"whitespace
followed by optional hyphens\".  For those syntaxes normalize it to
`\\s' before handing it to Consult.  Normalizing before conversion
works with both older Consult, which leaves `\\s-' alone, and newer
Consult, which otherwise rewrites it to `[ \\n\\t\\r]'.  For `emacs'
(and `basic') the regexp is left untouched."
  (let ((normalized (if (memq type '(pcre extended))
                        (replace-regexp-in-string
                         "\\\\s-" "\\s" re 'fixedcase 'literal)
                      re)))
    (consult--convert-regexp normalized type)))

(defun consult-migemo-regexp-compiler (input type ignore-case)
  "Compile INPUT to a list of regexps and a highlighter.

Drop-in replacement for `consult--default-regexp-compiler'.  Each
component of INPUT is expanded with migemo when
`consult-migemo--expandable-p' accepts it, then converted to the
desired regexp syntax TYPE.  The highlighter is
built from the expanded Emacs regexps, so input like \"かんじ\"
highlights matches like \"漢字\".  IGNORE-CASE makes the highlighter
case insensitive.

The global `consult-migemo-expand' is read here because the compiler
runs from a timer, not from the minibuffer.  Commands listed in
`consult-migemo-exclude-commands' are not expanded."
  (let* ((components (consult--split-escaped input))
         (expand (and consult-migemo-expand
                      (not (memq this-command
                                 consult-migemo-exclude-commands))))
         (expanded
          (mapcar (lambda (x)
                    (if expand
                        (consult-migemo--expand-component x)
                      x))
                  components)))
    (cons (mapcar (lambda (x) (consult-migemo--convert-regexp x type))
                  expanded)
          (let ((regexps (seq-filter #'consult--valid-regexp-p expanded)))
            (when regexps
              (apply-partially #'consult--highlight-regexps regexps ignore-case))))))

;;;; Mode plumbing

(defun consult-migemo--install-orderless ()
  "Append `consult-migemo-dispatcher' to `orderless-style-dispatchers'."
  (when (boundp 'orderless-style-dispatchers)
    ;; Append, so dispatchers like `orderless-affix-dispatch' run first.
    (add-to-list 'orderless-style-dispatchers #'consult-migemo-dispatcher t)))

(defun consult-migemo--remove-orderless ()
  "Remove `consult-migemo-dispatcher' from `orderless-style-dispatchers'."
  (when (boundp 'orderless-style-dispatchers)
    (setq orderless-style-dispatchers
          (delq #'consult-migemo-dispatcher orderless-style-dispatchers))))

(defun consult-migemo--install-compiler ()
  "Install `consult-migemo-regexp-compiler' as `consult--regexp-compiler'."
  (when (consult-migemo--has-compiler-seam)
    (unless (eq consult--regexp-compiler #'consult-migemo-regexp-compiler)
      (setq consult-migemo--saved-regexp-compiler consult--regexp-compiler)
      (setq consult--regexp-compiler #'consult-migemo-regexp-compiler))))

(defun consult-migemo--remove-compiler ()
  "Restore the regular expression compiler saved when the mode was enabled."
  (when (eq consult--regexp-compiler #'consult-migemo-regexp-compiler)
    (setq consult--regexp-compiler
          (or consult-migemo--saved-regexp-compiler
              #'consult--default-regexp-compiler))
    (setq consult-migemo--saved-regexp-compiler nil)))

;;;###autoload
(define-minor-mode consult-migemo-mode
  "Globally enable migemo expansion for Consult.

Enabling the mode installs two adapters:

- `consult-migemo-dispatcher' for `orderless' (synchronous commands
  like `consult-line').
- `consult-migemo-regexp-compiler' as `consult--regexp-compiler'
  (asynchronous commands like `consult-ripgrep', plus
  `consult-line-multi', which passes the `emacs' type).

Expansion of ASCII input is controlled by
`consult-migemo-expand-ascii'."
  :global t
  :group 'consult-migemo
  (if consult-migemo-mode
      (progn
        (consult-migemo--install-compiler)
        (consult-migemo--install-orderless)
        (add-hook 'minibuffer-setup-hook #'consult-migemo--setup-prompt 100)
        (consult-migemo--available-p))
    (consult-migemo--remove-compiler)
    (consult-migemo--remove-orderless)
    (remove-hook 'minibuffer-setup-hook #'consult-migemo--setup-prompt)))

;; Load orderless after this package: install the dispatcher then.
(with-eval-after-load 'orderless
  (when (bound-and-true-p consult-migemo-mode)
    (consult-migemo--install-orderless)))

;;;; Interactive commands

;;;###autoload
(defvar consult-migemo-keymap (consult-migemo--make-keymap)
  "Keymap holding the `consult-migemo' minibuffer bindings.

`consult-migemo-keymap' binds `consult-migemo-toggle-key' (default
`M-m') to `consult-migemo-toggle'.  `consult-migemo-mode' installs
this keymap in every Consult minibuffer automatically, without
overriding user bindings.  The variable remains available for explicit
splicing via `consult-customize' or for use outside a Consult command.

The value is a plain sparse keymap: `consult--setup-keymap' composes
the command `:keymap' with the minibuffer maps, and the global map is
already active in the minibuffer, so no merging with
`current-global-map' is needed.

  (with-eval-after-load \\='consult
    (consult-customize consult-line consult-ripgrep
                       :keymap consult-migemo-keymap))")

;;;###autoload
(defun consult-migemo-toggle ()
  "Toggle migemo expansion.

Flips the global `consult-migemo-expand'.  The setting is sticky and
applies to all Consult commands for the rest of the session, not
just the current minibuffer.

Synchronous commands are refiltered immediately when Vertico is
loaded.  Asynchronous commands pick up the change on the next input
change, since their current candidates were already produced with
the previous setting.

The indicator shown before the prompt is updated in place, so the
prompt never contradicts the state."
  (interactive)
  (setq consult-migemo-expand (not consult-migemo-expand))
  (when (fboundp 'vertico--exhibit)
    (vertico--exhibit))
  (consult-migemo--refresh-prompt)
  (minibuffer-message "Consult-migemo: %s"
                      (if consult-migemo-expand "on" "off")))

;;;; Prompt annotation

(defun consult-migemo--toggle-key ()
  "Return a description of the key that runs `consult-migemo-toggle'.

In a minibuffer the current local map is searched first, so a user
binding takes precedence over `consult-migemo-keymap'.  A fallback
key from `consult-migemo-keymap', `vertico-map',
`minibuffer-local-map' or the global map is ignored when the current
local map shadows it with a different command.  Return nil when the
command is not bound to any key."
  (let ((local (and (minibufferp) (current-local-map)))
        found)
    ;; Prefer the command's own local map in a minibuffer.
    (when (keymapp local)
      (let ((key (where-is-internal #'consult-migemo-toggle local t)))
        (when key
          (setq found (key-description key)))))
    ;; Otherwise fall back to the standard maps.
    (unless found
      (let ((maps (list consult-migemo-keymap
                        (bound-and-true-p vertico-map)
                        minibuffer-local-map
                        (current-global-map))))
        (while (and maps (not found))
          (let ((map (car maps)))
            (when (keymapp map)
              ;; FIRSTONLY returns one key sequence (vector or string).
              (let ((key (where-is-internal #'consult-migemo-toggle map t)))
                (when key
                  (let ((shadow (and (minibufferp)
                                     (keymapp local)
                                     (lookup-key local key))))
                    (when (or (not (minibufferp))
                              (eq shadow #'consult-migemo-toggle)
                              (null shadow))
                      (setq found (key-description key))))))))
          (setq maps (cdr maps)))))
    found))

(defun consult-migemo--indicator (on)
  "Return the indicator for state ON.

`consult-migemo-indicator-on' when ON, otherwise
`consult-migemo-indicator-off' with `%s' replaced by the key bound
to `consult-migemo-toggle'.  Without any binding the command name is
substituted instead, so the indicator never promises a key that
does not work."
  (if on
      consult-migemo-indicator-on
    (format consult-migemo-indicator-off
            (or (consult-migemo--toggle-key) "M-x consult-migemo-toggle"))))

(defun consult-migemo-status ()
  "Return the indicator of the current migemo state.

The result is `consult-migemo-indicator-on' (default \"[MIGEMO]\")
when expansion is enabled, and `consult-migemo-indicator-off' with
the actual binding (default \"[M-m for migemo]\") when it is disabled."
  (consult-migemo--indicator consult-migemo-expand))

(defun consult-migemo--indicator-string ()
  "Return the current indicator followed by a space.

An empty indicator yields an empty string, so no stray space is
left before the prompt."
  (let ((indicator (consult-migemo-status)))
    (if (string-empty-p indicator)
        indicator
      (concat indicator " "))))

(defconst consult-migemo--status-marker "\u200b"
  "Zero-width placeholder standing in for the status indicator.

It is invisible when no overlay covers it, so a prompt rendered
without `consult-migemo-mode' still looks sane.")

;;;###autoload
(defun consult-migemo-prompt (prompt)
  "Return PROMPT preceded by a placeholder for the migemo indicator.

`consult-customize' stores `:prompt' values as forms and evaluates
them again for every command invocation, so pass this as a call:

  (consult-customize consult-line
                     :prompt (consult-migemo-prompt \"Search: \"))

This renders \"[MIGEMO] Search: \".

The indicator itself is not written into the prompt text.  A
zero-width placeholder is embedded at the beginning of the prompt
and `consult-migemo--setup-prompt' displays the indicator over it
with an overlay, so the length of the prompt never depends on the
state.  That matters: Emacs records the prompt width when the
minibuffer is set up, and `minibuffer-prompt-end' keeps returning that
position.  Growing or shrinking the prompt text desynchronises it, and
the next insertion at `minibuffer-prompt-end' fails with
`text-read-only'."
  (let ((base (string-trim-right prompt)))
    (when (string-suffix-p ":" base)
      (setq base (string-trim-right (substring base 0 -1))))
    (concat consult-migemo--status-marker " " base ": ")))

(defvar-local consult-migemo--status-overlay nil
  "Overlay displaying the migemo status in the current minibuffer.")

(defun consult-migemo--install-status-overlay (end)
  "Cover the status marker with an overlay, searching up to END.

This renders the indicator at the beginning of the prompt and is used
when the prompt was built with `consult-migemo-prompt'.  Return the
overlay, or nil when the marker is absent."
  (save-excursion
    (goto-char (point-min))
    (when (search-forward consult-migemo--status-marker end t)
      (let ((overlay (make-overlay (1- (point)) (point))))
        (overlay-put overlay 'display (consult-migemo-status))
        (setq consult-migemo--status-overlay overlay)))))

(defun consult-migemo--install-prefix-overlay ()
  "Prefix the prompt in the current minibuffer with the indicator.

Used for commands whose prompt is built by Consult itself, such as
`Ripgrep (Project foo): ', where the directory context must be
preserved.  The overlay is empty and sits at `point-min', so the
buffer text and `minibuffer-prompt-end' are untouched; the indicator
is shown through `before-string', the mechanism Vertico uses for its
candidate count.  Since overlay strings inherit the face of the text
beneath them, the indicator takes the `minibuffer-prompt' face.

Before-strings at the same position are displayed in order of
increasing priority.  Priority 1000 puts the indicator after
Vertico's count (priority 1) and directly before the prompt.
Return the overlay."
  (let ((overlay (make-overlay (point-min) (point-min))))
    (overlay-put overlay 'consult-migemo-prefix t)
    (overlay-put overlay 'priority 1000)
    (overlay-put overlay 'before-string (consult-migemo--indicator-string))
    (setq consult-migemo--status-overlay overlay)))

(defun consult-migemo--customize-get ()
  "Return Consult's customization plist for `this-command'.

Older Consult provides `consult--customize-get'; newer Consult
replaced it with `consult--customize-args'.  Return nil if neither
is available."
  (cond
   ((fboundp 'consult--customize-get)
    (ignore-errors (funcall 'consult--customize-get)))
   ((fboundp 'consult--customize-args)
    (ignore-errors (funcall 'consult--customize-args nil)))
   (t nil)))

(defun consult-migemo--opted-in-p ()
  "Return non-nil if the current command spliced our keymap.

This is retained for compatibility with manual `consult-customize'
setups.  Consult minibuffers are integrated automatically without it.
Prompts built with `consult-migemo-prompt' do not need this either."
  (eq (plist-get (consult-migemo--customize-get) :keymap)
      consult-migemo-keymap))

(defun consult-migemo--consult-minibuffer-p ()
  "Return non-nil if the current minibuffer was set up by Consult.

Both `consult--read' and `consult--prompt' make
`minibuffer-default-add-function' buffer-local during minibuffer
setup.  Since `consult-migemo--setup-prompt' runs at hook depth 100,
that local binding is already visible here.  This lets the mode cover
every Consult command, including user wrappers, without per-command
`consult-customize' configuration."
  (and (minibufferp)
       (local-variable-p 'minibuffer-default-add-function)))

(defvar-local consult-migemo--keymap-installed nil
  "Non-nil if `consult-migemo-keymap' was installed in this minibuffer.")

(defun consult-migemo--install-keymap ()
  "Make `consult-migemo-keymap' available in the current minibuffer.

The existing local map keeps precedence, so user bindings are not
overridden."
  (unless consult-migemo--keymap-installed
    (setq consult-migemo--keymap-installed t)
    (use-local-map
     (make-composed-keymap
      (list (current-local-map) consult-migemo-keymap)))))

(defun consult-migemo--setup-prompt ()
  "Show the migemo indicator and toggle key in the current minibuffer.

Runs from `minibuffer-setup-hook', after Consult has set up the
minibuffer.  The indicator is rendered over the placeholder at the
beginning of the prompt when it was built with `consult-migemo-prompt'.
Otherwise it is prefixed to the prompt in any Consult minibuffer,
including user wrappers around Consult commands.  Whenever an
indicator is shown, `M-m' is made available via `consult-migemo-keymap',
so users do not need to configure each command with `consult-customize'."
  (when (and (minibufferp) (not (overlayp consult-migemo--status-overlay)))
    (let* ((inline (consult-migemo--install-status-overlay (minibuffer-prompt-end)))
           (prefix (and (not inline)
                        (or (consult-migemo--consult-minibuffer-p)
                            (consult-migemo--opted-in-p)))))
      (when (or inline prefix)
        (consult-migemo--install-keymap))
      (when prefix
        (consult-migemo--install-prefix-overlay)))))

(defun consult-migemo--refresh-prompt ()
  "Update the migemo indicator shown in the current minibuffer.

Only the overlay is touched, never the buffer text, so
`minibuffer-prompt-end' stays valid."
  (when (overlayp consult-migemo--status-overlay)
    (if (overlay-get consult-migemo--status-overlay 'consult-migemo-prefix)
        (overlay-put consult-migemo--status-overlay
                      'before-string (consult-migemo--indicator-string))
      (overlay-put consult-migemo--status-overlay
                   'display (consult-migemo-status))))
  (consult-migemo--setup-prompt))

;;;###autoload
(defun consult-migemo-verify-setup ()
  "Report the state of the `consult-migemo' setup in a buffer."
  (interactive)
  (let ((dictionary (consult-migemo--resolve-dictionary))
        (consult-version (consult-migemo--consult-version)))
    (with-current-buffer (get-buffer-create "*consult-migemo-setup*")
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert "Consult-migemo setup\n"
                "====================\n\n")
        (insert (format "mode:                  %s\n"
                        (if (bound-and-true-p consult-migemo-mode)
                            "enabled" "disabled")))
        (insert (format "expand (sticky):       %s\n"
                        (if consult-migemo-expand "on" "off")))
        (insert (format "min length:            %s\n"
                        consult-migemo-min-length))
        (insert (format "exclude commands:      %S\n"
                        consult-migemo-exclude-commands))
        (insert (format "expand ascii:          %s\n"
                        (if consult-migemo-expand-ascii "on" "off")))
        (insert (format "toggle key:            %s\n"
                        (or (consult-migemo--toggle-key) "unbound")))
        (insert (format "indicator (on):        %s\n"
                        (consult-migemo--indicator t)))
        (insert (format "indicator (off):       %s\n"
                        (consult-migemo--indicator nil)))
        (insert "\n")
        (insert (format "cmigemo executable:    %s\n"
                        (or (and (boundp 'migemo-command)
                                 (stringp migemo-command)
                                 (executable-find migemo-command))
                            "not found")))
        (insert (format "dictionary:            %s\n"
                        (or dictionary "not found")))
        (insert (format "migemo available:      %s\n"
                        (if (consult-migemo--available-p) "yes" "no")))
        (insert "\n")
        (insert (format "orderless loaded:      %s\n"
                        (if (featurep 'orderless) "yes" "no")))
        (insert (format "dispatcher installed:  %s\n"
                        (if (and (boundp 'orderless-style-dispatchers)
                                 (memq #'consult-migemo-dispatcher
                                       orderless-style-dispatchers))
                            "yes" "no")))
        (insert (format "compiler seam:         %s\n"
                        (if (consult-migemo--has-compiler-seam) "yes" "no")))
        (insert (format "compiler installed:    %s\n"
                        (if (eq consult--regexp-compiler
                                #'consult-migemo-regexp-compiler)
                            "yes" "no")))
        (insert (format "consult version:       %s\n" consult-version)))
      (special-mode)
      (goto-char (point-min)))
    (pop-to-buffer (get-buffer-create "*consult-migemo-setup*"))))

;;;; Optional command-scoped wrapper

(defun consult-migemo--ripgrep-builder (paths)
  "Create a ripgrep builder for PATHS that always uses migemo.

The `let' binding must be inside the returned builder: the builder
closure is called later, asynchronously, for every input change."
  (let ((inner (consult--ripgrep-make-builder paths)))
    (lambda (input)
      (let ((consult--regexp-compiler #'consult-migemo-regexp-compiler))
        (funcall inner input)))))

;;;###autoload
(defun consult-migemo-ripgrep (&optional dir initial)
  "Search with `rg' for files in DIR with INITIAL input.
Like `consult-ripgrep', but uses migemo expansion regardless of
whether `consult-migemo-mode' is enabled."
  (interactive "P")
  (consult--grep "Ripgrep" #'consult-migemo--ripgrep-builder dir initial))

(provide 'consult-migemo)
;;; consult-migemo.el ends here
