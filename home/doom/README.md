# Doom Emacs setup

The NixOS Home Manager configuration links this directory to `~/.config/doom`.
Doom core lives in `~/.config/emacs`; it is updated separately with `doom upgrade`.
After changing `init.el` or `packages.el`, run `~/.config/emacs/bin/doom sync`.

On a fresh machine, activate Home Manager, then install Doom core and its
packages:

```sh
git clone --recurse-submodules https://github.com/doomemacs/core ~/.config/emacs
~/.config/emacs/bin/doom install --no-env
```

Included from the VS Code setup:

- C/C++: `clangd`, CMake, Make, GDB, and LLDB DAP.
- Python: Eglot with Pyright and Debugpy; project virtual environments remain project owned.
- Java: Eclipse JDT LS with the Java Debug Server bundle, Maven, and Gradle.
- Rust: rust-analyzer, Cargo, and LLDB DAP.
- Local AI completion: `qwen2.5-coder:1.5b` via Ollama on `127.0.0.1:11434`.
  In a local code file, type in Evil insert state and pause for a suggestion;
  accept with `M-<right>`, or request one with `M-x local-ollama-completion-now`.
  `M-x local-ollama-completion-mode` toggles it for the current buffer. Emacs
  starts Ollama on the first request if no server is listening, and stops the
  server it started when Emacs exits. Ollama unloads the model after 1 minute
  without requests.
- Nix, Markdown, YAML, Dockerfiles: modes, language servers and lint tools.
- Typst: `typst-ts-mode` and Tinymist; Tinymist exports PDF on save. Use
  `SPC m v` in a Typst buffer to open the generated PDF in Zathura.
- Opening a local PDF from Emacs, Treemacs, or Dired launches Zathura.
- Git: Magit; projects and file tree: Doom's project tools and Treemacs.
- Ghostel: Nix-built terminal with Kitty graphics and project terminals.
  `SPC o t` opens a terminal, `SPC o T` creates another, `SPC o g` searches
  all terminals (Consult), and `SPC o [` / `SPC o ]` cycle through them.
  `SPC p t` opens a project-root terminal, `SPC p T` creates another, and
  `SPC p g` searches project terminals. Evil-ghostel starts in insert state;
  `Esc` enters normal state except inside fullscreen apps, where it reaches the
  app. `C-c ESC` forces normal state; `i` returns to terminal input.
- Yazi: `SPC o y` opens a project-local file manager in Ghostel. Image previews
  require a graphical Emacs frame. Dired is still available; Yazi's own `y`/`x`/`p`
  handle copy/cut/paste. Press `q` to quit Yazi; Ghostel closes its buffer when
  Yazi exits (if `q` is intercepted by Evil, press `i` first).
  To open selected files in the current Emacs instance,
  run an Emacs server (`M-x server-start`) and use `emacsclient -n` as a Yazi
  opener; this is not enabled globally by default.
- OpenCode and Codex remain installed as CLI tools; start them from a Ghostel
  terminal. `SPC p t` starts the shell at the project root. In OpenCode,
  `Ctrl+Space` is its leader key; its CLI settings live in
  `~/.config/opencode/cli.json`.

The VS Code extension packs, theme pack, language pack, Dependi panel, Codex
audio integration, and Dev Containers UI have no direct Emacs equivalent here.
Docker handles container commands and TRAMP opens remote files. Dape uses the
installed debug adapters; launch arguments are chosen per project.
