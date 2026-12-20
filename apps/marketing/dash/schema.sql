CREATE TABLE IF NOT EXISTS snapshots (
  source TEXT NOT NULL CHECK(source IN ('repo','assets','views','clones','paths','sources')),
  hour TEXT NOT NULL,
  stamp TEXT NOT NULL,
  payload TEXT NOT NULL CHECK(json_valid(payload)),
  origin TEXT NOT NULL CHECK(origin IN ('archive','bridge','cloud')),
  PRIMARY KEY(source,hour)
) WITHOUT ROWID;
-- Running website totals per action at each hourly sync, kept 90 days. Totals
-- only: an hourly page, language or country could single out one visit.
CREATE TABLE IF NOT EXISTS site_hours (
  hour TEXT PRIMARY KEY NOT NULL,
  stamp TEXT NOT NULL,
  payload TEXT NOT NULL CHECK(json_valid(payload))
) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS sync_state (
  source TEXT PRIMARY KEY NOT NULL,
  attempt TEXT NOT NULL,
  status TEXT NOT NULL
) WITHOUT ROWID;
