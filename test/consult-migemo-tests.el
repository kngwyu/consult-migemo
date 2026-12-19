;;; consult-migemo-tests.el --- Tests for consult-migemo -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Yuji Kanagawa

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

;; Unit tests run everywhere.  Integration tests require a real
;; cmigemo (`cmigemo') and ripgrep (`rg') and are skipped otherwise.
;;
;; Run with:
;;
;;   emacs -Q --batch -L . \
;;     -L ~/.emacs.d/straight/build/consult \
;;     -L ~/.emacs.d/straight/build/compat \
;;     -L ~/.emacs.d/straight/build/orderless \
;;     -L ~/.emacs.d/straight/build/migemo \
;;     -l test/consult-migemo-tests.el -f ert-run-tests-batch-and-exit

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'consult-migemo)

;;;; Helpers

(defun consult-migemo-tests--setup-migemo ()
  "Configure real migemo for the integration tests."
  (require 'migemo nil t)
  (setq migemo-command "cmigemo")
  (setq migemo-options '("-q" "--emacs"))
  (consult-migemo--resolve-dictionary)
  (setq migemo-user-dictionary nil)
  (setq migemo-regex-dictionary nil)
  (setq migemo-coding-system 'utf-8-unix)
  (migemo-init))

(defun consult-migemo-tests--rg-lines (pattern contents)
  "Run \"rg -P -e PATTERN\" on a temp file with CONTENTS.
Return the list of matching lines.  Exclude (!) lines are dropped by
ripgrep itself since CONTENT is only searched once."
  (let ((file (make-temp-file "consult-migemo-test" nil ".txt" contents)))
    (unwind-protect
        (with-temp-buffer
          (let ((status (call-process "rg" nil t nil
                                      "-P" "--no-filename" "-e" pattern file)))
            (unless (memq status '(0 1))
              (error "rg failed with status %S" status)))
          (split-string (buffer-string) "\n" t))
      (delete-file file))))

;;;; Unit tests: expanding components

(ert-deftest consult-migemo-test-expand-component-ascii-off ()
  "ASCII is left alone when `consult-migemo-expand-ascii' is nil."
  (let ((consult-migemo-expand-ascii nil))
    (cl-letf (((symbol-function 'consult-migemo--pattern)
               (lambda (_) (ert-fail "migemo must not be called for ASCII"))))
      (should (equal (consult-migemo--expand-component "foo") "foo"))
      (should (equal (consult-migemo--expand-component "") "")))))

(ert-deftest consult-migemo-test-expand-component-ascii-on ()
  "Romanized input is expanded, like isearch with `migemo-mode'."
  (let ((consult-migemo-expand-ascii t)
        (consult-migemo-ascii-min-length 2)
        (consult-migemo--cache (make-hash-table :test #'equal)))
    (cl-letf (((symbol-function 'consult-migemo--pattern)
               (lambda (_) "MIGEMO-RE")))
      (should (equal (consult-migemo--expand-component "ichi") "MIGEMO-RE"))
      ;; One character expands to an enormous class; leave it literal.
      (should (equal (consult-migemo--expand-component "i") "i"))
      (should (equal (consult-migemo--expand-component "") "")))))

(ert-deftest consult-migemo-test-expandable-p ()
  "The gate depends on ASCII-ness and the two length options."
  (let ((consult-migemo-expand-ascii t)
        (consult-migemo-min-length 1)
        (consult-migemo-ascii-min-length 2))
    (should (consult-migemo--expandable-p "か"))
    (should (consult-migemo--expandable-p "かんじ"))
    (should (consult-migemo--expandable-p "ichi"))
    (should-not (consult-migemo--expandable-p "i"))
    (should-not (consult-migemo--expandable-p "")))
  (let ((consult-migemo-expand-ascii nil)
        (consult-migemo-min-length 1)
        (consult-migemo-ascii-min-length 2))
    (should-not (consult-migemo--expandable-p "ichi"))
    (should (consult-migemo--expandable-p "かんじ"))))

(ert-deftest consult-migemo-test-expand-component-min-length ()
  "Components shorter than `consult-migemo-min-length' are not expanded."
  (let ((consult-migemo-min-length 3)
        (consult-migemo--cache (make-hash-table :test #'equal)))
    (cl-letf (((symbol-function 'consult-migemo--pattern)
               (lambda (_) "EXPANDED")))
      (should (equal (consult-migemo--expand-component "か") "か"))
      (should (equal (consult-migemo--expand-component "かんじ") "EXPANDED")))))

(ert-deftest consult-migemo-test-expand-component-failure-cached ()
  "A failed expansion falls back to the literal and is cached as such."
  (let ((consult-migemo-min-length 1)
        (consult-migemo--cache (make-hash-table :test #'equal))
        (calls 0))
    (cl-letf (((symbol-function 'consult-migemo--pattern)
               (lambda (_) (cl-incf calls) nil)))
      (should (equal (consult-migemo--expand-component "かんじ") "かんじ"))
      (should (equal (consult-migemo--expand-component "かんじ") "かんじ"))
      (should (= calls 1)))))

;;;; Unit tests: orderless dispatcher

(ert-deftest consult-migemo-test-dispatcher-ascii ()
  "ASCII components decline the dispatcher when ASCII expansion is off."
  (let ((consult-migemo-expand t)
        (consult-migemo-expand-ascii nil)
        (consult-migemo-min-length 1))
    (should-not (consult-migemo-dispatcher "foo" 0 1))
    (should-not (consult-migemo-dispatcher "" 0 1))))

(ert-deftest consult-migemo-test-dispatcher-ascii-on ()
  "Romanized components become an `orderless-regexp' too."
  (let ((consult-migemo-expand t)
        (consult-migemo-expand-ascii t)
        (consult-migemo-ascii-min-length 2)
        (consult-migemo--cache (make-hash-table :test #'equal)))
    (cl-letf (((symbol-function 'consult-migemo--pattern)
               (lambda (_) "MIGEMO-RE")))
      (should (equal (consult-migemo-dispatcher "ichi" 0 1)
                     '(orderless-regexp . "MIGEMO-RE")))
      (should-not (consult-migemo-dispatcher "i" 0 1)))))

(ert-deftest consult-migemo-test-dispatcher-expand-off ()
  "No expansion happens when `consult-migemo-expand' is nil."
  (let ((consult-migemo-expand nil)
        (consult-migemo-min-length 1))
    (cl-letf (((symbol-function 'consult-migemo--pattern)
               (lambda (_) (ert-fail "migemo must not be called"))))
      (should-not (consult-migemo-dispatcher "かんじ" 0 1)))))

(ert-deftest consult-migemo-test-dispatcher-non-ascii ()
  "Non-ASCII components become an `orderless-regexp' component."
  (let ((consult-migemo-expand t)
        (consult-migemo-min-length 1)
        (consult-migemo--cache (make-hash-table :test #'equal)))
    (cl-letf (((symbol-function 'consult-migemo--pattern)
               (lambda (_) "MIGEMO-RE")))
      (should (equal (consult-migemo-dispatcher "かんじ" 0 1)
                     '(orderless-regexp . "MIGEMO-RE"))))))

;;;; Unit tests: compiler

(ert-deftest consult-migemo-test-compiler-ascii-identical ()
  "ASCII-only input compiles byte-identically to the default compiler."
  (let ((consult-migemo-expand t)
        (consult-migemo-expand-ascii nil)
        (consult-migemo-min-length 1))
    (dolist (type '(basic extended emacs pcre))
      (dolist (input '("" "foo" "foo bar" "foo\\ bar" "FOO" "a.b"))
        (let ((ours (consult-migemo-regexp-compiler input type nil))
              (default (consult--default-regexp-compiler input type nil)))
          (should (equal (car ours) (car default)))
          (should (equal (and (cdr ours) (funcall (cdr ours) "foo bar"))
                         (and (cdr default) (funcall (cdr default) "foo bar")))))))))

(ert-deftest consult-migemo-test-compiler-highlighter ()
  "The highlighter is built from the expanded Emacs regexps."
  (let ((consult-migemo-expand t)
        (consult-migemo-min-length 1)
        (consult-migemo--cache (make-hash-table :test #'equal)))
    (cl-letf (((symbol-function 'consult-migemo--pattern)
               (lambda (_) "漢字")))
      (let* ((result (consult-migemo-regexp-compiler "かんじ" 'emacs nil))
             (highlight (cdr result))
             (str (funcall highlight "漢字")))
        (should (equal (car result) '("漢字")))
        (should (equal (substring-no-properties str) "漢字"))
        (should (text-property-not-all 0 (length str) 'face nil str))))))

(ert-deftest consult-migemo-test-convert-regexp ()
  "`\\s-' is normalized only for pcre and extended syntaxes."
  (should (equal (consult-migemo--convert-regexp "漢\\s-*字" 'pcre)
                 "漢\\s*字"))
  (should (equal (consult-migemo--convert-regexp "漢\\s-*字" 'extended)
                 "漢\\s*字"))
  (should (equal (consult-migemo--convert-regexp "漢\\s-*字" 'emacs)
                 "漢\\s-*字"))
  (should (equal (consult-migemo--convert-regexp "漢\\s-*字" 'basic)
                 "漢\\s-*字")))

;;;; Unit tests: availability

(ert-deftest consult-migemo-test-resolve-dictionary ()
  "The configured dictionary wins, otherwise the first candidate."
  (let ((migemo-dictionary "/usr/share/cmigemo/utf-8/migemo-dict"))
    (should (equal (consult-migemo--resolve-dictionary)
                   "/usr/share/cmigemo/utf-8/migemo-dict")))
  (let ((migemo-dictionary "/nonexistent/migemo-dict")
        (consult-migemo-dictionary-candidates
         '("/nonexistent/a" "/usr/share/cmigemo/utf-8/migemo-dict")))
    (should (equal (consult-migemo--resolve-dictionary)
                   "/usr/share/cmigemo/utf-8/migemo-dict"))
    (should (equal migemo-dictionary
                   "/usr/share/cmigemo/utf-8/migemo-dict"))))

(ert-deftest consult-migemo-test-resolve-dictionary-restarts-process ()
  "Switching the dictionary kills a running cmigemo and clears the cache.
A live cmigemo keeps answering from the dictionary it was started with,
so it must be restarted, otherwise the availability check would guard
nothing."
  (let ((migemo-dictionary "/nonexistent/migemo-dict")
        (consult-migemo-dictionary-candidates
         '("/usr/share/cmigemo/utf-8/migemo-dict"))
        (migemo-process 'fake-process)
        (killed 0)
        (cached 0))
    (puthash "かんじ" "stale" consult-migemo--cache)
    (cl-letf (((symbol-function 'migemo-kill)
               (lambda () (cl-incf killed)))
              ((symbol-function 'process-status)
               (lambda (&rest _) 'run)))
      (should (equal (consult-migemo--resolve-dictionary)
                     "/usr/share/cmigemo/utf-8/migemo-dict")))
    (should (= killed 1))
    (should (= (hash-table-count consult-migemo--cache) 0))
    (should (equal migemo-dictionary
                   "/usr/share/cmigemo/utf-8/migemo-dict"))))

(ert-deftest consult-migemo-test-resolve-dictionary-no-restart-when-unchanged ()
  "A correct dictionary does not disturb a running process."
  (let ((migemo-dictionary "/usr/share/cmigemo/utf-8/migemo-dict")
        (migemo-process 'fake-process)
        (killed 0))
    (cl-letf (((symbol-function 'migemo-kill)
               (lambda () (cl-incf killed))))
      (consult-migemo--resolve-dictionary))
    (should (= killed 0))))

(ert-deftest consult-migemo-test-available-p-unavailable ()
  "Missing dictionary means unavailable, and the warning is shown once."
  (let ((consult-migemo--availability-checked nil)
        (consult-migemo--available t)
        (consult-migemo--warned nil)
        (migemo-dictionary "/nonexistent/migemo-dict")
        (consult-migemo-dictionary-candidates '("/nonexistent/migemo-dict"))
        (warnings 0))
    (cl-letf (((symbol-function 'display-warning)
               (lambda (&rest _) (cl-incf warnings))))
      (should-not (consult-migemo--available-p))
      (should (= warnings 1))
      (should-not (consult-migemo--available-p))
      (should (= warnings 1)))))

;;;; Prompt annotation

(ert-deftest consult-migemo-test-status-on ()
  "The indicator reports the enabled state."
  (let ((consult-migemo-expand t))
    (should (equal (consult-migemo-status) "[MIGEMO]"))))

(ert-deftest consult-migemo-test-status-off-with-key ()
  "The disabled state advertises the actual binding."
  (let ((consult-migemo-expand nil))
    (cl-letf (((symbol-function 'consult-migemo--toggle-key)
               (lambda () "M-m")))
      (should (equal (consult-migemo-status) "[M-m for migemo]")))))

(ert-deftest consult-migemo-test-status-off-without-key ()
  "Without a binding the indicator does not promise a key.
It names the command instead, which always works."
  (let ((consult-migemo-expand nil))
    (cl-letf (((symbol-function 'consult-migemo--toggle-key) #'ignore))
      (should (equal (consult-migemo-status)
                     "[M-x consult-migemo-toggle for migemo]")))))

(ert-deftest consult-migemo-test-indicator-configurable ()
  "Both indicator texts are options: shorter notation or emoji."
  ;; Emoji and a different off pattern, with the key substituted.
  (let ((consult-migemo-indicator-on "🔍")
        (consult-migemo-indicator-off "[migemo %s]"))
    (should (equal (let ((consult-migemo-expand t)) (consult-migemo-status))
                   "🔍"))
    (cl-letf (((symbol-function 'consult-migemo--toggle-key)
               (lambda () "M-s m")))
      (should (equal (let ((consult-migemo-expand nil)) (consult-migemo-status))
                     "[migemo M-s m]"))))
  ;; The off pattern may ignore the key, and a literal % is written %%."
  (let ((consult-migemo-indicator-off "[MIGEMO off] 100%%"))
    (let ((consult-migemo-expand nil))
      (should (equal (consult-migemo-status) "[MIGEMO off] 100%"))))
  ;; Empty indicators hide the state.
  (let ((consult-migemo-indicator-on "")
        (consult-migemo-indicator-off ""))
    (should (equal (let ((consult-migemo-expand t)) (consult-migemo-status)) ""))
    (should (equal (let ((consult-migemo-expand nil)) (consult-migemo-status)) ""))))

(ert-deftest consult-migemo-test-toggle-key ()
  "The key is taken from `consult-migemo-keymap'."
  (should (equal (consult-migemo--toggle-key) "M-m")))

(ert-deftest consult-migemo-test-toggle-key-option ()
  "Changing `consult-migemo-toggle-key' rebuilds the keymap."
  (unwind-protect
      (progn
        (customize-set-variable 'consult-migemo-toggle-key "C-c m")
        (should (eq (lookup-key consult-migemo-keymap (kbd "C-c m"))
                    #'consult-migemo-toggle))
        (should-not (lookup-key consult-migemo-keymap (kbd "M-m")))
        (should (equal (consult-migemo--toggle-key) "C-c m")))
    (customize-set-variable 'consult-migemo-toggle-key "M-m")))

(ert-deftest consult-migemo-test-toggle-key-local-map ()
  "A binding in the minibuffer local map takes precedence."
  (with-temp-buffer
    (let ((map (make-sparse-keymap)))
      (define-key map (kbd "C-c m") #'consult-migemo-toggle)
      (use-local-map map)
      (cl-letf (((symbol-function 'minibufferp) (lambda (&optional _) t)))
        (should (equal (consult-migemo--toggle-key) "C-c m"))))))

(ert-deftest consult-migemo-test-toggle-key-shadowed ()
  "A local binding that shadows the default key is not advertised."
  (with-temp-buffer
    (let ((map (make-sparse-keymap)))
      (define-key map (kbd "M-m") #'ignore)
      (use-local-map map)
      (let ((minibuffer-local-map (make-sparse-keymap)))
        (cl-letf (((symbol-function 'minibufferp) (lambda (&optional _) t))
                  ((symbol-function 'current-global-map)
                   (lambda () (make-sparse-keymap))))
          (should-not (consult-migemo--toggle-key)))))))

(ert-deftest consult-migemo-test-prompt ()
  "`consult-migemo-prompt' embeds the marker, not the indicator text.
The marker is the first character, so the indicator is shown
before the prompt."
  (let ((consult-migemo-expand t))
    (should (equal (consult-migemo-prompt "Search: ")
                   (concat consult-migemo--status-marker " Search: ")))
    (should (equal (consult-migemo-prompt "Search:") (consult-migemo-prompt "Search: ")))
    (should (equal (consult-migemo-prompt "Search") (consult-migemo-prompt "Search: ")))))

(ert-deftest consult-migemo-test-prompt-length-invariant ()
  "The prompt length must not depend on the state.
Emacs records the prompt width at minibuffer setup and
`minibuffer-prompt-end' keeps returning it, so a length change makes
later insertions fail with `text-read-only'."
  (let ((on (let ((consult-migemo-expand t))
              (consult-migemo-prompt "Search: ")))
        (off (let ((consult-migemo-expand nil))
               (consult-migemo-prompt "Search: "))))
    (should (= (length on) (length off)))
    (should (equal on off))))

(defun consult-migemo-test-dummy-command ()
  "Stand-in command for customization tests."
  (interactive)
  nil)

(ert-deftest consult-migemo-test-customize-prompt-is-dynamic ()
  "A `:prompt' passed to `consult-customize' is re-evaluated per call."
  (let ((consult--customize-alist nil))
    (consult-customize consult-migemo-test-dummy-command
                       :prompt (consult-migemo-prompt "Search: "))
    (let ((this-command 'consult-migemo-test-dummy-command)
          (consult-migemo-expand t))
      (should (equal (plist-get (consult-migemo--customize-get) :prompt)
                     (consult-migemo-prompt "Search: "))))))

(ert-deftest consult-migemo-test-status-overlay ()
  "The indicator is rendered over the marker and updated in place.
The marker is the first character, so the display text precedes
the prompt."
  (with-temp-buffer
    (insert (consult-migemo-prompt "Search: "))
    (add-text-properties (point-min) (point-max) minibuffer-prompt-properties)
    (let* ((text (buffer-string))
           (consult-migemo-expand t)
           (overlay (consult-migemo--install-status-overlay (point-max))))
      (should (overlayp overlay))
      (should (= (overlay-start overlay) (point-min)))
      (should (= (overlay-end overlay) (1+ (point-min))))
      (should (equal (overlay-get overlay 'display) "[MIGEMO]"))
      (should (equal (buffer-string) text))
      ;; toggling only changes the overlay, never the buffer
      (let ((consult-migemo-expand nil))
        (cl-letf (((symbol-function 'consult-migemo--toggle-key)
                   (lambda () "M-m")))
          (consult-migemo--refresh-prompt)))
      (should (equal (overlay-get overlay 'display) "[M-m for migemo]"))
      (should (equal (buffer-string) text))
      (should (= (buffer-size) (length text))))))

(ert-deftest consult-migemo-test-prefix-overlay ()
  "Consult minibuffers get the indicator prefixed to the prompt.
The overlay is empty and sits at `point-min', so the buffer text
and `minibuffer-prompt-end' are untouched; `before-string' displays
the indicator ahead of the prompt."
  (with-temp-buffer
    (insert "Ripgrep (Project foo): ")
    (add-text-properties (point-min) (point-max) minibuffer-prompt-properties)
    (let* ((text (buffer-string))
           (consult-migemo-expand t)
           (overlay (consult-migemo--install-prefix-overlay)))
      (should (overlayp overlay))
      (should (= (overlay-start overlay) (point-min)))
      (should (= (overlay-end overlay) (point-min)))
      (should (equal (overlay-get overlay 'before-string) "[MIGEMO] "))
      (should-not (overlay-get overlay 'after-string))
      (should (overlay-get overlay 'consult-migemo-prefix))
      (should (equal (buffer-string) text))
      ;; toggle updates only the overlay string
      (let ((consult-migemo-expand nil))
        (cl-letf (((symbol-function 'consult-migemo--toggle-key)
                   (lambda () "M-m")))
          (consult-migemo--refresh-prompt)))
      (should (equal (overlay-get overlay 'before-string) "[M-m for migemo] "))
      (should (equal (buffer-string) text))
      ;; Text inserted before the prompt must not split the indicator
      ;; from `point-min'.
      (let ((inhibit-read-only t))
        (goto-char (point-min))
        (insert "[depth] "))
      (should (= (overlay-start overlay) (point-min)))
      (should (= (overlay-end overlay) (point-min))))))

(ert-deftest consult-migemo-test-prefix-overlay-empty-indicator ()
  "An empty indicator leaves no stray space before the prompt."
  (with-temp-buffer
    (insert "Search: ")
    (let* ((consult-migemo-indicator-on "")
           (consult-migemo-expand t)
           (overlay (consult-migemo--install-prefix-overlay)))
      (should (equal (overlay-get overlay 'before-string) "")))))

(ert-deftest consult-migemo-test-opted-in-p ()
  "The command opts in by customizing `:keymap' with our keymap."
  (cl-letf (((symbol-function 'consult-migemo--customize-get)
             (lambda () (list :keymap consult-migemo-keymap))))
    (should (consult-migemo--opted-in-p)))
  (cl-letf (((symbol-function 'consult-migemo--customize-get)
             (lambda () (list :keymap (make-sparse-keymap)))))
    (should-not (consult-migemo--opted-in-p)))
  (cl-letf (((symbol-function 'consult-migemo--customize-get) #'ignore))
    (should-not (consult-migemo--opted-in-p))))

(ert-deftest consult-migemo-test-consult-minibuffer-p ()
  "A local `minibuffer-default-add-function' marks a Consult minibuffer."
  (with-temp-buffer
    (cl-letf (((symbol-function 'minibufferp) (lambda (&optional _) t)))
      (should-not (consult-migemo--consult-minibuffer-p))
      (setq-local minibuffer-default-add-function #'ignore)
      (should (consult-migemo--consult-minibuffer-p)))))

(ert-deftest consult-migemo-test-install-keymap ()
  "The automatic keymap adds M-m without overriding user bindings."
  (with-temp-buffer
    (consult-migemo--install-keymap)
    (should (eq (lookup-key (current-local-map) (kbd "M-m"))
                #'consult-migemo-toggle)))
  (with-temp-buffer
    (let ((map (make-sparse-keymap)))
      (define-key map (kbd "M-m") #'ignore)
      (use-local-map map)
      (consult-migemo--install-keymap)
      (should (eq (lookup-key (current-local-map) (kbd "M-m")) #'ignore)))))

(ert-deftest consult-migemo-test-setup-prompt-auto ()
  "Consult minibuffers get the indicator and keymap without opt-in.
User-defined wrappers around Consult commands are also Consult
minibuffers, so they are covered by the same detection."
  (with-temp-buffer
    (insert "Ripgrep (Project foo): ")
    (setq-local minibuffer-default-add-function #'ignore)
    (let ((consult-migemo--status-overlay nil)
          (consult-migemo--keymap-installed nil)
          (consult-migemo-expand t))
      (cl-letf (((symbol-function 'minibufferp) (lambda (&optional _) t))
                ((symbol-function 'minibuffer-prompt-end) (lambda () (point-max)))
                ((symbol-function 'consult-migemo--opted-in-p) #'ignore))
        (consult-migemo--setup-prompt))
      (should (overlayp consult-migemo--status-overlay))
      (should (= (overlay-start consult-migemo--status-overlay) (point-min)))
      (should (overlay-get consult-migemo--status-overlay 'consult-migemo-prefix))
      (should (equal (overlay-get consult-migemo--status-overlay 'before-string)
                     "[MIGEMO] "))
      (should (eq (lookup-key (current-local-map) (kbd "M-m"))
                  #'consult-migemo-toggle)))))

(ert-deftest consult-migemo-test-prompt-precedence ()
  "The inline marker wins over the prefixed indicator.
Both render the indicator before the prompt, so a command that
uses `consult-migemo-prompt' looks the same as the automatic one."
  (with-temp-buffer
    (insert (consult-migemo-prompt "Search: "))
    (setq-local minibuffer-default-add-function #'ignore)
    (let ((consult-migemo--status-overlay nil)
          (consult-migemo--keymap-installed nil)
          (consult-migemo-expand t))
      (cl-letf (((symbol-function 'minibufferp) (lambda (&optional _) t))
                ((symbol-function 'minibuffer-prompt-end) (lambda () (point-max))))
        (consult-migemo--setup-prompt))
      (should (equal (overlay-get consult-migemo--status-overlay 'display)
                     "[MIGEMO]"))
      (should-not (overlay-get consult-migemo--status-overlay
                               'consult-migemo-prefix)))))

(ert-deftest consult-migemo-test-status-overlay-absent ()
  "A prompt without a marker gets no overlay."
  (with-temp-buffer
    (insert "Search: ")
    (should-not (consult-migemo--install-status-overlay (point-max)))))

;;;; Integration tests: real cmigemo and ripgrep

(ert-deftest consult-migemo-test-available-p-real ()
  "Real migemo is available on this machine."
  (skip-unless (and (executable-find "cmigemo") (executable-find "rg")))
  (consult-migemo-tests--setup-migemo)
  (let ((consult-migemo--availability-checked nil)
        (consult-migemo--available nil)
        (consult-migemo--warned nil))
    (should (consult-migemo--available-p))))

(ert-deftest consult-migemo-test-romaji-hits-kanji ()
  "Romanized input reaches kanji, as in isearch with migemo."
  (skip-unless (executable-find "cmigemo"))
  (consult-migemo-tests--setup-migemo)
  (let ((consult-migemo--cache (make-hash-table :test #'equal)))
    (let ((re (consult-migemo--expand-component "ichi")))
      (should (stringp re))
      (should-not (equal re "ichi"))
      ;; "ichi" covers 市 and 位置; the literal must not be needed.
      (should (string-match-p re "市川さんから"))
      (should (string-match-p re "スライダーの位置")))))

(ert-deftest consult-migemo-test-pattern-real ()
  "`consult-migemo--pattern' returns a usable Emacs regexp."
  (skip-unless (and (executable-find "cmigemo") (executable-find "rg")))
  (consult-migemo-tests--setup-migemo)
  (let ((re (consult-migemo--pattern "漢字")))
    (should (stringp re))
    (should (consult--valid-regexp-p re))
    (should (string-match-p re "漢字"))
    (should (string-match-p re "漢 字"))))

(ert-deftest consult-migemo-test-pipeline-pcre ()
  "Full compiler pipeline matches kana, kanji and katakana but not romaji."
  (skip-unless (and (executable-find "cmigemo") (executable-find "rg")))
  (consult-migemo-tests--setup-migemo)
  (let* ((consult-migemo-expand t)
         (consult-migemo-min-length 1)
         (consult-migemo--cache (make-hash-table :test #'equal))
         (compiled (consult-migemo-regexp-compiler "かんじ" 'pcre nil))
         (joined (consult--join-regexps (car compiled) 'pcre))
         (lines (consult-migemo-tests--rg-lines
                 joined "漢字\nかんじ\nカンジ\nkanji\n日本\n")))
    (should (member "漢字" lines))
    (should (member "かんじ" lines))
    (should (member "カンジ" lines))
    (should-not (member "kanji" lines))
    (should-not (member "日本" lines))))

(ert-deftest consult-migemo-test-pipeline-multiword ()
  "Two migemo components are combined with a PCRE look-ahead."
  (skip-unless (and (executable-find "cmigemo") (executable-find "rg")))
  (consult-migemo-tests--setup-migemo)
  (let* ((consult-migemo-expand t)
         (consult-migemo-min-length 1)
         (consult-migemo--cache (make-hash-table :test #'equal))
         (regexps (append
                   (car (consult-migemo-regexp-compiler "かんじ" 'pcre nil))
                   (car (consult-migemo-regexp-compiler "日本" 'pcre nil))))
         (joined (consult--join-regexps regexps 'pcre))
         (lines (consult-migemo-tests--rg-lines
                 joined "漢字 日本\n日本\n漢字\n")))
    (should (equal lines '("漢字 日本")))))

(provide 'consult-migemo-tests)
;;; consult-migemo-tests.el ends here
