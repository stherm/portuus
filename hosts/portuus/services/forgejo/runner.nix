{
  inputs,
  config,
  lib,
  pkgs,
  ...
}:

{
  imports = [ inputs.synix.nixosModules.forgejo-runner ];

  services.forgejo-runner.instances.nix = {
    enable = true;
    hostPackages = with pkgs; [
      git
      git-lfs
    ];
    settings = {
      runner = {
        capacity = 2;
        timeout = "12h";
      };
      server.connections.default = {
        url = "http://127.0.0.1:${toString config.services.forgejo.settings.server.HTTP_PORT}";
        uuid = "9ae86d55-da3c-4b38-b497-98d140e5be8c";
      };
    };
    secrets.server.connections.default.token_url = config.sops.secrets."forgejo-runner/nix/token".path;
  };

  systemd.services.forgejo-runner-nix.serviceConfig.StateDirectory = lib.mkForce [
    "forgejo-runner/nix"
    "gitea-runner"
  ];

  sops.secrets."forgejo-runner/nix/token" = { };
}
