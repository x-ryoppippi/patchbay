{
  perSystem =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      formatters = with pkgs; [
        nufmt
        config.treefmt.build.wrapper
        typos
        oxfmt
        actionlint
        zizmor
        gitleaks
      ];
    in
    lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
      devShells.default = pkgs.mkShellNoCC {
        packages =
          with pkgs;
          [
            m1ddc
            nushell
            just
            oxipng
            config.packages.blacksmith
          ]
          ++ formatters
          ++ [ config.repo-hooks.runner ];
        PATCHBAY_M1DDC = pkgs.lib.getExe pkgs.m1ddc;
        shellHook = ''
          ${config.repo-hooks.shellHook}
        '';
      };
    };
}
