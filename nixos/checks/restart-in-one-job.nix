# A switch stops a changed unit and starts it again later. If a timer starts
# a job that depends on the unit while that stop is waiting for the unit's
# dependents, systemd cancels the stop: the unit stays active, the later start
# does nothing, and the change is silently not applied. That is how the first
# City List deploy lost its database (see nixos/README.md).
#
# So every service a timer job depends on, and that stays active between
# runs, must set stopIfChanged = false, which makes the switch restart it as
# one job.
#
# The ACME units are exempt. Their daily renewal timers put them in the same
# position, but they share a lock directory that acme-setup owns, and
# restarting acme-setup in one job removes it under certificate jobs that have
# already started. The exposure left is a renewal timer firing in the couple
# of seconds a switch takes to stop and reload, on a deploy that changes them.
{
  lib,
  pkgs,
  nixosConfigurations,
}:
let
  serviceName = lib.removeSuffix ".service";
  exempt = lib.hasPrefix "acme-";

  offendersFor =
    host:
    let
      config = nixosConfigurations.${host}.config;
      services = config.systemd.services;
      targets = config.systemd.targets;
      strong = unit: unit.requires ++ unit.requisite ++ unit.bindsTo;

      # Unit names as written, with the suffix. Wants cancels a pending stop
      # just as Requires does. A target is only followed along its strong
      # edges: stopping a member it Requires stops the target too, so a job
      # starting the target starts the member again, while a target that only
      # Wants its members stays active and starts nothing.
      dependencies =
        unit:
        let
          service = serviceName unit;
          target = lib.removeSuffix ".target" unit;
        in
        if lib.hasSuffix ".service" unit && services ? ${service} then
          strong services.${service} ++ services.${service}.wants
        else if lib.hasSuffix ".target" unit && targets ? ${target} then
          strong targets.${target}
        else
          [ ];

      closure =
        seen: todo:
        if todo == [ ] then
          seen
        else
          let
            unit = builtins.head todo;
            rest = builtins.tail todo;
          in
          if builtins.elem unit seen then
            closure seen rest
          else
            closure (seen ++ [ unit ]) (rest ++ dependencies unit);

      timerJobs = lib.mapAttrsToList (name: timer: timer.timerConfig.Unit or "${name}.service") (
        lib.filterAttrs (_: timer: timer.enable) config.systemd.timers
      );

      staysActive =
        service:
        (service.serviceConfig.Type or "simple") != "oneshot"
        || builtins.elem (service.serviceConfig.RemainAfterExit or false) [
          true
          "yes"
          "true"
        ];

      unsafe =
        unit:
        let
          name = serviceName unit;
        in
        lib.hasSuffix ".service" unit
        && services ? ${name}
        && !exempt name
        && services.${name}.restartIfChanged
        && services.${name}.stopIfChanged
        && staysActive services.${name};
    in
    lib.concatMap (
      job:
      map (unit: "${host}: ${unit} (needed by the ${serviceName job} timer job)") (
        lib.filter unsafe (lib.remove job (closure [ ] [ job ]))
      )
    ) timerJobs;

  offenders = lib.unique (lib.concatMap offendersFor (builtins.attrNames nixosConfigurations));
in
pkgs.runCommand "restart-in-one-job-check" { } (
  if offenders == [ ] then
    ''
      touch "$out"
    ''
  else
    ''
      cat >&2 <<'EOF'
      These services are needed by a timer job and are stopped then started
      when they change, so a timer firing during a deploy can cancel the stop
      and leave the old unit running. Set stopIfChanged = false on each:

      ${lib.concatMapStringsSep "\n" (line: "  ${line}") offenders}
      EOF
      exit 1
    ''
)
