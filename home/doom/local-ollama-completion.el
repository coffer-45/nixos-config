;;; local-ollama-completion.el -*- lexical-binding: t; -*-

(require 'json)
(require 'subr-x)

(defvar local-ollama-completion-mode)
(defvar local-ollama-completion--server nil)

(defun local-ollama-completion--server-listening-p ()
  (when-let* ((probe (ignore-errors
                      (make-network-process
                       :name "local-ollama-probe" :host "127.0.0.1" :service 11434
                       :noquery t :sentinel #'ignore))))
    (delete-process probe)
    t))

(defun local-ollama-completion--ensure-server ()
  (unless (or (process-live-p local-ollama-completion--server)
              (local-ollama-completion--server-listening-p))
    (let* ((ollama (or (executable-find "ollama") (error "Ollama is not installed")))
           (setpriv (and (eq system-type 'gnu/linux) (executable-find "setpriv")))
           (process-environment (copy-sequence process-environment)))
      (setenv "OLLAMA_HOST" "127.0.0.1:11434")
      (setenv "OLLAMA_KEEP_ALIVE" "1m")
      (setenv "OLLAMA_NO_CLOUD" "1")
      (setq local-ollama-completion--server
            (make-process :name "local-ollama-server"
                          :buffer (get-buffer-create " *local-ollama-server*")
                          ;; On Linux, also stop the server if Emacs is killed.
                          :command (append (when setpriv (list setpriv "--pdeathsig" "TERM"))
                                           (list ollama "serve"))
                          :connection-type 'pipe :noquery t)))))

(defun local-ollama-completion--stop-server ()
  (when (process-live-p local-ollama-completion--server)
    (signal-process local-ollama-completion--server 'SIGTERM)))

(add-hook 'kill-emacs-hook #'local-ollama-completion--stop-server)

(defvar-local local-ollama-completion--timer nil)
(defvar-local local-ollama-completion--request nil)
(defvar-local local-ollama-completion--overlay nil)

(defun local-ollama-completion--clear ()
  (when (timerp local-ollama-completion--timer)
    (cancel-timer local-ollama-completion--timer)
    (setq local-ollama-completion--timer nil))
  (when-let* ((request local-ollama-completion--request))
    (setq local-ollama-completion--request nil)
    (delete-process request))
  (when local-ollama-completion--overlay
    (delete-overlay local-ollama-completion--overlay)
    (setq local-ollama-completion--overlay nil)))

(defun local-ollama-completion--before-command ()
  (unless (eq this-command 'local-ollama-completion-accept)
    (local-ollama-completion--clear)))

(defun local-ollama-completion--eligible-p ()
  (and local-ollama-completion-mode
       buffer-file-name
       (not buffer-read-only)
       (not (or (file-remote-p buffer-file-name)
                (file-remote-p default-directory)))
       (eq (current-buffer) (window-buffer (selected-window)))
       (not (use-region-p))
       (not (active-minibuffer-window))
       (not (bound-and-true-p completion-in-region-mode))
       (or (not (bound-and-true-p evil-local-mode))
           (memq (bound-and-true-p evil-state) '(insert emacs)))))

(defun local-ollama-completion--show (text pos window)
  (unless (or (string-blank-p text)
              ;; Don't propose a verbatim copy of the text already ahead.
              (string= text (buffer-substring-no-properties
                             pos (min (point-max) (+ pos (length text))))))
    (setq local-ollama-completion--overlay (make-overlay pos pos))
    (overlay-put local-ollama-completion--overlay 'window window)
    (overlay-put local-ollama-completion--overlay 'local-ollama-text text)
    (overlay-put local-ollama-completion--overlay 'after-string
                 (propertize text 'face 'shadow))))

(defun local-ollama-completion--payload (pos)
  (let ((prefix (buffer-substring-no-properties (max (point-min) (- pos 4500)) pos))
        (suffix (buffer-substring-no-properties pos (min (point-max) (+ pos 1500)))))
    (json-serialize
     `((model . "qwen2.5-coder:1.5b")
       (prompt . ,(concat "<|fim_prefix|>" prefix "<|fim_suffix|>" suffix "<|fim_middle|>"))
       (raw . t) (stream . :false) (keep_alive . "1m")
       (options . ((num_ctx . 4096) (num_predict . 48) (temperature . 0)
                   (stop . ["<|endoftext|>" "<|im_end|>" "<|fim_prefix|>"
                            "<|fim_suffix|>" "<|fim_middle|>" "<|fim_pad|>"])))))))

(defun local-ollama-completion--finish (process buffer output pos tick window manual)
  (when (memq (process-status process) '(exit signal failed))
    (unwind-protect
        (when (buffer-live-p buffer)
          (with-current-buffer buffer
            (when (eq process local-ollama-completion--request)
              (setq local-ollama-completion--request nil)
              (when (and (local-ollama-completion--eligible-p)
                         (eq window (selected-window))
                         (= pos (point)) (= tick (buffer-chars-modified-tick)))
                (if (zerop (process-exit-status process))
                    (let ((text (with-current-buffer output
                                  (goto-char (point-min))
                                  (ignore-errors
                                    (alist-get 'response (json-parse-buffer :object-type 'alist))))))
                      (when (stringp text)
                        (local-ollama-completion--show text pos window)))
                  (when manual
                    (message "Ollama completion failed (curl %s)"
                             (process-exit-status process))))))))
      (when (buffer-live-p output) (kill-buffer output)))))

(defun local-ollama-completion--request (buffer &optional manual)
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq local-ollama-completion--timer nil)
      (when-let* (((local-ollama-completion--eligible-p))
                  (curl (executable-find "curl")))
        (let ((pos (point))
              (tick (buffer-chars-modified-tick))
              (window (selected-window))
              (output (generate-new-buffer " *local-ollama-completion*"))
              (default-directory temporary-file-directory))
          (condition-case err
              (progn
                (local-ollama-completion--ensure-server)
                (let ((request
                       (make-process
                        :name "local-ollama-completion" :buffer output
                        :command (list curl "--noproxy" "*" "--silent" "--fail"
                                       "--connect-timeout" "1" "--max-time" "15"
                                       "--retry" "2" "--retry-connrefused" "--retry-delay" "1"
                                       "-H" "Content-Type: application/json"
                                       "--data-binary" "@-" "http://127.0.0.1:11434/api/generate")
                        :connection-type 'pipe :coding 'utf-8-unix :noquery t
                        :sentinel (lambda (process _event)
                                    (local-ollama-completion--finish
                                     process buffer output pos tick window manual)))))
                  (setq local-ollama-completion--request request)
                  (process-send-string request (local-ollama-completion--payload pos))
                  (process-send-eof request)))
            (error
             (local-ollama-completion--clear)
             (when (buffer-live-p output) (kill-buffer output))
             (when manual (message "Ollama completion: %s" (error-message-string err))))))))))

(defun local-ollama-completion--after-change (&rest _)
  (local-ollama-completion--clear)
  (setq local-ollama-completion--timer
        (run-with-idle-timer 0.45 nil #'local-ollama-completion--request (current-buffer))))

(defun local-ollama-completion-now ()
  "Request a local inline completion immediately in the current code buffer."
  (interactive)
  (unless (local-ollama-completion--eligible-p)
    (user-error "Open a local code file and enter insert state"))
  (unless (executable-find "curl") (user-error "curl is not available"))
  (local-ollama-completion--clear)
  (local-ollama-completion--request (current-buffer) t))

(defun local-ollama-completion-accept ()
  "Insert the current ghost text."
  (interactive)
  (when-let* ((overlay local-ollama-completion--overlay)
              ((equal (point) (overlay-start overlay)))
              (text (overlay-get overlay 'local-ollama-text)))
    (local-ollama-completion--clear)
    (insert text)
    (local-ollama-completion--clear)))

(defvar local-ollama-completion-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "M-<right>")
                '(menu-item "Accept Ollama completion" local-ollama-completion-accept
                  :filter (lambda (command)
                            (when local-ollama-completion--overlay command))))
    map))

(define-minor-mode local-ollama-completion-mode
  "Show local Qwen code completions without changing ordinary completion."
  :lighter ""
  (if local-ollama-completion-mode
      (progn
        (add-hook 'after-change-functions #'local-ollama-completion--after-change nil t)
        (add-hook 'pre-command-hook #'local-ollama-completion--before-command nil t)
        (add-hook 'kill-buffer-hook #'local-ollama-completion--clear nil t)
        (add-hook 'change-major-mode-hook #'local-ollama-completion--clear nil t))
    (remove-hook 'after-change-functions #'local-ollama-completion--after-change t)
    (remove-hook 'pre-command-hook #'local-ollama-completion--before-command t)
    (remove-hook 'kill-buffer-hook #'local-ollama-completion--clear t)
    (remove-hook 'change-major-mode-hook #'local-ollama-completion--clear t)
    (local-ollama-completion--clear)))

(add-hook 'prog-mode-hook #'local-ollama-completion-mode)

(provide 'local-ollama-completion)
