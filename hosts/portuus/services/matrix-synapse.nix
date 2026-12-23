{
  inputs,
  config,
  pkgs,
  lib,
  constants,
  ...
}:

let
  synapse = config.services.matrix-synapse;

  bridges = [
    "whatsapp"
    "signal"
  ];

  bridgeSecrets = [
    "encryption-pickle-key"
    "provisioning-shared-secret"
    "public-media-signing-key"
    "direct-media-server-key"
  ];

  ownedBy = name: {
    owner = name;
    group = name;
    mode = "0400";
  };

  envName = name: lib.toUpper (builtins.replaceStrings [ "-" ] [ "_" ] name);

  bridgeEnvFile = bridge: config.sops.templates."mautrix-${bridge}/env-file".path;

  maubotGithub = config.services.maubot.package.plugins.github.overrideAttrs (old: {
    src = pkgs.fetchFromGitHub {
      owner = "maubot";
      repo = "github";
      rev = "6922f1111e4b7fc5c0e82f65d3b129902915ff80";
      hash = "sha256-+WBuceVI/ScfFBsLQCerQaAQXovj7qmpW1eELrKS2SE=";
    };
    postPatch = (old.postPatch or "") + ''
      sed -i "/^from sqlalchemy/d" github/avatar_manager.py
    '';
  });
in
{
  imports = [
    inputs.synix.nixosModules.matrix-synapse
    inputs.synix.nixosModules.maubot
  ];

  nixpkgs.config.permittedInsecurePackages = [
    "olm-3.2.16"
  ];

  services = {
    matrix-synapse = {
      enable = true;
      dataDir = "/data/matrix-synapse";
      nginx.maxUploadSize = "200M";
      settings = {
        registration_shared_secret_path = config.sops.secrets."matrix/registration-shared-secret".path;
        max_upload_size = "200M";
        max_event_delay_duration = "24h";
        rc_delayed_event_mgmt = {
          per_second = 1;
          burst_count = 20;
        };
        matrix_rtc.transports = [
          {
            type = "livekit";
            livekit_service_url = "https://${constants.domain}/livekit/jwt";
          }
        ];
      };
      bridges = {
        whatsapp = {
          enable = true;
          admin = "@steffen:portuus.de";
          environmentFile = bridgeEnvFile "whatsapp";
        };
        signal = {
          enable = true;
          admin = "@steffen:portuus.de";
          environmentFile = bridgeEnvFile "signal";
        };
      };
    };

    maubot = {
      enable = true;
      dataDir = "/data/maubot";
      extraConfigFile = config.sops.templates."maubot/extra-config-file".path;
      plugins = with config.services.maubot.package.plugins; [
        choose
        dice
        maubotGithub
        poll
        reactbot
        reminder-agenda
        tex
        timein
        timer
        translate
        urban
        urlpreview
        weather
        webhook
      ];
    };

    nginx.virtualHosts = {
      "matrix.tail" = {
        listen = [
          {
            addr = constants.hosts.portuus.ip;
            port = 80;
          }
        ];
        root = pkgs.ketesa.withConfig { restrictBaseUrl = "http://matrix.tail"; };
        extraConfig = ''
          deny ${constants.hosts.edge.ip};
          allow 100.64.0.0/10;
          allow fd7a:115c:a1e0::/48;
          deny all;
        '';
        locations = {
          "/_matrix".proxyPass = "http://127.0.0.1:${toString config.services.matrix-synapse.port}";
          "/_synapse".proxyPass = "http://127.0.0.1:${toString config.services.matrix-synapse.port}";
          "^~ /_matrix/maubot/" = {
            proxyPass = with config.services.maubot.settings.server; "http://${hostname}:${toString port}";
            proxyWebsockets = true;
          };
        };
      };

      "${config.networking.domain}" = {
        enableACME = lib.mkForce false;
        forceSSL = lib.mkForce false;
        listen = lib.mkForce [
          {
            addr = constants.hosts.portuus.ip;
            port = 80;
          }
        ];
      };
    };
  };

  sops = {
    secrets = {
      "matrix/registration-shared-secret" = ownedBy "matrix-synapse";
      "maubot/admins/steffen" = ownedBy "maubot";
    }
    // lib.listToAttrs (
      lib.concatMap (
        bridge: map (secret: lib.nameValuePair "mautrix-${bridge}/${secret}" (ownedBy "mautrix-${bridge}")) bridgeSecrets
      ) bridges
    );

    templates = {
      "maubot/extra-config-file" = ownedBy "maubot" // {
        content = ''
          homeservers:
            ${synapse.settings.server_name}:
              url: http://127.0.0.1:${toString synapse.port}
              secret: ${config.sops.placeholder."matrix/registration-shared-secret"}
          admins:
            steffen: ${config.sops.placeholder."maubot/admins/steffen"}
        '';
      };
    }
    // lib.listToAttrs (
      map (
        bridge:
        lib.nameValuePair "mautrix-${bridge}/env-file" (
          ownedBy "mautrix-${bridge}"
          // {
            content = lib.concatMapStrings (
              secret: "${envName "mautrix-${bridge}-${secret}"}=${config.sops.placeholder."mautrix-${bridge}/${secret}"}\n"
            ) bridgeSecrets;
          }
        )
      ) bridges
    );
  };

  systemd.services = {
    postgresql-synapse-nopass = {
      description = "Remove the default password of the matrix-synapse database role";
      after = [ "postgresql.target" ];
      requires = [ "postgresql.target" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        User = "postgres";
      };
      script = ''
        ${config.services.postgresql.package}/bin/psql -v ON_ERROR_STOP=1 -c 'ALTER ROLE "matrix-synapse" PASSWORD NULL'
      '';
    };
  };
}
