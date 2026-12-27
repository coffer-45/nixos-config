{ pkgs, ... }:

let
  # Match the PGTK Emacs used by Doom; Ghostel's native module is built for it.
  emacsPackages = pkgs.emacsPackagesFor pkgs.emacs-pgtk;
  ghostel = emacsPackages.ghostel;
  consultGhostel = emacsPackages.consult-ghostel;
  evilGhostel = emacsPackages.evil-ghostel;
in
{
  home.packages = [ pkgs.yazi ]; # Visual file manager; Dired remains available.

  # Doom manages its own Elisp packages. Expose these Nix-built packages on
  # separate load paths instead of also installing them through Doom/straight.
  xdg.dataFile."doom-ghostel".source =
    "${ghostel}/share/emacs/site-lisp/elpa/ghostel-${ghostel.version}";
  xdg.dataFile."doom-consult-ghostel".source =
    "${consultGhostel}/share/emacs/site-lisp/elpa/consult-ghostel-${consultGhostel.version}";
  xdg.dataFile."doom-evil-ghostel".source =
    "${evilGhostel}/share/emacs/site-lisp/elpa/evil-ghostel-${evilGhostel.version}";
}
