;;; ai.el --- AI coding assistants and agent shells  -*- lexical-binding: t; -*-

(use-package claude-code
  :straight (:type git :host github :repo "stevemolitor/claude-code.el" :branch "main" :depth 1 :files ("*.el" (:exclude "images/*")))
  :bind
  ("C-c c" . claude-code-transient)
  :custom
  (claude-code-toggle-auto-select t)
  (claude-code-terminal-backend 'ghostel))

(defun silex/ai-code-attention (buffer)
  "Return the attention state of the AI session in BUFFER: `waiting', `done' or nil."
  (when-let* ((session (ai-code-session-get buffer)))
    (plist-get (ai-code-session-metadata session) :attention)))

(defun silex/ai-code-next-session (sessions)
  "Return the session after the current buffer in SESSIONS, sorted by name.
The order wraps around.  Outside a session, return the most recently
used one, the first of SESSIONS."
  (let* ((sorted (sort (copy-sequence sessions)
                       (lambda (a b) (string< (buffer-name a) (buffer-name b)))))
         (current (memq (current-buffer) sorted)))
    (if current
        (or (cadr current) (car sorted))
      (car sessions))))

(defun silex/ai-code-jump-to-session ()
  "Go to the AI session that needs me, else to the next one by name.
A session waiting for input comes first, then one that finished while
hidden.  Otherwise rotate through the sessions in name order; outside a
session, go to the most recently used one."
  (interactive)
  (let* ((sessions (and (fboundp 'ai-code-backends-infra-session-buffers)
                        ;; buffer-list order, so the most recently used first
                        (ai-code-backends-infra-session-buffers)))
         (others (remq (current-buffer) sessions))
         (target (or (seq-find (lambda (buffer) (eq (silex/ai-code-attention buffer) 'waiting))
                               others)
                     (seq-find (lambda (buffer) (eq (silex/ai-code-attention buffer) 'done))
                               others)
                     ;; nil when the current session is the only one
                     (let ((next (silex/ai-code-next-session sessions)))
                       (unless (eq next (current-buffer)) next)))))
    (unless target
      (user-error "No other AI session"))
    (let ((state (silex/ai-code-attention target)))
      (message "→ %s%s" (buffer-name target) (if state (format " (%s)" state) "")))
    (if-let* ((window (get-buffer-window target)))
        (select-window window)
      (switch-to-buffer target))))

;; C-, C-, through the leader. Bound in the evil state maps too, so it wins
;; over org-insert-structure-template, which org binds to C-c C-,.
(keymap-global-set "C-c C-," #'silex/ai-code-jump-to-session)
(with-eval-after-load 'evil
  (evil-define-key '(normal insert visual motion emacs) 'global
    (kbd "C-c C-,") #'silex/ai-code-jump-to-session))

(use-package ai-code
  :straight (:host github :repo "tninja/ai-code-interface.el")
  :bind
  ("C-c a" . ai-code-menu)
  :custom
  (ai-code-backends-infra-terminal-backend 'ghostel)
  (ai-code-backends-infra-use-side-window nil)
  (ai-code-backends-infra-window-side 'bottom)
  (ai-code-backends-infra-idle-delay 2.0)
  (ai-code-notifications-enabled t)
  (ai-code-mcp-debug-tools-enabled nil)
  (ai-code-mcp-agent-enabled-backends '())
  (ai-code-onboarding-auto-show nil)
  :config
  (ai-code-set-backend 'claude-code)
  ;; Clears a session's waiting or done mark once it is shown, so
  ;; silex/ai-code-jump-to-session does not return to a session already read.
  (ai-code-session-attention-mode 1)
  (ai-code-prompt-filepath-completion-mode -1))

;; ai-code scrolls tall Ghostel image previews with ultra-scroll by remapping
;; `pixel-scroll-precision', so it needs `pixel-scroll-precision-mode' (mouse.el)
;; and not `ultra-scroll-mode'.
(use-package ultra-scroll
  :straight (:host github :repo "jdtsmith/ultra-scroll"))

(defun silex/agent-shell-toggle-project ()
  "Toggle the current project's agent shell without DWIM context capture."
  (interactive)
  (let* ((default-directory (or (projectile-project-root) default-directory))
          (project-shell (seq-first (agent-shell-project-buffers)))
          (shell-buffer
            (or project-shell
              (agent-shell--start
                :config (or (seq-find (lambda (config)
                                        (eq (map-elt config :identifier) 'codex))
                                      agent-shell-agent-configs)
                            (error "No Codex agent config found"))
                :no-focus t
                :new-session t
                :session-strategy agent-shell-session-strategy))))
    (if-let* ((window (get-buffer-window shell-buffer)))
      (if (and (> (count-windows) 1)
            (not (bound-and-true-p transient--prefix)))
        (delete-window window)
        (switch-to-prev-buffer))
      (if agent-shell-prefer-viewport-interaction
        (agent-shell-viewport--show-buffer :shell-buffer shell-buffer)
        (agent-shell--display-buffer shell-buffer)))))

(defun silex/agent-shell-emacs-directory-subdir (subdir)
  (let* ((cwd (string-remove-suffix "/" (agent-shell-cwd)))
          (sanitized (replace-regexp-in-string "/" "-" (string-remove-prefix "/" cwd))))
    (expand-file-name subdir (locate-user-emacs-file (concat "agent-shell/" sanitized)))))

(use-package agent-shell
  :ensure t
  :ensure-system-package
  (codex-acp . "npm install -g @zed-industries/codex-acp")
  :bind
  ("C-c x" . silex/agent-shell-toggle-project)
  :config
  (setopt agent-shell-dot-subdir-function #'silex/agent-shell-emacs-directory-subdir))

;; Code completion from a local model: qwen2.5-coder run by ollama, on the CPU.
;; A suggestion takes about 1.7 s there, too slow to show as I type, so it
;; shows only when asked for with M-i.

(defun silex/minuet-fim-prompt (context)
  "Return the text before point from CONTEXT, from a start that rarely moves.
The start steps forward 3000 characters at a time, at a line start.
While I type, ollama then reuses the prompt it read for the last
suggestion; a start that moved with point makes it read the whole
prompt again, about 10 s on this CPU."
  (let* ((before (plist-get context :before-cursor))
         (step 3000)
         (start (* step (max 0 (/ (- (length before) step) step))))
         (line (and (> start 0) (string-search "\n" before start))))
    (format "%s\n%s"
            (plist-get context :language-and-tab)
            (substring before (if line (1+ line) start)))))

(defun silex/minuet-fim-suffix (context)
  "Return at most the first 300 characters after point from CONTEXT.
Ollama reads the text after point again for every suggestion, so
each character there adds to the wait."
  (let ((after (plist-get context :after-cursor)))
    (substring after 0 (min 300 (length after)))))

(use-package minuet
  :bind
  ("M-i" . minuet-show-suggestion)
  (:map minuet-active-mode-map
        ("M-a" . minuet-accept-suggestion-line)
        ("M-A" . minuet-accept-suggestion)
        ("M-e" . minuet-dismiss-suggestion))
  :custom
  (minuet-provider 'openai-fim-compatible)
  ;; For a FIM model, each completion is a request of its own.
  (minuet-n-completions 1)
  ;; Hand the whole buffer to the template functions above, which cut it.
  (minuet-context-window 1000000)
  ;; The first suggestion in a buffer reads the prompt from scratch.
  (minuet-request-timeout 20)
  :config
  (plist-put minuet-openai-fim-compatible-options :name "Ollama")
  (plist-put minuet-openai-fim-compatible-options :end-point "http://localhost:11434/v1/completions")
  (plist-put minuet-openai-fim-compatible-options :model "qwen2.5-coder:1.5b-base")
  ;; Ollama needs no key, but minuet sends one.
  (plist-put minuet-openai-fim-compatible-options :api-key (lambda () "ollama"))
  (plist-put minuet-openai-fim-compatible-options :template
             '(:prompt silex/minuet-fim-prompt :suffix silex/minuet-fim-suffix))
  (minuet-set-optional-options minuet-openai-fim-compatible-options :max_tokens 32)
  (minuet-set-optional-options minuet-openai-fim-compatible-options :stop ["\n\n"]))
