# GBIF DOWNLOAD PIPELINE --------------------------------------------------------------
# Pure, non-reactive functions behind the "Gather GBIF Occurrences" button.
# The Shiny controls module only wires inputs to these; everything here can be
# unit-tested on a saved response fixture without a network connection.
#
# Two download modes, chosen by gbif_gather():
#
#   standard  (reference selection "gbif" and no pool option)  gbif_fetch_standard()
#       Ask GBIF for exactly what the slider needs: every living specimen (up to
#       the slider), then the shortfall in non-living, non-fossil records, in
#       GBIF's own order. Fossils and living specimens are excluded by the query
#       itself, so no oversampling and no app-side de-duplication is needed.
#       Bare minimum of records and requests -> fastest.
#
#   advanced  (spatially spread - the sidebar's default - or random selection,
#              a date filter, iNaturalist exclusion)  gbif_fetch()
#       Download an oversampled pool (gbif_pool_limits), filter and sample it on
#       the app side. Slower, but the app-side filters and selection methods
#       need candidates to choose from.
#
# Either way:  fetch  ->  gbif_apply_filters()  ->  gbif_select_records()  ->  gbif_to_schema()
# `gbif_gather()` runs the whole chain and reports per-step record counts so the
# UI can show honest "loaded n G / m H" numbers (issue #61).

INAT_DATASET_KEY <- "50c9509d-22c7-4a22-a47d-8c48425ef4a7"

# Hard cap on records requested per advanced-mode query (rgbif pages at 300).
# Memory is what holds this at 2,000, not download time: one 2,000-record
# request takes the R process to about 715 MB and 5,000 to about 850 MB, on a
# 1 GB shinyapps.io instance. A larger pool gives the spatially spread
# selection a wider set of localities, so revisit this when the hosting has
# more memory. Measurements: dev/hosting/gbif-pool-size-and-memory.md.
GBIF_POOL_CAP    <- 2000

# The reference-selection method the sidebar starts with (T-10, issue #72).
# Spatially spread uses no random numbers: the same pool always gives the same
# records, so a later session reproduces the selection until GBIF's own data
# change. It selects from the pool, so the default download is the advanced one.
GBIF_DEFAULT_SELECTION <- "spatial"

# Every GBIF basisOfRecord value that yields a reference (H) record: everything
# except LIVING_SPECIMEN (those are G) and FOSSIL_SPECIMEN (never wanted).
# GBIF accepts several values in one request when they are ";"-separated.
GBIF_REFERENCE_BASES <- c(
  "PRESERVED_SPECIMEN", "HUMAN_OBSERVATION", "MATERIAL_SAMPLE", "OCCURRENCE",
  "MATERIAL_CITATION", "MACHINE_OBSERVATION", "OBSERVATION"
)

# Columns of the raw occurrence table the pipeline relies on. Anything else is
# dropped after download to keep the cached pool small.
GBIF_RAW_FIELDS <- c(
  "gbifID", "scientificName", "acceptedScientificName", "verbatimScientificName",
  "genus", "specificEpithet", "infraspecificEpithet", "taxonRank", "taxonomicStatus",
  "basisOfRecord", "datasetKey", "eventDate", "decimalLatitude", "decimalLongitude",
  "stateProvince", "recordedBy"
)

# Every request to GBIF goes through gbif_occ_search(), which adds these curl
# options. libcurl has no overall timeout by default, and Shiny runs one R
# process for every session on it, so a single stalled response would freeze
# all users (audit M-3). A request that exceeds these limits raises an error,
# which the callers already turn into NA counts or a "download failed" toast.
#   timeout_ms         whole request, including the body
#   connecttimeout_ms  establishing the connection
#   low_speed_*        abort when under 1 byte/s for 20 s (a stalled body)
GBIF_CURLOPTS <- list(http_version = 2, timeout_ms = 60000, connecttimeout_ms = 10000,
                      low_speed_limit = 1, low_speed_time = 20)

# The only place the pipeline calls rgbif. `.search` is injectable for tests.
gbif_occ_search <- function(..., .search = rgbif::occ_search) {
  .search(..., curlopts = GBIF_CURLOPTS)
}

# GBIF's interpreted name for each record, as a canonical string
# ("Genus epithet [infraepithet]", no authorship, no rank marker) built from the
# interpreted genus / specificEpithet / infraspecificEpithet fields. This is the
# same form as `canonicalName` in appData/plant_taxonomy_lean.parquet.
gbif_record_canonical_name <- function(df) {
  get <- function(col) if (col %in% names(df)) as.character(df[[col]]) else rep(NA_character_, nrow(df))
  parts <- cbind(get("genus"), get("specificEpithet"), get("infraspecificEpithet"))
  parts[is.na(parts) | parts == ""] <- NA
  apply(parts, 1, function(p) {
    p <- p[!is.na(p)]
    if (length(p) == 0) NA_character_ else paste(p, collapse = " ")
  })
}

# Records that GBIF assigned to the requested taxon. `taxon_name` is the
# canonical name selected in the sidebar. A species selection accepts its
# infraspecific taxa (a record of "Magnolia acuminata subcordata" still belongs
# to Magnolia acuminata); an infraspecific selection requires the full name.
gbif_name_matches <- function(df, taxon_name) {
  canon <- gbif_record_canonical_name(df)
  target <- trimws(taxon_name)
  n_words <- length(strsplit(target, "\\s+")[[1]])
  if (n_words <= 2) {
    !is.na(canon) & (canon == target | startsWith(canon, paste0(target, " ")))
  } else {
    !is.na(canon) & canon == target
  }
}

# Does the record's ACCEPTED name belong to the requested taxon? Used to bring
# synonym records back (audit M-4): a record filed under a synonym carries the
# synonym's own genus / epithet, so gbif_name_matches() rejects it, but GBIF
# also reports the accepted name it resolves to, e.g.
# "Magnolia fraseri var. pyramidata (W.Bartram) Pamp." for a record labelled
# Magnolia pyramidata. Rank markers are removed and the name is compared as a
# word-bounded prefix, so authorship is ignored and "Magnolia fraseriana" does
# not match "Magnolia fraseri".
gbif_accepted_name_matches <- function(df, taxon_name) {
  if (!"acceptedScientificName" %in% names(df)) return(rep(FALSE, nrow(df)))
  acc <- as.character(df$acceptedScientificName)
  acc <- gsub("\\s+(subsp|ssp|var|subvar|f|forma|subf|nothosubsp|nothovar)\\.?(?=\\s)", "", acc, perl = TRUE)
  acc <- trimws(gsub("\\s+", " ", acc))
  target <- trimws(taxon_name)
  !is.na(acc) & (acc == target | startsWith(acc, paste0(target, " ")))
}

# Total / living / iNaturalist record counts with coordinates, as reported by the
# GBIF index (these are BEFORE any of the app-side filters).
gbif_counts <- function(taxon_key, event_date = NULL, occ = gbif_occ_search) {
  count <- function(...) {
    tryCatch(
      occ(taxonKey = as.numeric(taxon_key), hasCoordinate = TRUE,
          eventDate = event_date, limit = 0, ...)$meta$count,
      error = function(e) NA_integer_
    )
  }
  list(
    total  = count(),
    living = count(basisOfRecord = "LIVING_SPECIMEN"),
    inat   = count(datasetKey = INAT_DATASET_KEY)
  )
}

# How many records to request for a given slider value. Living specimens are
# fetched separately so that ALL of them (up to the cap) are available for the
# G-first selection; the reference pool is a multiple of the slider so that the
# app-side filters (synonyms, iNat, fossils, dates) still leave enough records.
gbif_pool_limits <- function(limit) {
  limit <- max(0, as.integer(limit))
  list(
    living = min(max(2L * limit, 200L), GBIF_POOL_CAP),
    other  = min(max(5L * limit, 500L), GBIF_POOL_CAP)
  )
}

# GBIF's eventDate is an ISO 8601 string in several shapes: "2011-08-14",
# "2026-04-08T08:59:10", a range "2018-11-27/2018-11-30", or a partial date
# "2023-07" / "2018". Base as.Date() throws "character string is not in a
# standard unambiguous format" when the first non-missing value is partial
# (issue #72), which took down every date-filtered download for such a pool.
# Resolve each value to the earliest day it can mean (a range to its start, a
# partial date to the first day of its period); anything else is NA.
gbif_parse_date <- function(x) {
  s <- sub("[T /].*$", "", trimws(as.character(x)))
  s <- ifelse(grepl("^[0-9]{4}$", s), paste0(s, "-01-01"),
       ifelse(grepl("^[0-9]{4}-[0-9]{2}$", s), paste0(s, "-01"), s))
  as.Date(s, format = "%Y-%m-%d")
}

# Reduce a raw occ_search() table to GBIF_RAW_FIELDS (adding any that are
# missing) with a character gbifID.
gbif_standardise <- function(pool) {
  if (nrow(pool) == 0) return(pool)
  missing <- setdiff(GBIF_RAW_FIELDS, names(pool))
  for (m in missing) pool[[m]] <- NA_character_
  pool <- pool[, GBIF_RAW_FIELDS]
  pool$gbifID <- as.character(pool$gbifID)
  pool
}

# Is this request one the standard (exact) download can serve? Anything that
# needs candidates to filter or sample on the app side forces the advanced pool.
gbif_is_standard_request <- function(exclude_inat = FALSE, date_range = NULL, method = "gbif") {
  !isTRUE(exclude_inat) && is.null(date_range) && identical(method, "gbif")
}

# STANDARD download: exactly `limit` records in the fewest requests.
#   1. living specimens, up to `limit` (the query itself excludes fossils)
#   2. the shortfall (limit - living) in reference records, requested with
#      basisOfRecord restricted to GBIF_REFERENCE_BASES so neither living
#      specimens nor fossils come back
# `keep(df)` is an optional row predicate (name match / synonym filter). Rows it
# rejects are replaced by paging further with `start`, at most `max_rounds`
# requests per query, so the result still hits `limit` when GBIF has enough.
# `occ` is the GBIF search function (injectable for offline tests).
gbif_fetch_standard <- function(taxon_key, limit, keep = NULL, occ = gbif_occ_search,
                                progress = NULL, max_rounds = 4L) {
  report <- function(v, d) if (is.function(progress)) progress(v, d)
  limit <- max(0L, as.integer(limit))
  requests <- 0L

  pull <- function(target, basis) {
    got <- data.frame(); start <- 0L; rounds <- 0L
    while (nrow(got) < target && rounds < max_rounds) {
      rounds <- rounds + 1L; requests <<- requests + 1L
      res <- occ(taxonKey = as.numeric(taxon_key), hasCoordinate = TRUE,
                 basisOfRecord = basis, limit = target - nrow(got), start = start)
      page <- if (is.null(res$data) || nrow(res$data) == 0) data.frame() else as.data.frame(res$data)
      if (nrow(page) == 0) break
      start <- start + nrow(page)
      page <- gbif_standardise(page)
      if (is.function(keep)) page <- page[keep(page), , drop = FALSE]
      got <- dplyr::bind_rows(got, page)
      total <- res$meta$count
      if (!is.null(total) && !is.na(total) && start >= total) break   # GBIF has no more
    }
    got
  }

  living <- data.frame(); other <- data.frame()
  if (limit > 0) {
    report(0.1, "Downloading living specimens...")
    living <- pull(limit, "LIVING_SPECIMEN")
    shortfall <- limit - nrow(living)
    if (shortfall > 0) {
      report(0.3, sprintf("Downloading %d reference records...", shortfall))
      other <- pull(shortfall, paste(GBIF_REFERENCE_BASES, collapse = ";"))
    }
  }
  pool <- dplyr::bind_rows(living, other)
  attr(pool, "requests") <- requests
  pool
}

# ADVANCED download: an oversampled raw pool - living specimens first, then an
# unfiltered pool. NOTE the unfiltered query also returns living specimens, so
# the pool contains duplicates by design; gbif_apply_filters() removes them by
# gbifID.
gbif_fetch <- function(taxon_key, living_limit, other_limit, event_date = NULL, progress = NULL,
                       occ = gbif_occ_search) {
  report <- function(v, d) if (is.function(progress)) progress(v, d)
  get <- function(limit, ...) {
    if (limit <= 0) return(data.frame())
    res <- occ(
      taxonKey = as.numeric(taxon_key), hasCoordinate = TRUE,
      eventDate = event_date, limit = limit, ...
    )
    if (is.null(res$data) || nrow(res$data) == 0) return(data.frame())
    as.data.frame(res$data)
  }

  report(0.1, "Downloading living specimens...")
  living <- get(living_limit, basisOfRecord = "LIVING_SPECIMEN")
  report(0.3, "Downloading reference records...")
  other <- get(other_limit)

  gbif_standardise(dplyr::bind_rows(living, other))
}

# Apply the user's filters and record how many rows survive each step.
gbif_apply_filters <- function(df, include_synonyms = FALSE, exclude_inat = FALSE, date_range = NULL,
                               taxon_name = NULL, require_name_match = TRUE) {
  steps <- list(raw = nrow(df))
  if (nrow(df) == 0) return(list(data = df, steps = steps))

  # Issue #61: the living query and the unfiltered query overlap, so every living
  # specimen appeared twice and was counted twice as "G". Dedupe first.
  df <- dplyr::distinct(df, gbifID, .keep_all = TRUE)
  steps$deduplicated <- nrow(df)

  df <- dplyr::filter(df, !is.na(decimalLatitude), !is.na(decimalLongitude))
  steps$with_coordinates <- nrow(df)

  # The taxonKey query returns whatever GBIF's backbone matching assigned to the
  # key. Check the record's own interpreted scientific name against the name
  # that was selected, so records GBIF re-assigned (fuzzy or higher-rank matches)
  # are dropped rather than silently attributed to this taxon. With "include
  # synonyms" on, a record filed under a synonym is kept when the accepted name
  # GBIF resolves it to is the selected taxon (audit M-4); without this the
  # synonym toggle did nothing while the name check was on.
  if (isTRUE(require_name_match) && !is.null(taxon_name) && nzchar(taxon_name)) {
    keep <- gbif_name_matches(df, taxon_name)
    if (isTRUE(include_synonyms)) keep <- keep | gbif_accepted_name_matches(df, taxon_name)
    df <- df[keep, , drop = FALSE]
    steps$scientific_name_matches <- nrow(df)
  }

  # GBIF's taxonomicStatus says how the record's *name* matched the backbone.
  # Keeping only ACCEPTED drops records filed under synonyms (and the rare
  # DOUBTFUL / NA matches).
  if (!isTRUE(include_synonyms) && "taxonomicStatus" %in% names(df)) {
    df <- dplyr::filter(df, taxonomicStatus == "ACCEPTED")
    steps$accepted_names_only <- nrow(df)
  }

  if (isTRUE(exclude_inat) && "datasetKey" %in% names(df)) {
    df <- dplyr::filter(df, is.na(datasetKey) | datasetKey != INAT_DATASET_KEY)
    steps$without_inaturalist <- nrow(df)
  }

  if ("basisOfRecord" %in% names(df)) {
    df <- dplyr::filter(df, !basisOfRecord %in% "FOSSIL_SPECIMEN")
    steps$without_fossils <- nrow(df)
  }

  if (!is.null(date_range) && length(date_range) == 2 && !any(is.na(date_range))) {
    start <- as.Date(date_range[1]); end <- as.Date(date_range[2])
    parsed <- gbif_parse_date(df$eventDate)
    df <- df[!is.na(parsed) & parsed >= start & parsed <= end, , drop = FALSE]
    steps$in_date_range <- nrow(df)
  }

  list(data = df, steps = steps)
}

# Spatially spread subset (issue #58): deterministic farthest-point sampling.
# Start from the most recent record, then repeatedly add the record farthest
# from everything already chosen. Longitude is scaled by cos(latitude) so
# distances are roughly equal-area at any latitude. Records at locations that
# are already represented (distance 0) are only used to fill leftover slots, in
# most-recent order.
# Reproducible by construction: no random numbers, and every tie (equal dates,
# equal distances) goes to the earlier row. GBIF returns rows in a fixed order
# (newest year, then January to December, then gbifID), so the same records on
# GBIF give the same selection in any session.
select_spatially_spread <- function(df, n) {
  if (nrow(df) <= n) return(df)
  spatial_spread_order(df, n)
}

# The same selection as an ordering: the first `n` rows of the result are the
# spatially spread subset, in the order they were picked. With n = nrow(df)
# every row is ranked, which is what the yearly spread needs (audit M-5).
spatial_spread_order <- function(df, n = nrow(df)) {
  if (nrow(df) <= 1) return(df)
  n <- min(n, nrow(df))
  df <- dplyr::arrange(df, dplyr::desc(gbif_parse_date(eventDate)))
  lat <- as.numeric(df$decimalLatitude)
  lon <- as.numeric(df$decimalLongitude)
  x <- lon * cos(mean(lat, na.rm = TRUE) * pi / 180)
  y <- lat
  ok <- !is.na(x) & !is.na(y)

  chosen <- 1L
  min_d <- (x - x[1])^2 + (y - y[1])^2
  min_d[!ok] <- -Inf
  min_d[1] <- -Inf
  while (length(chosen) < n) {
    j <- which.max(min_d)
    if (!is.finite(min_d[j]) || min_d[j] <= 0) break     # every remaining location is already covered
    chosen <- c(chosen, j)
    min_d <- pmin(min_d, (x - x[j])^2 + (y - y[j])^2)
    min_d[j] <- -Inf
  }
  if (length(chosen) < n) {
    chosen <- c(chosen, setdiff(seq_len(nrow(df)), chosen)[seq_len(n - length(chosen))])
  }
  df[chosen, , drop = FALSE]
}

# Pick at most `limit` records: every living specimen first (G), then reference
# records (H) chosen by `method` - "gbif" (the order GBIF returned them, which
# is what the standard download gives: newest year first, then January to
# December within the year, then gbifID), "random", or "spatial" (see
# select_spatially_spread; the sidebar's default, GBIF_DEFAULT_SELECTION).
# "Most recent first" was removed in T-10: it sorted the pool, and the pool is
# the first records in GBIF's order, so for a well-recorded taxon it returned
# mid-year records rather than the most recent ones. When a date range was
# applied (`yearly_spread`), the reference records are first ordered by
# `method`, then the first record of each year in that order is taken so the
# range is spread evenly, and the remaining slots are filled in the same order.
# The method therefore still decides which records are kept (audit M-5: the
# yearly spread used to replace it, so every method returned GBIF order).
gbif_select_records <- function(df, limit, method = c("gbif", "random", "spatial"),
                                yearly_spread = FALSE, random = NULL) {
  if (isTRUE(random)) method <- "random"          # backwards compatibility
  method <- match.arg(method)
  if (nrow(df) == 0 || limit <= 0) return(df[0, , drop = FALSE])
  is_living <- df$basisOfRecord %in% "LIVING_SPECIMEN"
  living <- dplyr::slice_head(df[is_living, , drop = FALSE], n = min(limit, sum(is_living)))
  other  <- df[!is_living, , drop = FALSE]

  remaining <- limit - nrow(living)
  if (remaining <= 0 || nrow(other) == 0) return(living)

  n_pick <- min(remaining, nrow(other))
  if (isTRUE(yearly_spread)) {
    ordered <- switch(method,
      random  = other[sample.int(nrow(other)), , drop = FALSE],
      spatial = spatial_spread_order(other),
      other
    )
    year_val <- suppressWarnings(as.integer(substr(ordered$eventDate, 1, 4)))
    first_of_year <- !duplicated(year_val)
    picked <- dplyr::bind_rows(ordered[first_of_year, , drop = FALSE], ordered[!first_of_year, , drop = FALSE]) |>
      dplyr::slice_head(n = n_pick)
  } else if (method == "random") {
    picked <- dplyr::slice_sample(other, n = n_pick)
  } else if (method == "spatial") {
    picked <- select_spatially_spread(other, n = n_pick)
  } else {
    picked <- dplyr::slice_head(other, n = n_pick)
  }
  dplyr::bind_rows(living, picked)
}

# Map GBIF occurrence columns onto the app's canonical working-dataset schema.
gbif_to_schema <- function(df) {
  if (nrow(df) == 0) return(data.frame())
  get <- function(col) if (col %in% names(df)) as.character(df[[col]]) else rep(NA_character_, nrow(df))
  data.frame(
    `Accession Number`       = get("gbifID"),
    `Taxon Name`             = get("scientificName"),
    `Current Germplasm Type` = ifelse(get("basisOfRecord") %in% "LIVING_SPECIMEN", "G", "H"),
    `Collection Date`        = get("eventDate"),
    Latitude                 = as.numeric(df$decimalLatitude),
    Longitude                = as.numeric(df$decimalLongitude),
    Locality                 = get("stateProvince"),
    Collector                = get("recordedBy"),
    source                   = "GBIF",
    check.names = FALSE
  ) |> dplyr::mutate(index = dplyr::row_number())
}

# Whole pipeline. `mode` "auto" picks the standard (exact) download unless the
# method or a pool option needs the oversampled pool (see
# gbif_is_standard_request). `method` defaults to "gbif" here; the sidebar
# passes its own default, GBIF_DEFAULT_SELECTION.
# `pool` lets the caller reuse a previously downloaded raw pool (the controls
# module caches it so re-gathering with the same request does not hit GBIF
# again).
gbif_gather <- function(taxon_key, limit, include_synonyms = FALSE, exclude_inat = FALSE,
                        date_range = NULL, method = "gbif", pool = NULL,
                        taxon_name = NULL, require_name_match = TRUE,
                        mode = c("auto", "standard", "advanced"),
                        fetch = gbif_fetch, fetch_standard = gbif_fetch_standard,
                        progress = NULL, random = NULL) {
  if (isTRUE(random)) method <- "random"          # backwards compatibility
  mode <- match.arg(mode)
  if (mode == "auto") {
    mode <- if (gbif_is_standard_request(exclude_inat, date_range, method)) "standard" else "advanced"
  }
  report <- function(v, d) if (is.function(progress)) progress(v, d)
  event_date <- if (!is.null(date_range) && !any(is.na(date_range))) {
    paste(format(as.Date(date_range), "%Y-%m-%d"), collapse = ",")
  } else NULL

  # The app-side filters that apply in BOTH modes. In standard mode they run on
  # each downloaded page so rejected rows are replaced before the download ends.
  filter_pool <- function(df) {
    gbif_apply_filters(df, include_synonyms = include_synonyms,
                       exclude_inat = exclude_inat, date_range = date_range,
                       taxon_name = taxon_name, require_name_match = require_name_match)
  }

  if (is.null(pool)) {
    if (mode == "standard") {
      pool <- fetch_standard(taxon_key, limit = limit, progress = progress,
                             keep = function(df) df$gbifID %in% filter_pool(df)$data$gbifID)
    } else {
      limits <- gbif_pool_limits(limit)
      pool <- fetch(taxon_key, living_limit = limits$living, other_limit = limits$other,
                    event_date = event_date, progress = progress)
    }
  }

  report(0.6, "Applying filters...")
  filtered <- filter_pool(pool)
  selected <- gbif_select_records(filtered$data, limit = limit, method = method,
                                  yearly_spread = !is.null(date_range))
  report(0.8, "Formatting downloaded records...")
  data <- gbif_to_schema(selected)

  steps <- filtered$steps
  steps$selected <- nrow(selected)
  list(
    data  = data,
    pool  = pool,
    steps = steps,
    mode  = mode,
    limit = limit,                 # what was asked for (steps$raw is what came back)
    n_g   = sum(data$`Current Germplasm Type` == "G"),
    n_h   = sum(data$`Current Germplasm Type` == "H")
  )
}
