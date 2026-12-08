{
  description = "Document authoring environment: pinned Quarto, Typst + Nix fonts, minimal TeX Live, Pandoc";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    # Pin Quarto to a verified commit to avoid upstream Quarto/Pandoc mismatches.
    # Clear `.quarto/` if switching Quarto versions on an existing checkout.
    nixpkgs-quarto.url = "github:NixOS/nixpkgs/b3da656039dc7a6240f27b2ef8cc6a3ef3bccae7";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = { self, nixpkgs, nixpkgs-quarto, flake-utils }:
    flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = import nixpkgs { inherit system; };
        pkgsQuarto = import nixpkgs-quarto { inherit system; };

        # Minimal TeX Live bundle instead of multi-GB scheme-full
        tex = pkgs.texlive.combine {
          inherit (pkgs.texlive)
            scheme-small
            fancyhdr
            geometry
            fontspec
            booktabs
            ;
        };
      in
      {
        devShells.default = pkgs.mkShell {
          name = "quarto-typst-docs";

          packages = [
            pkgsQuarto.quarto
            pkgs.pandoc
            pkgs.typst
            pkgs.libertine
            tex
            pkgs.poppler-utils # pdftotext, pdfinfo, pdftoppm

            # Search & structured data helpers
            pkgs.git
            pkgs.gh
            pkgs.ripgrep
            pkgs.fd
            pkgs.jq
            pkgs.yq-go
            pkgs.tmux
          ];

          shellHook = ''
            if ! id -un >/dev/null 2>&1; then
              _nn_dir=$(mktemp -d "''${TMPDIR:-/tmp}/nix-name-XXXXXX")
              _nn_name=$(logname 2>/dev/null || printf '%s' "''${USER:-nixuser}")
              _nn_name=$(printf '%s' "$_nn_name" | tr -cd 'A-Za-z0-9._-')
              [ -n "$_nn_name" ] || _nn_name="nixuser"
              printf '#!/bin/sh\nprintf "%%s\\n" "%s"\n' "$_nn_name" > "$_nn_dir/whoami"
              chmod 0700 "$_nn_dir"
              chmod +x "$_nn_dir/whoami"
              export PATH="$_nn_dir:''${PATH}"
              export USER="$_nn_name"
              export LOGNAME="$_nn_name"
              export PS1="$_nn_name@\h:\w\\$ "
              unset _nn_dir _nn_name
            fi
            export LANG=C.UTF-8
            export LC_ALL=C.UTF-8

            # Expose Nix-managed fonts to Typst
            export TYPST_FONT_PATHS="${pkgs.libertine}/share/fonts/opentype/public"

            # Avoid dead VS Code / Positron Remote-SSH git askpass sockets
            unset GIT_ASKPASS VSCODE_GIT_IPC_HANDLE VSCODE_GIT_ASKPASS_NODE \
                  VSCODE_GIT_ASKPASS_MAIN VSCODE_GIT_ASKPASS_EXTRA_ARGS

            echo "quarto-typst-docs ready:"
            echo "  Quarto: $(quarto --version)"
            echo "  Typst:  $(typst --version)"
            echo "  Pandoc: $(pandoc --version | head -1)"
          '';
        };

        formatter = pkgs.nixpkgs-fmt;
      });
}
