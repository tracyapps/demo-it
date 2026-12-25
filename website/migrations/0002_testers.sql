-- People who asked to test demo it, and people the owner invited. Times are milliseconds since 1970.
CREATE TABLE tester (
  email TEXT NOT NULL PRIMARY KEY CHECK (email = lower(email)),
  about TEXT NOT NULL DEFAULT '',            -- what they'd like to use it for, if they said
  status TEXT NOT NULL CHECK (status IN ('interested', 'spam', 'invited')),
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);
CREATE INDEX tester_status ON tester (status, created_at);
