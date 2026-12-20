CREATE TABLE IF NOT EXISTS snapshots (
  source TEXT NOT NULL CHECK(source IN ('repo','assets','views','clones','paths','sources')),
  hour TEXT NOT NULL,
  stamp TEXT NOT NULL,
  payload TEXT NOT NULL CHECK(json_valid(payload)),
  origin TEXT NOT NULL CHECK(origin IN ('archive','bridge','cloud')),
  PRIMARY KEY(source,hour)
) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS sync_state (
  source TEXT PRIMARY KEY NOT NULL,
  attempt TEXT NOT NULL,
  status TEXT NOT NULL
) WITHOUT ROWID;
