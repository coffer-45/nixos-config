;;; local-llama-completion.el -*- lexical-binding: t; -*-

(require 'json)
(require 'subr-x)

(defvar local-llama-completion-mode)
(defvar local-llama-completion--server nil)
(defconst local-llama-completion--port 8080)
(defcustom local-llama-completion-model-file
  (expand-file-name "llama.cpp/models/qwen2.5-coder-1.5b-q4_k_m.gguf"
                    (or (getenv "XDG_DATA_HOME") "~/.local/share"))
  "GGUF model used for local code completion."
  :type 'file
  :group 'completion)

(defun local-llama-completion--server-listening-p ()
  (when-let* ((probe (ignore-errors
                      (make-network-process
                       :name "local-llama-probe" :host "127.0.0.1"
                       :service local-llama-completion--port
                       :noquery t :sentinel #'ignore))))
    (delete-process probe)
    t))

(defun local-llama-completion--ensure-server ()
  (unless (or (process-live-p local-llama-completion--server)
              (local-llama-completion--server-listening-p))
    (let* ((profile-bin (expand-file-name "~/.nix-profile/bin/llama-server"))
           (server (or (executable-find "llama-server")
                       (and (file-executable-p profile-bin) profile-bin)
                       (error "llama-server is not installed")))
           (setpriv (and (eq system-type 'gnu/linux) (executable-find "setpriv")))
           (model (expand-file-name local-llama-completion-model-file)))
      (unless (file-readable-p model)
        (error "Cannot read GGUF model: %s" model))
      (setq local-llama-completion--server
            (make-process :name "local-llama-server"
                          :buffer (get-buffer-create " *local-llama-server*")
                          ;; On Linux, also stop the server if Emacs is killed.
                          :command (append (when setpriv (list setpriv "--pdeathsig" "TERM"))
                                           (list server "--model" model "--host" "127.0.0.1"
                                                 "--port" (number-to-string local-llama-completion--port)
                                                 "--ctx-size" "4096" "--parallel" "1"
                                                 "--sleep-idle-seconds" "60"))
                          :connection-type 'pipe :noquery t)))))

(defun local-llama-completion--stop-server ()
  (when (process-live-p local-llama-completion--server)
    (signal-process local-llama-completion--server 'SIGTERM)))

(add-hook 'kill-emacs-hook #'local-llama-completion--stop-server)

(defvar-local local-llama-completion--timer nil)
(defvar-local local-llama-completion--request nil)
(defvar-local local-llama-completion--overlay nil)

(defun local-llama-completion--clear ()
  (when (timerp local-llama-completion--timer)
    (cancel-timer local-llama-completion--timer)
    (setq local-llama-completion--timer nil))
  (when-let* ((request local-llama-completion--request))
    (setq local-llama-completion--request nil)
    (delete-process request))
  (when local-llama-completion--overlay
    (delete-overlay local-llama-completion--overlay)
    (setq local-llama-completion--overlay nil)))

(defun local-llama-completion--before-command ()
  (unless (eq this-command 'local-llama-completion-accept)
    (local-llama-completion--clear)))

(defun local-llama-completion--eligible-p ()
  (and local-llama-completion-mode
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

(defun local-llama-completion--show (text pos window)
  (unless (or (string-blank-p text)
              ;; Don't propose a verbatim copy of the text already ahead.
              (string= text (buffer-substring-no-properties
                             pos (min (point-max) (+ pos (length text))))))
    (setq local-llama-completion--overlay (make-overlay pos pos))
    (overlay-put local-llama-completion--overlay 'window window)
    (overlay-put local-llama-completion--overlay 'local-llama-text text)
    (overlay-put local-llama-completion--overlay 'after-string
                 (propertize text 'face 'shadow))))

(defun local-llama-completion--payload (pos)
  (let ((prefix (buffer-substring-no-properties (max (point-min) (- pos 4500)) pos))
        (suffix (buffer-substring-no-properties pos (min (point-max) (+ pos 1500)))))
    (json-serialize
     `((input_prefix . ,prefix) (input_suffix . ,suffix)
       (stream . :false) (n_predict . 48) (temperature . 0)
       (stop . ["<|endoftext|>" "<|im_end|>" "<|fim_prefix|>"
                "<|fim_suffix|>" "<|fim_middle|>" "<|fim_pad|>"])))))

(defun local-llama-completion--finish (process buffer output pos tick window manual)
  (when (memq (process-status process) '(exit signal failed))
    (unwind-protect
        (when (buffer-live-p buffer)
          (with-current-buffer buffer
            (when (eq process local-llama-completion--request)
              (setq local-llama-completion--request nil)
              (when (and (local-llama-completion--eligible-p)
                         (eq window (selected-window))
                         (= pos (point)) (= tick (buffer-chars-modified-tick)))
                (if (zerop (process-exit-status process))
                    (let ((text (with-current-buffer output
                                  (goto-char (point-min))
                                  (ignore-errors
                                    (alist-get 'content (json-parse-buffer :object-type 'alist))))))
                      (when (stringp text)
                        (local-llama-completion--show text pos window)))
                  (when manual
                    (message "llama.cpp completion failed (curl %s)"
                             (process-exit-status process))))))))
      (when (buffer-live-p output) (kill-buffer output)))))

(defun local-llama-completion--request (buffer &optional manual)
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq local-llama-completion--timer nil)
      (when-let* (((local-llama-completion--eligible-p))
                  (curl (executable-find "curl")))
        (let ((pos (point))
              (tick (buffer-chars-modified-tick))
              (window (selected-window))
              (output (generate-new-buffer " *local-llama-completion*"))
              (default-directory temporary-file-directory))
          (condition-case err
              (progn
                (local-llama-completion--ensure-server)
                (let ((request
                       (make-process
                        :name "local-llama-completion" :buffer output
                        :command (list curl "--noproxy" "*" "--silent" "--fail"
                                       "--connect-timeout" "1" "--max-time" "15"
                                       "--retry" "10" "--retry-connrefused" "--retry-delay" "1"
                                       "-H" "Content-Type: application/json"
                                       "--data-binary" "@-"
                                       (format "http://127.0.0.1:%d/infill"
                                               local-llama-completion--port))
                        :connection-type 'pipe :coding 'utf-8-unix :noquery t
                        :sentinel (lambda (process _event)
                                    (local-llama-completion--finish
                                     process buffer output pos tick window manual)))))
                  (setq local-llama-completion--request request)
                  (process-send-string request (local-llama-completion--payload pos))
                  (process-send-eof request)))
            (error
             (local-llama-completion--clear)
             (when (buffer-live-p output) (kill-buffer output))
             (when manual (message "llama.cpp completion: %s" (error-message-string err))))))))))

(defun local-llama-completion--after-change (&rest _)
  (local-llama-completion--clear)
  (setq local-llama-completion--timer
        (run-with-idle-timer 0.45 nil #'local-llama-completion--request (current-buffer))))

(defun local-llama-completion-now ()
  "Request a local inline completion immediately in the current code buffer."
  (interactive)
  (unless (local-llama-completion--eligible-p)
    (user-error "Open a local code file and enter insert state"))
  (unless (executable-find "curl") (user-error "curl is not available"))
  (local-llama-completion--clear)
  (local-llama-completion--request (current-buffer) t))

(defun local-llama-completion-accept ()
  "Insert the current ghost text."
  (interactive)
  (when-let* ((overlay local-llama-completion--overlay)
              ((equal (point) (overlay-start overlay)))
              (text (overlay-get overlay 'local-llama-text)))
    (local-llama-completion--clear)
    (insert text)
    (local-llama-completion--clear)))

(defvar local-llama-completion-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "M-<right>")
                '(menu-item "Accept llama.cpp completion" local-llama-completion-accept
                  :filter (lambda (command)
                            (when local-llama-completion--overlay command))))
    map))

(define-minor-mode local-llama-completion-mode
  "Show local Qwen code completions without changing ordinary completion."
  :lighter ""
  (if local-llama-completion-mode
      (progn
        (add-hook 'after-change-functions #'local-llama-completion--after-change nil t)
        (add-hook 'pre-command-hook #'local-llama-completion--before-command nil t)
        (add-hook 'kill-buffer-hook #'local-llama-completion--clear nil t)
        (add-hook 'change-major-mode-hook #'local-llama-completion--clear nil t))
    (remove-hook 'after-change-functions #'local-llama-completion--after-change t)
    (remove-hook 'pre-command-hook #'local-llama-completion--before-command t)
    (remove-hook 'kill-buffer-hook #'local-llama-completion--clear t)
    (remove-hook 'change-major-mode-hook #'local-llama-completion--clear t)
    (local-llama-completion--clear)))

(add-hook 'prog-mode-hook #'local-llama-completion-mode)

(provide 'local-llama-completion)
