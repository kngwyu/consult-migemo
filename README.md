# consult-migemo

[![CI](https://github.com/kngwyu/consult-migemo/actions/workflows/ci.yml/badge.svg)](https://github.com/kngwyu/consult-migemo/actions/workflows/ci.yml)

A set of dispatch functions to use [migemo](https://github.com/emacs-jp/migemo) with [consult](https://github.com/minad/consult) smoothly.

Requires migemo command (e.g., [cmigemo](https://github.com/koron/cmigemo)) installed on the machine.

## Install and configuration

With [use-package](https://jwiegley.github.io/use-package/) and [straight](https://github.com/radian-software/straight.el):

```
(use-package consult-migemo
  :straight (:type git :host github :repo "kngwyu/consult-migemo")
  :after (consult orderless)
  :custom
  ;; If it's t migemo is on by default without manually turning it on
  ;; (consult-migemo-expand t)

  ;; Indicator shown before the prompt while migemo expansion is on.
  ;; Empty string hides it.
  ;; (consult-migemo-indicator-on "[MIGEMO]")

  ;; Indicator shown before the prompt while migemo expansion is off.
  ;; `%s' is replaced by the key bound to `consult-migemo-toggle'.
  ;; (consult-migemo-indicator-off "[%s for migemo]")
  ;; on/off key
  ;; (consult-migemo-toggle-key "M-m")
  :config
  ;; Enables migemo expansion for Consult commands.
  ;; Also installs `M-m' (`consult-migemo-toggle') and the indicator
  ;; in every Consult minibuffer automatically.
  (consult-migemo-mode 1)

  ;; Optional: bindings for commands not using `consult-migemo-mode',
  ;; or for your own convenience.
  :bind
  ("M-s r" . consult-migemo-ripgrep))
```

The default black list includes some common build cache and build directories. Check the source for that.

## Similar Packages

- [ivy-migemo](https://github.com/ROCKTAKEY/ivy-migemo)

## LICENSE

GPL 3.0
