#!/usr/bin/env bash
# Rebuild the SQLite database from sql/schema.sql and the merged CSVs.
set -euo pipefail

DB="paranthropus_homo.db"
rm -f "$DB"                                   # always start clean
sqlite3 "$DB" < sql/schema.sql                # 1. create empty tables

sqlite3 "$DB" <<'SQL'                          # 2. load via staging tables
PRAGMA foreign_keys = ON;
.mode csv
.import data/publications.csv pub_stage
.import data/localities.csv loc_stage
.import data/hominin_occurrences.csv occ_stage

INSERT INTO publications (publication_id, citation, year, doi)
SELECT publication_id, citation, NULLIF(year,''), NULLIF(doi,'') FROM pub_stage;

INSERT INTO localities (locality_id, country, site, formation, member, bed,
                        oldest_age_ma, youngest_age_ma)
SELECT locality_id, country, site, NULLIF(formation,''), NULLIF(member,''),
       NULLIF(bed,''), NULLIF(oldest_age_ma,''), NULLIF(youngest_age_ma,'')
FROM loc_stage;

INSERT INTO hominin_occurrences (occurrence_id, scientific_name, qualifier,
                                 locality_id, publication_id)
SELECT occurrence_id, scientific_name, NULLIF(qualifier,''), locality_id, publication_id
FROM occ_stage;

DROP TABLE pub_stage; DROP TABLE loc_stage; DROP TABLE occ_stage;
SQL

echo "Built $DB"
sqlite3 "$DB" "SELECT 'localities', COUNT(*) FROM localities
               UNION ALL SELECT 'occurrences', COUNT(*) FROM hominin_occurrences;"
