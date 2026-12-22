{
  inputs,
  lib,
  config,
  constants,
  ...
}:

let
  c = constants;
  mp = c.mail-proxy;
  ff = c.services.feuerwehr.fqdn;
  ffInfo = "friesenhagen@vg-feuerwehr-kirchen.de";
  ffFoerderverein = "foerdervereinfffriesenhagen@gmx.de";
  extraDomainAdmin =
    lib.concatMap
      (d: [
        "postmaster@${d}"
        "abuse@${d}"
      ])
      [
        c.services.charbogen.fqdn
        ff
      ];
  dataDir = "/data/mail";
  edgeIp = c.hosts.edge.ip;
  master = config.services.postfix.settings.master;
  proxyArgs = [
    "-o"
    "smtpd_upstream_proxy_protocol=haproxy"
  ];
  mkProxyListener = args: {
    type = "inet";
    private = false;
    command = "smtpd";
    args = args ++ proxyArgs;
  };
in
{
  imports = [ inputs.synix.nixosModules.mailserver ];

  mailserver = {
    enable = true;
    stateVersion = 3;
    openFirewall = false;
    inherit (c.mail) domains;
    storage.path = "${dataDir}/vmail";
    dkim = {
      keyDirectory = "${dataDir}/dkim";
      domains = lib.genAttrs c.mail.domains (_: {
        selectors.mail2026.keyLength = 2048;
      });
    };
    accounts' = {
      steffen = {
        aliases = [
          "postmaster"
          "info"
          "dmarc"
        ];
      };
      ulm = {
        aliases = [
          "postmaster"
          "info"
        ];
      };
      lissy = { };
      nextcloud = {
        sendOnly = true;
      };
      vaultwarden = {
        sendOnly = true;
      };
      git = {
        sendOnly = true;
      };
    };
    accounts = {
      "noreply@${c.services.charbogen.fqdn}" = {
        sendOnly = true;
        quota = "5G";
        hashedPasswordFile = config.sops.secrets."mailserver/accounts/noreply-roll-dice".path;
      };
      "steffen@${c.domain}".aliases = extraDomainAdmin;
    };
    forwards = {
      "info@${ff}" = ffInfo;
      "wehrfuehrung@${ff}" = ffInfo;
      "wehrführung@${ff}" = ffInfo;
      "foerderverein@${ff}" = ffFoerderverein;
      "förderverein@${ff}" = ffFoerderverein;
    };
    srs.enable = true;
  };

  security.acme.certs.${config.mailserver.fqdn} = {
    webroot = null;
    dnsProvider = "ionos";
    dnsResolver = "1.1.1.1:53";
    credentialFiles.IONOS_API_KEY_FILE = config.sops.secrets.ionos-api-key.path;
    reloadServices = [ "postfix.service" ];
  };

  sops.secrets = {
    ionos-api-key = {
      mode = "0400";
      owner = "acme";
      group = "acme";
    };
    "mailserver/accounts/noreply-roll-dice".restartUnits = [
      "postfix.service"
      "dovecot.service"
    ];
  };

  networking = {
    hosts."127.0.0.1" = [ config.mailserver.fqdn ];

    firewall =
      let
        ports = lib.concatMapStringsSep "," toString [
          mp.smtp
          mp.submission-tls
          mp.imap
        ];
        v4 = "PREROUTING -i tailscale0 -p tcp -m multiport --dports ${ports} ! -s ${edgeIp} -j DROP";
        v6 = "PREROUTING -i tailscale0 -p tcp -m multiport --dports ${ports} -j DROP";
      in
      {
        extraCommands = ''
          iptables -w -t raw -C ${v4} 2>/dev/null || iptables -w -t raw -I ${v4}
          ip6tables -w -t raw -C ${v6} 2>/dev/null || ip6tables -w -t raw -I ${v6}
        '';
        extraStopCommands = ''
          iptables -w -t raw -D ${v4} 2>/dev/null || true
          ip6tables -w -t raw -D ${v6} 2>/dev/null || true
        '';
      };
  };

  systemd.services = lib.genAttrs [ "dovecot" "postfix" "rspamd" ] (_: {
    unitConfig.RequiresMountsFor = [ dataDir ];
  });

  services = {
    kresd.enable = true;

    postfix.settings = {
      main = {
        relayhost = [ "[${edgeIp}]:${toString c.mail-relay.port}" ];
        smtpd_client_auth_rate_limit = 10;
        smtpd_client_connection_rate_limit = 30;
        smtpd_relay_restrictions = lib.mkForce [
          "permit_sasl_authenticated"
          "reject_unauth_destination"
        ];
      };
      master = {
        ${toString mp.smtp} = mkProxyListener [ ];
        ${toString mp.submission-tls} = mkProxyListener master.submissions.args;
      };
    };

    dovecot2.settings = {
      haproxy_trusted_networks = [ "${edgeIp}/32" ];
      "service imap-login"."inet_listener imaps_proxy" = {
        port = mp.imap;
        ssl = true;
        haproxy = true;
      };
    };
  };
}
