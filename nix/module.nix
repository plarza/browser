# Browser's server as a systemd unit: a Mac's aza sign-in, kept in memory.
{
  config,
  lib,
  ...
}:
let
  cfg = config.services.browser-server;
in
{
  options.services.browser-server = {
    enable = lib.mkEnableOption "Browser's server";
    package = lib.mkOption { type = lib.types.package; };
    port = lib.mkOption {
      type = lib.types.port;
      default = 3060;
    };
    slice = lib.mkOption {
      type = lib.types.str;
      default = "system.slice";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.browser-server = {
      description = "Browser server";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      wantedBy = [ "multi-user.target" ];
      environment.BROWSER_PORT = toString cfg.port;
      serviceConfig = {
        ExecStart = lib.getExe cfg.package;
        DynamicUser = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        NoNewPrivileges = true;
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_INET"
          "AF_INET6"
        ];
        CapabilityBoundingSet = "";
        SystemCallFilter = [ "@system-service" ];
        UMask = "0077";
        MemoryMax = "64M";
        Slice = cfg.slice;
        Restart = "always";
        RestartSec = "2s";
      };
    };
  };
}
