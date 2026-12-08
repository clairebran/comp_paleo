-- schema_draft.sql
-- Paleoecological proxy inventory: which proxy types exist at localities
-- (site / formation / member / bed) where hominins occur, and which
-- publications report them.
-- Target: SQLite

PRAGMA foreign_keys = ON;

-- publications
-- One row per published source. Referenced by both hominin occurrences and
-- proxy records so each can be traced to its own publication.
CREATE TABLE publications (
    publication_id  INTEGER PRIMARY KEY AUTOINCREMENT,
    citation        TEXT NOT NULL,            -- APA format (or the raw URL/reference string if that is all the source gives)
    year            INTEGER,                  -- year of publication
    doi             TEXT UNIQUE               -- NULL if no DOI exists
);

-- localities
-- One row per distinct geographic/stratigraphic location (site, formation,
-- member, bed). Hominin occurrences and proxy records are linked to each
-- other only through the locality they share. Ages are in Ma.
CREATE TABLE localities (
    locality_id      INTEGER PRIMARY KEY AUTOINCREMENT,
    country          TEXT,
    site             TEXT,
    formation        TEXT,
    member           TEXT,                    -- NULL if the unit has no member
    bed              TEXT,                    -- NULL if the unit has no bed
    oldest_age_ma    REAL,
    youngest_age_ma  REAL
);

-- SQLite treats NULLs as distinct in UNIQUE constraints, so NULLs are wrapped
-- in COALESCE to stop the same locality being inserted twice.
CREATE UNIQUE INDEX idx_localities_unit ON localities (
    country,
    site,
    COALESCE(formation, ''),
    COALESCE(member, ''),
    COALESCE(bed, '')
);

-- hominin_occurrences
-- One row per taxon recorded at a locality, per publication. scientific_name
-- holds the clean name (e.g., Homo_erectus), or just Homo / Paranthropus when
-- the source identifies the specimen only to genus. qualifier holds cf / aff
-- when the source used an uncertain-identification qualifier; otherwise NULL.
CREATE TABLE hominin_occurrences (
    occurrence_id    INTEGER PRIMARY KEY AUTOINCREMENT,
    scientific_name  TEXT,                    -- controlled vocabulary
    qualifier        TEXT CHECK (qualifier IN ('cf', 'aff') OR qualifier IS NULL),
    locality_id      INTEGER NOT NULL,
    publication_id   INTEGER NOT NULL,
    FOREIGN KEY (locality_id)    REFERENCES localities (locality_id),
    FOREIGN KEY (publication_id) REFERENCES publications (publication_id)
);

-- proxies
-- One row per paleoecological proxy record (inventory only; no measured
-- values are stored yet). unit_of_analysis describes what the proxy was
-- measured on, e.g., specimen_level, assemblage_level.
CREATE TABLE proxies (
    proxy_id          INTEGER PRIMARY KEY AUTOINCREMENT,
    type              TEXT,                   -- controlled vocabulary
    unit_of_analysis  TEXT,                   -- controlled vocabulary
    locality_id       INTEGER NOT NULL,
    publication_id    INTEGER NOT NULL,
    FOREIGN KEY (locality_id)    REFERENCES localities (locality_id),
    FOREIGN KEY (publication_id) REFERENCES publications (publication_id)
);

-- Load order when importing data: publications, localities,
-- hominin_occurrences, proxies (foreign keys must point at existing rows).
