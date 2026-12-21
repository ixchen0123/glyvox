-- 2026-12-21: widen the dimension list for page-view country, traffic source,
-- device, operating system, browser and browser language (GROWTH.md). SQLite
-- cannot change a CHECK constraint in place, so the table is rebuilt in one
-- batch. Apply it before deploying the Worker that writes the new dimensions.
CREATE TABLE growth_v2 (
  day TEXT NOT NULL,
  event TEXT NOT NULL,
  dimension TEXT NOT NULL CHECK (dimension IN ('total','country','language','page','target','source','device','os','browser','locale')),
  bucket TEXT NOT NULL,
  n INTEGER NOT NULL CHECK (n > 0),
  PRIMARY KEY (day,event,dimension,bucket)
) WITHOUT ROWID;
INSERT INTO growth_v2 SELECT day,event,dimension,bucket,n FROM growth;
DROP TABLE growth;
ALTER TABLE growth_v2 RENAME TO growth;
