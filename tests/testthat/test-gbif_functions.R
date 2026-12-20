# Offline tests of the GBIF pipeline on a saved response pool
# (tests/testthat/fixtures/gbif_magnolia_fraseri.rds, see make_gbif_fixture.R).
pool <- readRDS(fixture_path("gbif_magnolia_fraseri.rds"))
api_counts <- attr(pool, "api_counts")
TAXON <- attr(pool, "canonical_name")

# A pool with the issue-#61 shape: every living specimen present twice.
duplicated_pool <- dplyr::bind_rows(pool, pool[pool$basisOfRecord == "LIVING_SPECIMEN", ])

test_that("fixture has the expected shape", {
  expect_true(all(GBIF_RAW_FIELDS %in% names(pool)))
  expect_gt(nrow(pool), 500)
  expect_equal(sum(pool$basisOfRecord == "LIVING_SPECIMEN"), api_counts$living)
})

test_that("gbif_pool_limits scales with the slider and is capped", {
  expect_equal(gbif_pool_limits(200), list(living = 400, other = 1000))
  expect_equal(gbif_pool_limits(1000), list(living = 2000, other = 2000))
  expect_equal(gbif_pool_limits(0), list(living = 200, other = 500))
})

test_that("filters de-duplicate by gbifID so G is never double counted (#61)", {
  f <- gbif_apply_filters(duplicated_pool)
  expect_equal(f$steps$raw, nrow(duplicated_pool))
  expect_equal(f$steps$deduplicated, nrow(pool))
  expect_false(any(duplicated(f$data$gbifID)))
  expect_lte(sum(f$data$basisOfRecord == "LIVING_SPECIMEN"), api_counts$living)
})

test_that("record canonical names are built from GBIF's interpreted name fields", {
  d <- data.frame(genus = c("Magnolia", "Magnolia", NA), specificEpithet = c("fraseri", "fraseri", NA),
                  infraspecificEpithet = c(NA, "pyramidata", NA))
  expect_equal(gbif_record_canonical_name(d), c("Magnolia fraseri", "Magnolia fraseri pyramidata", NA))
  expect_equal(gbif_record_canonical_name(data.frame(genus = "Quercus")), "Quercus")
})

test_that("scientific-name matching keeps the selected taxon and its infraspecifics only", {
  canon <- gbif_record_canonical_name(pool)
  m <- gbif_name_matches(pool, TAXON)
  expect_true(all(startsWith(canon[m], TAXON)))
  expect_true(any(canon[m] == "Magnolia fraseri pyramidata"))     # variety of the species is kept
  expect_false(any(canon[m] == "Magnolia pyramidata"))            # a different (synonym) name is not
  expect_equal(sum(!m), sum(canon == "Magnolia pyramidata"))
  v <- gbif_name_matches(pool, "Magnolia fraseri pyramidata")     # infraspecific selection is exact
  expect_true(all(canon[v] == "Magnolia fraseri pyramidata"))
  expect_false(any(gbif_name_matches(pool, "Magnolia grandiflora")))
})

test_that("the name-match filter is on by default and reported as a step", {
  # a record GBIF filed under a different accepted name (a re-assigned match)
  stray <- pool[1, ]
  stray$gbifID <- "stray1"; stray$genus <- "Quercus"; stray$specificEpithet <- "alba"
  stray$infraspecificEpithet <- NA; stray$acceptedScientificName <- "Quercus alba L."
  mixed <- dplyr::bind_rows(pool, stray)
  f <- gbif_apply_filters(mixed, taxon_name = TAXON)
  expect_equal(f$steps$scientific_name_matches, sum(gbif_name_matches(pool, TAXON)))
  expect_false("stray1" %in% f$data$gbifID)
  off <- gbif_apply_filters(mixed, taxon_name = TAXON, require_name_match = FALSE)
  expect_null(off$steps$scientific_name_matches)
  expect_true("stray1" %in% off$data$gbifID)
  expect_gt(nrow(off$data), nrow(f$data))
  none <- gbif_apply_filters(pool, taxon_name = NULL)              # no name known -> no filtering
  expect_null(none$steps$scientific_name_matches)
})

test_that("synonym toggle changes the record count and default excludes them", {
  with_syn <- gbif_apply_filters(pool, include_synonyms = TRUE)
  without  <- gbif_apply_filters(pool, include_synonyms = FALSE)
  n_syn <- sum(pool$taxonomicStatus != "ACCEPTED")
  expect_gt(n_syn, 0)
  expect_equal(nrow(without$data), nrow(with_syn$data) - n_syn)
  expect_true(all(without$data$taxonomicStatus == "ACCEPTED"))
  expect_null(with_syn$steps$accepted_names_only)
})

test_that("iNaturalist, fossil and date filters work", {
  inat <- gbif_apply_filters(pool, exclude_inat = TRUE)
  expect_false(any(inat$data$datasetKey %in% INAT_DATASET_KEY))
  expect_equal(inat$steps$without_inaturalist, nrow(inat$data))

  fossil_pool <- pool
  fossil_pool$basisOfRecord[1:3] <- "FOSSIL_SPECIMEN"
  expect_false(any(gbif_apply_filters(fossil_pool)$data$basisOfRecord == "FOSSIL_SPECIMEN"))

  # fixture years are 2010, 2011 and 2023-2026: this range keeps some, not all (L-13)
  dated <- gbif_apply_filters(pool, date_range = as.Date(c("2023-01-01", "2024-12-31")))
  expect_gt(nrow(dated$data), 0)
  expect_lt(nrow(dated$data), nrow(pool))
  yrs <- as.integer(substr(dated$data$eventDate, 1, 4))
  expect_true(all(yrs >= 2023 & yrs <= 2024))
  expect_equal(dated$steps$in_date_range, nrow(dated$data))
})

test_that("eventDate parsing tolerates GBIF's partial dates, times and ranges (#72)", {
  expect_equal(
    gbif_parse_date(c("2011-08-14", "2026-04-08T08:59:10", "2026-01-15T20:28",
                      "2018-11-27/2018-11-30", "2023-07", "2018", "", NA, "garbage")),
    as.Date(c("2011-08-14", "2026-04-08", "2026-01-15",
              "2018-11-27", "2023-07-01", "2018-01-01", NA, NA, NA))
  )
  expect_equal(gbif_parse_date(character(0)), as.Date(character(0)))
})

test_that("a partial eventDate at the top of the pool does not break a date-filtered download (#72)", {
  # The report that found this: Quercus alba, 200 records, date filter, exclude
  # iNaturalist, require name match, spatially spread. The pool's first record
  # happened to carry a year-only eventDate.
  partial_pool <- pool
  partial_pool$eventDate[1] <- "2018"
  survivors <- gbif_apply_filters(pool, taxon_name = TAXON)$data$gbifID
  kept_row <- which(pool$gbifID %in% survivors & pool$basisOfRecord != "LIVING_SPECIMEN")[1]
  partial_pool$eventDate[kept_row] <- "2023-07"
  range <- as.Date(c("2018-11-27", "2026-10-05"))

  expect_no_error(res <- gbif_apply_filters(partial_pool, taxon_name = TAXON, date_range = range))
  expect_false(partial_pool$gbifID[1] %in% res$data$gbifID)         # "2018" -> 2018-01-01, before the range
  expect_true(partial_pool$gbifID[kept_row] %in% res$data$gbifID)   # "2023-07" -> 2023-07-01, inside it

  expect_no_error(
    out <- gbif_gather(attr(pool, "taxon_key"), limit = 200, exclude_inat = TRUE,
                       date_range = range, method = "spatial", pool = partial_pool,
                       taxon_name = TAXON)
  )
  expect_gt(nrow(out$data), 0)
  expect_equal(out$mode, "advanced")
})

test_that("selection takes every living specimen first, then references by the chosen method, up to the limit", {
  f <- gbif_apply_filters(pool)$data
  n_liv <- sum(f$basisOfRecord == "LIVING_SPECIMEN")
  for (method in c("gbif", "random", "spatial")) {
    sel <- gbif_select_records(f, limit = 50, method = method)
    expect_equal(nrow(sel), 50)
    expect_equal(sum(sel$basisOfRecord == "LIVING_SPECIMEN"), n_liv)
    expect_equal(sel$basisOfRecord[seq_len(n_liv)], rep("LIVING_SPECIMEN", n_liv))   # G first
    expect_false(any(duplicated(sel$gbifID)))
  }
  expect_equal(nrow(gbif_select_records(f, limit = 0)), 0)
  expect_equal(nrow(gbif_select_records(f, limit = 1e6)), nrow(f))
  # default method keeps the pool's own order (what a standard download returns)
  g <- gbif_select_records(f, limit = 50)
  h_ids <- f$gbifID[f$basisOfRecord != "LIVING_SPECIMEN"]
  expect_equal(g$gbifID[g$basisOfRecord != "LIVING_SPECIMEN"], h_ids[seq_len(50 - n_liv)])
  # a limit smaller than the number of living specimens still returns exactly `limit`
  expect_equal(nrow(gbif_select_records(f, limit = n_liv - 1)), n_liv - 1)
  # "Most recent first" was removed (T-10): it is no longer a method
  expect_error(gbif_select_records(f, limit = 50, method = "recent"))
})

test_that("random and yearly-spread selection return the right number of rows", {
  f <- gbif_apply_filters(pool)$data
  r <- gbif_select_records(f, limit = 40, method = "random")
  expect_equal(nrow(r), 40)
  expect_equal(nrow(gbif_select_records(f, limit = 40, random = TRUE)), 40)   # legacy flag
  y <- gbif_select_records(f, limit = 40, yearly_spread = TRUE)
  expect_equal(nrow(y), 40)
  expect_false("year_val" %in% names(y))
  # yearly spread: reference records cover every year available in the pool
  # (or one per selected row if there are more years than slots)
  h_pool <- f[f$basisOfRecord != "LIVING_SPECIMEN", ]
  years_available <- length(unique(substr(h_pool$eventDate, 1, 4)))
  years_selected  <- length(unique(substr(y$eventDate[y$basisOfRecord != "LIVING_SPECIMEN"], 1, 4)))
  expect_equal(years_selected, min(years_available, sum(y$basisOfRecord != "LIVING_SPECIMEN")))
})

test_that("gbif_to_schema maps onto the canonical working-dataset columns", {
  d <- gbif_to_schema(pool[1:20, ])
  expect_equal(names(d), c("Accession Number", "Taxon Name", "Current Germplasm Type", "Collection Date",
                           "Latitude", "Longitude", "Locality", "Collector", "source", "index"))
  expect_true(all(d$`Current Germplasm Type` %in% c("G", "H")))
  expect_true(all(d$source == "GBIF"))
  expect_equal(d$index, 1:20)
  expect_equal(nrow(gbif_to_schema(pool[0, ])), 0)
  merged <- merge_and_index(data.frame(), d)
  expect_equal(nrow(merged), 20)
})

test_that("gbif_gather runs the whole chain from a pool and reports honest counts", {
  fake_fetch <- function(...) stop("network must not be used when a pool is supplied")
  g <- gbif_gather(3153619, limit = 100, pool = duplicated_pool, fetch = fake_fetch)
  expect_equal(nrow(g$data), 100)
  expect_equal(g$n_g, api_counts$living)          # the #61 acceptance criterion
  expect_equal(g$n_g + g$n_h, 100)
  expect_equal(g$steps$selected, 100)
  expect_identical(g$pool, duplicated_pool)
})

# A fake rgbif::occ_search() that serves pages of the fixture pool (plus a few
# fossils) honouring basisOfRecord (";"-separated), limit and start, and
# counting requests - so the standard download can be tested offline.
make_fake_occ <- function(source_pool) {
  fossils <- source_pool[1:3, ]; fossils$gbifID <- paste0("fossil", 1:3); fossils$basisOfRecord <- "FOSSIL_SPECIMEN"
  index <- dplyr::bind_rows(fossils, source_pool)
  calls <- list()
  occ <- function(taxonKey, hasCoordinate, basisOfRecord, limit, start = 0, ...) {
    calls[[length(calls) + 1]] <<- list(basisOfRecord = basisOfRecord, limit = limit, start = start)
    hits <- index[index$basisOfRecord %in% strsplit(basisOfRecord, ";")[[1]], ]
    page <- hits[seq_len(nrow(hits)) > start & seq_len(nrow(hits)) <= start + limit, ]
    list(data = page, meta = list(count = nrow(hits)))
  }
  list(occ = occ, calls = function() calls, index = index)
}

test_that("standard download returns exactly the slider count: all living first, then non-living non-fossil", {
  fake <- make_fake_occ(pool)
  got <- gbif_fetch_standard(3153619, limit = 100, occ = fake$occ)
  expect_equal(nrow(got), 100)
  expect_equal(sum(got$basisOfRecord == "LIVING_SPECIMEN"), api_counts$living)   # every living specimen
  expect_false(any(got$basisOfRecord == "FOSSIL_SPECIMEN"))                    # excluded by the query
  expect_false(any(duplicated(got$gbifID)))
  expect_equal(attr(got, "requests"), 2)                                         # one living + one reference request
  calls <- fake$calls()
  expect_equal(calls[[1]]$basisOfRecord, "LIVING_SPECIMEN")
  expect_equal(calls[[1]]$limit, 100)
  expect_equal(calls[[2]]$basisOfRecord, paste(GBIF_REFERENCE_BASES, collapse = ";"))
  expect_equal(calls[[2]]$limit, 100 - api_counts$living)                       # only the shortfall
  expect_true(all(GBIF_RAW_FIELDS %in% names(got)))
  # reference records come in GBIF's order
  ref_ids <- fake$index$gbifID[fake$index$basisOfRecord %in% GBIF_REFERENCE_BASES]
  expect_equal(got$gbifID[got$basisOfRecord != "LIVING_SPECIMEN"], ref_ids[seq_len(100 - api_counts$living)])
})

test_that("standard download tops up when a filter rejects rows, and stops when GBIF runs out", {
  fake <- make_fake_occ(pool)
  reject_synonyms <- function(df) df$taxonomicStatus == "ACCEPTED"
  n_syn_first_page <- sum(pool$taxonomicStatus != "ACCEPTED")
  expect_gt(n_syn_first_page, 0)
  got <- gbif_fetch_standard(3153619, limit = nrow(pool) - 5, keep = reject_synonyms, occ = fake$occ)
  expect_equal(nrow(got), nrow(pool) - 5)                    # still exact
  expect_true(all(got$taxonomicStatus == "ACCEPTED"))
  expect_gt(attr(got, "requests"), 2)                        # needed a top-up request
  # more requested than exist: returns everything available, no endless paging
  fake2 <- make_fake_occ(pool)
  all_of_it <- gbif_fetch_standard(3153619, limit = 5000, occ = fake2$occ)
  expect_equal(nrow(all_of_it), nrow(pool))
  expect_lte(attr(all_of_it, "requests"), 2)
  expect_equal(nrow(gbif_fetch_standard(3153619, limit = 0, occ = fake2$occ)), 0)
  # a slider below the living count returns only that many living specimens
  fake3 <- make_fake_occ(pool)
  few <- gbif_fetch_standard(3153619, limit = 4, occ = fake3$occ)
  expect_equal(nrow(few), 4)
  expect_true(all(few$basisOfRecord == "LIVING_SPECIMEN"))
  expect_equal(attr(few, "requests"), 1)
})

test_that("gbif_gather picks the standard download unless an advanced option is set", {
  expect_true(gbif_is_standard_request())
  expect_false(gbif_is_standard_request(exclude_inat = TRUE))
  expect_false(gbif_is_standard_request(date_range = as.Date(c("2000-01-01", "2020-01-01"))))
  expect_false(gbif_is_standard_request(method = "random"))
  expect_false(gbif_is_standard_request(method = "spatial"))

  used <- NULL
  std <- function(taxon_key, limit, keep = NULL, progress = NULL, ...) { used <<- "standard"; pool[seq_len(limit), ] }
  adv <- function(...) { used <<- "advanced"; pool }
  g <- gbif_gather(3153619, limit = 120, include_synonyms = TRUE, taxon_name = NULL,
                   fetch = adv, fetch_standard = std)
  expect_equal(used, "standard"); expect_equal(g$mode, "standard"); expect_equal(nrow(g$data), 120)
  g <- gbif_gather(3153619, limit = 120, exclude_inat = TRUE, fetch = adv, fetch_standard = std)
  expect_equal(used, "advanced"); expect_equal(g$mode, "advanced")
  g <- gbif_gather(3153619, limit = 120, method = "random", fetch = adv, fetch_standard = std)
  expect_equal(used, "advanced")
  g <- gbif_gather(3153619, limit = 120, mode = "advanced", fetch = adv, fetch_standard = std)
  expect_equal(used, "advanced")
  # in standard mode the name-match / synonym filters are applied while downloading
  seen_keep <- NULL
  std2 <- function(taxon_key, limit, keep = NULL, progress = NULL, ...) { seen_keep <<- keep; pool[seq_len(limit), ] }
  gbif_gather(3153619, limit = 50, taxon_name = TAXON, fetch_standard = std2)
  expect_true(is.function(seen_keep))
  k <- seen_keep(pool)
  expect_equal(sum(k), nrow(gbif_apply_filters(pool, taxon_name = TAXON)$data))
})

test_that("gbif_gather fetches the advanced pool when no pool is supplied and passes the pool limits through", {
  seen <- NULL
  fake_fetch <- function(taxon_key, living_limit, other_limit, event_date = NULL, progress = NULL) {
    seen <<- list(taxon_key = taxon_key, living_limit = living_limit, other_limit = other_limit, event_date = event_date)
    pool
  }
  g <- gbif_gather(3153619, limit = 200, date_range = as.Date(c("1900-01-01", "2030-12-31")), fetch = fake_fetch)
  expect_equal(seen$taxon_key, 3153619)
  expect_equal(seen$living_limit, 400)
  expect_equal(seen$other_limit, 1000)
  expect_equal(seen$event_date, "1900-01-01,2030-12-31")
  expect_equal(nrow(g$data), 200)

  empty <- gbif_gather(1, limit = 200, fetch = function(...) data.frame(),
                       fetch_standard = function(...) data.frame())
  expect_equal(nrow(empty$data), 0)
  expect_equal(empty$steps$raw, 0)
})

# Synthetic clustered pool for the spatial-spread selection (#58)
make_clustered_pool <- function(n_clusters = 6, per_cluster = 25, seed = 42) {
  set.seed(seed)
  centres <- data.frame(lat = runif(n_clusters, 25, 48), lon = runif(n_clusters, -120, -70))
  rows <- do.call(rbind, lapply(seq_len(n_clusters), function(i) data.frame(
    gbifID = paste0(i, "_", seq_len(per_cluster)),
    decimalLatitude = centres$lat[i] + rnorm(per_cluster, sd = 0.05),
    decimalLongitude = centres$lon[i] + rnorm(per_cluster, sd = 0.05),
    eventDate = sprintf("%d-06-01", sample(1990:2024, per_cluster, replace = TRUE)),
    basisOfRecord = "PRESERVED_SPECIMEN", cluster = i, stringsAsFactors = FALSE
  )))
  rows
}
mean_nn_distance <- function(df) {
  m <- as.matrix(dist(cbind(df$decimalLongitude, df$decimalLatitude)))
  diag(m) <- Inf
  mean(apply(m, 1, min))
}

test_that("select_spatially_spread covers every spatial cluster, starting from the newest record (#58)", {
  p <- make_clustered_pool()
  s <- select_spatially_spread(p, n = 6)
  expect_equal(nrow(s), 6)
  expect_equal(sort(s$cluster), 1:6)                       # every cluster represented once
  expect_equal(s$eventDate[1], max(p$eventDate))           # seeded with the most recent record
  expect_identical(select_spatially_spread(p, n = 1000), p)  # nothing to thin
  expect_equal(nrow(select_spatially_spread(p, n = 40)), 40) # more slots than clusters still fills up
  expect_false(any(duplicated(select_spatially_spread(p, n = 40)$gbifID)))

  # duplicate locations only fill leftover slots
  dup <- p[rep(1, 10), ]; dup$gbifID <- paste0("d", 1:10)
  s2 <- select_spatially_spread(rbind(p, dup), n = 6)
  expect_equal(sort(s2$cluster), 1:6)
})

test_that("spatially spread selection is more dispersed than random or most-recent", {
  p <- make_clustered_pool()
  spatial <- select_spatially_spread(p, n = 6)
  recent  <- p |> dplyr::arrange(dplyr::desc(eventDate)) |> dplyr::slice_head(n = 6)
  set.seed(7); random <- p[sample(nrow(p), 6), ]
  expect_gt(mean_nn_distance(spatial), mean_nn_distance(random))
  expect_gte(mean_nn_distance(spatial), mean_nn_distance(recent))
})

test_that("gbif_select_records(method = 'spatial') keeps G first and honours the limit", {
  p <- make_clustered_pool()
  p$basisOfRecord[1:3] <- "LIVING_SPECIMEN"
  s <- gbif_select_records(p, limit = 9, method = "spatial")
  expect_equal(nrow(s), 9)
  expect_equal(sum(s$basisOfRecord == "LIVING_SPECIMEN"), 3)
  expect_equal(length(unique(s$cluster[s$basisOfRecord != "LIVING_SPECIMEN"])), 6)
  expect_error(gbif_select_records(p, limit = 5, method = "nope"))
})


# --- T-06 (audit M-3, M-4, M-5) ---------------------------------------------------

test_that("every GBIF request carries a timeout (M-3)", {
  expect_gt(GBIF_CURLOPTS$timeout_ms, 0)
  expect_gt(GBIF_CURLOPTS$connecttimeout_ms, 0)
  seen <- NULL
  out <- gbif_occ_search(taxonKey = 1, limit = 0, .search = function(...) { seen <<- list(...); "ok" })
  expect_equal(out, "ok")
  expect_identical(seen$curlopts, GBIF_CURLOPTS)
  expect_equal(seen$taxonKey, 1)
  # the three callers go through the wrapper by default
  expect_identical(formals(gbif_fetch_standard)$occ, quote(gbif_occ_search))
  expect_identical(formals(gbif_fetch)$occ, quote(gbif_occ_search))
  expect_identical(formals(gbif_counts)$occ, quote(gbif_occ_search))
  # and nothing else in the pipeline calls rgbif directly
  src <- readLines(file.path(app_root, "R", "gbif_functions.R"), warn = FALSE)
  code <- src[!grepl("^\\s*#", src)]
  expect_equal(sum(grepl("rgbif::occ_search", code, fixed = TRUE)), 1)
})

test_that("gbif_counts and gbif_fetch use the injected search function", {
  calls <- 0
  fake <- function(...) { calls <<- calls + 1; list(meta = list(count = 7L), data = NULL) }
  expect_equal(gbif_counts(1, occ = fake), list(total = 7L, living = 7L, inat = 7L))
  expect_equal(calls, 3)
  timed_out <- function(...) stop("Timeout was reached")
  expect_true(all(is.na(unlist(gbif_counts(1, occ = timed_out)))))    # a timeout degrades to NA counts
  expect_error(gbif_fetch(1, living_limit = 10, other_limit = 10, occ = timed_out), "Timeout")
})

test_that("including synonyms brings synonym records back with the name check on (M-4)", {
  syn_ids <- pool$gbifID[pool$taxonomicStatus != "ACCEPTED"]
  expect_gt(length(syn_ids), 0)
  without <- gbif_apply_filters(pool, taxon_name = TAXON, include_synonyms = FALSE)
  with    <- gbif_apply_filters(pool, taxon_name = TAXON, include_synonyms = TRUE)
  expect_false(any(syn_ids %in% without$data$gbifID))
  expect_true(all(syn_ids %in% with$data$gbifID))
  expect_equal(nrow(with$data), nrow(without$data) + length(syn_ids))

  # only synonyms OF THE SELECTED TAXON come back
  other <- pool[pool$gbifID %in% syn_ids[1], ]
  other$gbifID <- "othersyn"; other$acceptedScientificName <- "Magnolia macrophylla Michx."
  res <- gbif_apply_filters(dplyr::bind_rows(pool, other), taxon_name = TAXON, include_synonyms = TRUE)
  expect_false("othersyn" %in% res$data$gbifID)
})

test_that("accepted-name matching ignores authorship and rank markers", {
  d <- data.frame(acceptedScientificName = c(
    "Magnolia fraseri Walter", "Magnolia fraseri var. pyramidata (W.Bartram) Pamp.",
    "Magnolia fraseriana Hort.", "Magnolia macrophylla Michx.", NA))
  expect_equal(gbif_accepted_name_matches(d, "Magnolia fraseri"), c(TRUE, TRUE, FALSE, FALSE, FALSE))
  expect_equal(gbif_accepted_name_matches(d, "Magnolia fraseri pyramidata"), c(FALSE, TRUE, FALSE, FALSE, FALSE))
  expect_equal(gbif_accepted_name_matches(data.frame(x = 1:2), "Magnolia fraseri"), c(FALSE, FALSE))
})

test_that("a date filter no longer overrides the reference-selection method (M-5)", {
  f <- gbif_apply_filters(pool)$data
  h_ids <- function(sel) sel$gbifID[sel$basisOfRecord != "LIVING_SPECIMEN"]
  pick <- function(method) gbif_select_records(f, limit = 60, method = method, yearly_spread = TRUE)

  by_gbif <- pick("gbif"); by_spatial <- pick("spatial")
  set.seed(1); r1 <- pick("random"); set.seed(2); r2 <- pick("random")
  for (sel in list(by_gbif, by_spatial, r1)) {
    expect_equal(nrow(sel), 60)
    expect_false(any(duplicated(sel$gbifID)))
    expect_false("year_val" %in% names(sel))
  }
  expect_false(setequal(h_ids(by_spatial), h_ids(by_gbif)))
  expect_false(setequal(h_ids(r1), h_ids(r2)))                       # "differs on every run"
  expect_gt(mean_nn_distance(by_spatial[by_spatial$basisOfRecord != "LIVING_SPECIMEN", ]),
            mean_nn_distance(by_gbif[by_gbif$basisOfRecord != "LIVING_SPECIMEN", ]))

  # every method still covers every year in the pool first
  h_pool <- f[f$basisOfRecord != "LIVING_SPECIMEN", ]
  n_years <- length(unique(substr(h_pool$eventDate, 1, 4)))
  for (sel in list(by_gbif, by_spatial, r1)) {
    expect_equal(length(unique(substr(sel$eventDate[sel$basisOfRecord != "LIVING_SPECIMEN"], 1, 4))), n_years)
  }
  # end to end: gbif_gather with a date range honours the method
  range <- as.Date(c("1900-01-01", "2030-12-31"))
  g_gbif <- gbif_gather(3153619, limit = 60, date_range = range, method = "gbif", pool = pool)
  g_spat <- gbif_gather(3153619, limit = 60, date_range = range, method = "spatial", pool = pool)
  expect_false(setequal(g_gbif$data$`Accession Number`, g_spat$data$`Accession Number`))
})

test_that("gbif_gather reports the number of records asked for (L-5)", {
  g <- gbif_gather(3153619, limit = 100, pool = pool)
  expect_equal(g$limit, 100)
})


# --- T-10: spatially spread is the default, and it is reproducible --------------------

test_that("spatially spread selection returns the same records every time, whatever the RNG state (T-10)", {
  f <- gbif_apply_filters(pool, taxon_name = TAXON)$data
  set.seed(1);   a <- gbif_select_records(f, limit = 200, method = "spatial")
  set.seed(999); b <- gbif_select_records(f, limit = 200, method = "spatial")
  expect_identical(a$gbifID, b$gbifID)

  # end to end from the same downloaded pool, as two separate sessions would get it
  set.seed(1); g1 <- gbif_gather(3153619, limit = 200, method = "spatial", pool = pool, taxon_name = TAXON)
  set.seed(2); g2 <- gbif_gather(3153619, limit = 200, method = "spatial", pool = pool, taxon_name = TAXON)
  expect_identical(g1$data, g2$data)
  expect_equal(g1$mode, "advanced")

  # with a date filter (one record per year first) it is still the same every time
  range <- as.Date(c("1900-01-01", "2030-12-31"))
  set.seed(3); d1 <- gbif_gather(3153619, limit = 60, date_range = range, method = "spatial", pool = pool)
  set.seed(4); d2 <- gbif_gather(3153619, limit = 60, date_range = range, method = "spatial", pool = pool)
  expect_identical(d1$data, d2$data)

  # GBIF order is reproducible too; random is the one method that is not
  expect_identical(gbif_select_records(f, 200, "gbif")$gbifID, gbif_select_records(f, 200, "gbif")$gbifID)
  set.seed(1); r1 <- gbif_select_records(f, 200, "random"); set.seed(2); r2 <- gbif_select_records(f, 200, "random")
  expect_false(identical(r1$gbifID, r2$gbifID))
})

test_that("the default reference selection is spatially spread and it is a pool download (T-10)", {
  expect_identical(GBIF_DEFAULT_SELECTION, "spatial")
  expect_true(GBIF_DEFAULT_SELECTION %in% eval(formals(gbif_select_records)$method))
  expect_false(gbif_is_standard_request(method = GBIF_DEFAULT_SELECTION))
  expect_true(gbif_is_standard_request(method = "gbif"))        # GBIF order is still the fast, exact download
})
