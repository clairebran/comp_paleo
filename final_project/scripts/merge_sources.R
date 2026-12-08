# scripts/merge_sources.R
# Merge the OTB fossils data with the hand-curated Google Sheet into three
# CSVs (publications, localities, hominin occurrences) ready to load into SQLite.
# Run from the repo root:  Rscript scripts/merge_sources.R

library(dplyr); library(stringr); library(tidyr); library(tibble)
library(readr); library(googlesheets4)

dir.create("data", showWarnings = FALSE)

# ---------------------------------------------------------------
# 0. Settings you may need to edit
# ---------------------------------------------------------------
sheet_url <- "https://docs.google.com/spreadsheets/d/1S9osLv_D-DVxXh_qBbm8RbWXYUuBeuHTyk582OBiWRE"
ref_sep   <- " \\| |; "     # how multiple references are separated in the OTB data; tune after looking at them

# Formation lookup: CHECK AND EDIT. NA = not yet decided.
formation_lookup <- tribble(
  ~site,                  ~formation,
  "Swartkrans",           "Swartkrans Formation",
  "Drimolen Main Quarry", NA,
  "Kromdraai",            NA,
  "Olduvai Gorge",        "Olduvai Formation",
  "Konso",                "Konso Formation"
)

# ---------------------------------------------------------------
# 1. Load the OTB data
#    Put the full URL (with token) in ~/.Renviron as OTB_URL=...
#    so it never appears in this file. Falls back to a local copy.
# ---------------------------------------------------------------
otb_url <- Sys.getenv("OTB_URL")
data <- if (nzchar(otb_url)) read_csv(otb_url, show_col_types = FALSE) else
  read_csv("data/otb_fossils.csv", show_col_types = FALSE)

# ---------------------------------------------------------------
# 2. Clean taxon names and find Homo / Paranthropus co-occurrence
# ---------------------------------------------------------------
data <- data %>%
  mutate(scientific_name = str_squish(scientific_name),
         taxon = str_extract(scientific_name, "^[A-Z][a-z]+( [a-z]+)?"),
         taxon = str_replace_all(taxon, " ", "_"))

target_taxa <- c("Homo_habilis", "Homo_erectus", "Paranthropus_boisei",
                 "Paranthropus_aethiopicus", "Paranthropus", "Homo")

units <- c("locality", "formation", "member", "bed")

data_subset <- data %>%
  filter(taxon %in% target_taxa) %>%
  mutate(across(all_of(units), ~ na_if(str_squish(as.character(.x)), "")),
         genus = str_extract(taxon, "^[A-Za-z]+"))

cooccur_rows <- data_subset %>%
  group_by(across(all_of(units))) %>%
  filter(any(genus == "Homo") & any(genus == "Paranthropus")) %>%
  ungroup()

# ---------------------------------------------------------------
# 3. Read the Google Sheet
#    gs4_deauth() works if the sheet is shared as "anyone with the link".
#    Otherwise replace it with gs4_auth().
# ---------------------------------------------------------------
gs4_deauth()
sh_loc <- read_sheet(sheet_url, "Localities",          col_types = "c")
sh_occ <- read_sheet(sheet_url, "Hominin_Occurrences", col_types = "c")
sh_pub <- read_sheet(sheet_url, "Publications",        col_types = "c")

key <- c("country", "site", "formation", "member", "bed")
clean_key <- function(df) mutate(df, across(all_of(key), ~ na_if(str_squish(.x), "")))

# ---------------------------------------------------------------
# 4. Localities
# ---------------------------------------------------------------
loc_sheet <- sh_loc %>%
  transmute(old_loc_id = locality_id,
            country = str_replace_all(Country, "_", " "),
            site    = str_replace_all(Site, "_", " "),
            member_raw = str_replace_all(Member, "_", " "),
            oldest_age_ma   = as.numeric(oldest_age_ma),
            youngest_age_ma = as.numeric(youngest_age_ma),
            publication_id  = as.integer(publication_id)) %>%
  mutate(bed    = if_else(str_detect(member_raw, "^Bed"), member_raw, NA_character_),
         member = if_else(str_detect(member_raw, "^Bed"), NA_character_, member_raw)) %>%
  select(-member_raw) %>%
  left_join(formation_lookup, by = "site") %>%
  clean_key()

loc_otb <- cooccur_rows %>%
  mutate(across(c(earliest_chronometric_age, latest_chronometric_age), as.numeric)) %>%
  group_by(country, site = locality, formation, member, bed) %>%
  summarise(oldest_age_ma   = if (all(is.na(earliest_chronometric_age))) NA_real_
            else max(earliest_chronometric_age, na.rm = TRUE),
            youngest_age_ma = if (all(is.na(latest_chronometric_age))) NA_real_
            else min(latest_chronometric_age, na.rm = TRUE),
            .groups = "drop") %>%
  clean_key()

# Sheet rows come first, so the sheet wins if both sources have the same locality
localities <- bind_rows(loc_sheet, loc_otb) %>%
  distinct(across(all_of(key)), .keep_all = TRUE) %>%
  mutate(locality_id = row_number())

# ---------------------------------------------------------------
# 5. Occurrences
# ---------------------------------------------------------------
sheet_loc_map <- loc_sheet %>%
  left_join(select(localities, all_of(key), locality_id), by = key) %>%
  select(old_loc_id, locality_id, publication_id)

occ_sheet <- sh_occ %>%
  transmute(old_loc_id = locality_id,
            scientific_name = str_squish(scientific_name) %>% str_remove("_(cf|aff)(?=_)"),
            qualifier = na_if(str_to_lower(qualifier), "")) %>%
  left_join(sheet_loc_map, by = "old_loc_id")

occ_otb <- cooccur_rows %>%
  mutate(qual_raw = identification_qualifier %>% str_to_lower() %>%
           str_remove_all("\\.") %>% str_squish() %>% na_if(""),
         qm = str_match(qual_raw, "^(cf|aff)(?: ([a-z]+))?$"),
         ref_id    = na_if(na_if(identification_references, ""), "NA"),
         ref_assoc = na_if(na_if(associated_references,   ""), "NA")) %>%
  transmute(country, site = locality, formation, member, bed,
            # genus-only taxon + epithet in the qualifier -> species name
            scientific_name = if_else(!is.na(qm[, 3]) & !str_detect(taxon, "_"),
                                      paste(taxon, qm[, 3], sep = "_"), taxon),
            qualifier = qm[, 2],
            qual_raw,
            ref = coalesce(ref_id, ref_assoc)) %>%     # fall back to associated_references
  clean_key() %>%
  left_join(select(localities, all_of(key), locality_id), by = key)

# Should print nothing: any qualifier that didn't parse would otherwise be lost silently
occ_otb %>% filter(!is.na(qual_raw), is.na(qualifier)) %>% distinct(qual_raw)

# ---------------------------------------------------------------
# 6. Publications: match OTB references to existing citations, add the rest
# ---------------------------------------------------------------
publications_sheet <- sh_pub %>%
  transmute(publication_id = as.integer(publication_id), citation = Citation,
            year = as.integer(Year), doi = DOI)

pubs_known <- publications_sheet %>%
  mutate(doi_key = str_to_lower(doi), surname = str_extract(citation, "^[\\p{L}'’-]+"))

occ_otb_ref <- occ_otb %>%
  mutate(occ_row = row_number()) %>%
  separate_rows(ref, sep = ref_sep) %>%
  mutate(ref = na_if(str_squish(ref), "")) %>%
  group_by(occ_row) %>%
  # glue URL: pieces onto the preceding citation, as well as DOI: and PDF:
  mutate(cite_n = cumsum(is.na(ref) | !str_detect(ref, "^(DOI|PDF|URL):"))) %>%
  group_by(occ_row, cite_n) %>%
  summarise(across(-ref, first), ref = paste(na.omit(ref), collapse = " "), .groups = "drop") %>%
  mutate(ref = na_if(str_squish(ref), ""),
         doi_in_ref = str_remove(str_extract(ref, "10\\.\\d{4,9}/[^\\s,;]+"), "[.,]$"),
         ref = ref %>% str_remove_all("PDF:\\s*\\S+") %>%
           str_remove_all("DOI:\\s*\\S+") %>%
           str_remove_all("URL:\\s*\\S+") %>% str_squish(),
         ref = na_if(ref, ""),
         doi_key = str_to_lower(doi_in_ref),
         year    = as.integer(str_extract(ref, "(?<!\\d)(19|20)\\d{2}(?!\\d)")),
         surname = str_extract(str_remove(ref, "^([A-Z]\\.\\s*)+"), "^[\\p{L}'’-]+")) %>%
  left_join(select(pubs_known, id_doi = publication_id, doi_key),
            by = "doi_key", na_matches = "never") %>%
  left_join(distinct(select(pubs_known, id_name = publication_id, surname, year)),
            by = c("surname", "year"), na_matches = "never") %>%
  mutate(matched_id = coalesce(id_doi, id_name))

new_pubs <- occ_otb_ref %>%
  filter(!is.na(ref), is.na(matched_id)) %>%
  group_by(ref) %>%
  summarise(year = first(year),
            doi  = first(na.omit(doi_in_ref)),
            .groups = "drop") %>%
  mutate(publication_id = max(publications_sheet$publication_id) + row_number())

publications <- bind_rows(publications_sheet,
                          transmute(new_pubs, publication_id, citation = ref, year, doi))

occ_otb_final <- occ_otb_ref %>%
  left_join(select(new_pubs, new_id = publication_id, ref), by = "ref") %>%
  mutate(publication_id = coalesce(matched_id, new_id))

# ---------------------------------------------------------------
# 7. Stack, number, check and export
# ---------------------------------------------------------------
occurrences <- bind_rows(
  select(occ_sheet,     locality_id, scientific_name, qualifier, publication_id),
  select(occ_otb_final, locality_id, scientific_name, qualifier, publication_id)) %>%
  distinct() %>%
  mutate(occurrence_id = row_number()) %>%
  select(occurrence_id, scientific_name, qualifier, locality_id, publication_id)

localities_out <- localities %>%
  select(locality_id, country, site, formation, member, bed, oldest_age_ma, youngest_age_ma)

# Checks: print problems rather than exporting silently
message("Occurrences with no publication (will fail NOT NULL): ",
        sum(is.na(occurrences$publication_id)))
message("Occurrences with no locality: ", sum(is.na(occurrences$locality_id)))
message("Distinct qualifier values: ",
        paste(unique(na.omit(occurrences$qualifier)), collapse = ", "))

write.csv(localities_out, "data/localities.csv",          row.names = FALSE, na = "")
write.csv(occurrences,    "data/hominin_occurrences.csv", row.names = FALSE, na = "")
write.csv(publications,   "data/publications.csv",        row.names = FALSE, na = "")
message("Wrote data/localities.csv, data/hominin_occurrences.csv, data/publications.csv")
```