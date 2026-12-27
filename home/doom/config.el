;;; config.el -*- lexical-binding: t; -*-

(setq doom-theme 'doom-one
      display-line-numbers-type 'relative
      shell-file-name (executable-find "bash"))

(load! "local-ollama-completion")

;; Keep text opaque while making the background 70% opaque.
(setf (alist-get 'alpha-background default-frame-alist) 70)
(dolist (frame (frame-list))
  (when (display-graphic-p frame)
    (set-frame-parameter frame 'alpha-background 70)))

;; Ghostel and its Consult/Evil extensions come from Home Manager, not Doom.
(dolist (package '("doom-ghostel" "doom-consult-ghostel" "doom-evil-ghostel"))
  (add-to-list 'load-path (expand-file-name package "~/.local/share") t))

;; Never download or build a second copy of the Nix-provided native module.
(setq ghostel-module-auto-install nil)
(autoload 'ghostel "ghostel" nil t)
(autoload 'ghostel-new "ghostel" nil t)
(autoload 'ghostel-project "ghostel-project" nil t)
(autoload 'ghostel-project-new "ghostel-project" nil t)
(autoload 'consult-ghostel "consult-ghostel" nil t)
(autoload 'consult-ghostel-project "consult-ghostel" nil t)
(autoload 'ghostel-next "ghostel" nil t)
(autoload 'ghostel-previous "ghostel" nil t)
(autoload 'evil-ghostel-mode "evil-ghostel" nil t)

(after! ghostel
  (setq ghostel-shell (or (executable-find "fish") (getenv "SHELL")))
  (add-hook 'ghostel-mode-hook #'evil-ghostel-mode))

(after! consult
  (require 'consult-ghostel)
  (consult-ghostel-mode 1))

;; The user Home Manager generation is available before a full NixOS rebuild.
;; Expose its tools to GUI Emacs and all language servers.
(let ((bin (expand-file-name "~/.local/state/nix/profiles/home-manager/home-path/bin")))
  (when (file-directory-p bin)
    (add-to-list 'exec-path bin)
    (setenv "PATH" (concat bin path-separator (getenv "PATH")))))

(map! :leader
      :desc "Ghostel terminal" "o t" #'ghostel
      :desc "New Ghostel terminal" "o T" #'ghostel-new
      :desc "Find Ghostel terminal" "o g" #'consult-ghostel
      :desc "Next Ghostel terminal" "o ]" #'ghostel-next
      :desc "Previous Ghostel terminal" "o [" #'ghostel-previous
      :desc "Project Ghostel terminal" "p t" #'ghostel-project
      :desc "New project Ghostel terminal" "p T" #'ghostel-project-new
      :desc "Find project Ghostel terminal" "p g" #'consult-ghostel-project)

(defun andrey/open-yazi ()
  "Open Yazi in a dedicated Ghostel buffer at the project root."
  (interactive)
  (require 'ghostel)
  (let* ((program (or (executable-find "yazi")
                      (user-error "Yazi is not installed")))
         (directory (or (doom-project-root) default-directory))
         (name (format "*yazi: %s*" (directory-file-name directory)))
         (buffer (get-buffer name)))
    (when (file-remote-p directory)
      (user-error "Yazi requires a local directory"))
    (if (and buffer (process-live-p (get-buffer-process buffer)))
        (pop-to-buffer buffer)
      ;; Preserve the old buffer's contents if its Yazi process has exited.
      (let ((default-directory directory)
            (buffer (generate-new-buffer name)))
        (pop-to-buffer buffer)
        (ghostel-exec buffer program)))))

(map! :leader :desc "Yazi in Ghostel" "o y" #'andrey/open-yazi)

(after! plantuml-mode
  (when-let* ((plantuml (executable-find "plantuml"))
              (jar (expand-file-name "../lib/plantuml.jar"
                                     (file-name-directory (file-truename plantuml)))))
    (setq plantuml-default-exec-mode 'executable
          plantuml-jar-path jar)))

;; Home Manager links the Typst grammar to this XDG data directory.
(add-to-list 'treesit-extra-load-path
             (expand-file-name "doom-typst-grammar"
                               (or (getenv "XDG_DATA_HOME")
                                   (expand-file-name "~/.local/share"))))

(use-package! typst-ts-mode
  :mode ("\\.typ\\'" . typst-ts-mode)
  :hook (typst-ts-mode . eglot-ensure))

(after! eglot
  ;; Eglot reads workspace settings from the project root, so a buffer-local
  ;; setting in typst-ts-mode-hook would not reach Tinymist.
  (setq-default eglot-workspace-configuration
                (lambda (server)
                  (when (memq 'typst-ts-mode (eglot--major-modes server))
                    '(:exportPdf "onSave"
                      :outputPath "$root/$dir/$name"))))
  ;; Emacs' built-in Nix choices omit nil, the server installed by NixOS.
  (add-to-list 'eglot-server-programs '(nix-mode . ("nil")))
  (add-to-list 'eglot-server-programs '(typst-ts-mode . ("tinymist")))
  (let ((jar (expand-file-name "~/.local/share/doom-java-debug/plugin.jar")))
    (when (file-exists-p jar)
      (add-to-list 'eglot-server-programs
                   `((java-mode java-ts-mode) .
                     ("jdtls" :initializationOptions (:bundles [,jar])))))))

;; Doom's Java module currently attaches LSP only for lsp-mode.
(add-hook 'java-mode-local-vars-hook #'lsp! 'append)

(defun andrey/open-pdf-in-zathura (pdf)
  "Open PDF in Zathura."
  (let ((zathura (or (executable-find "zathura")
                     (user-error "Zathura is not available"))))
    (start-process "zathura-pdf" nil zathura (expand-file-name pdf))))

(defun andrey/find-file-with-zathura (original filename &rest args)
  "Send local PDF files opened with ORIGINAL to Zathura."
  (if (and (stringp filename)
           (string-match-p "\\.pdf\\'" (downcase filename))
           (not (file-remote-p filename))
           (file-regular-p filename))
      (progn
        (andrey/open-pdf-in-zathura filename)
        (current-buffer))
    (apply original filename args)))

;; This also covers Treemacs and Dired, which open files through find-file.
(dolist (command '(find-file find-file-other-window find-file-other-frame))
  (advice-add command :around #'andrey/find-file-with-zathura))

(defun andrey/typst-view-pdf ()
  "Open the PDF for the current Typst file in Zathura."
  (interactive)
  (unless (and buffer-file-name (derived-mode-p 'typst-ts-mode))
    (user-error "Open a Typst file first"))
  (let ((pdf (concat (file-name-sans-extension buffer-file-name) ".pdf")))
    (unless (file-exists-p pdf)
      (user-error "No PDF yet: save the Typst file first"))
    (andrey/open-pdf-in-zathura pdf)))

(after! typst-ts-mode
  (map! :map typst-ts-mode-map
        :localleader
        :desc "View PDF in Zathura" "v" #'andrey/typst-view-pdf))
