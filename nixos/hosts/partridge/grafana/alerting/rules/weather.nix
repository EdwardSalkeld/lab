{ builders, ... }:

let
  freshness =
    {
      source,
      label,
      threshold,
      panelId,
    }:
    builders.mkPostgresFreshnessAlert {
      inherit threshold panelId;
      uid = "caaga-${source}-stale";
      title = "Allotment ${label} stale";
      datasourceUid = "caaga-postgres";
      rawSql = ''
        SELECT coalesce(extract(epoch FROM now() - max(interval_start)) / 3600, 999)::double precision AS age_hours
        FROM ${source}
        ${
          if source == "hourly_rain" then "WHERE rain_mm IS NOT NULL" else "WHERE temperature_c IS NOT NULL"
        }
      '';
      for = "5m";
      dashboardUid = "caaga-current";
      description = "No ${label} in ${toString threshold} hours. Check journalctl -u caaga on Partridge and the station report time.";
      summary = "CAAGA ${label} missing or stale";
      labels.service = "caaga";
    };
in
[
  {
    orgId = 1;
    name = "Allotment weather freshness";
    folder = "Weather";
    interval = "5m";
    rules = [
      (freshness {
        source = "observations";
        label = "weather observations";
        threshold = 7;
        panelId = 1;
      })
      (freshness {
        source = "hourly_rain";
        label = "hourly rain readings";
        threshold = 8;
        panelId = 6;
      })
    ];
  }
]
