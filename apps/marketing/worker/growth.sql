CREATE TABLE IF NOT EXISTS growth (
  day TEXT NOT NULL,
  event TEXT NOT NULL,
  dimension TEXT NOT NULL CHECK (dimension IN ('total','country','language','page','target','source','device','os','browser','locale')),
  bucket TEXT NOT NULL,
  n INTEGER NOT NULL CHECK (n > 0),
  PRIMARY KEY (day,event,dimension,bucket)
) WITHOUT ROWID;
