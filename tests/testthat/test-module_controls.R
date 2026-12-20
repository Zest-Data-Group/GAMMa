# Server-side behaviour of the controls module, driven with shiny::testServer.
# The GBIF network layer is replaced by the saved fixture pool.
use_app_root()
pool <- readRDS(fixture_path("gbif_magnolia_fraseri.rds"))

# Replace the network layer (sourced into the global env by helper-setup.R)
# for the duration of the calling test.
mock_gbif <- function(env = parent.frame()) {
  originals <- list(gbif_fetch = gbif_fetch, gbif_fetch_standard = gbif_fetch_standard, gbif_counts = gbif_counts)
  assign("gbif_fetch",  function(...) pool, envir = globalenv())
  assign("gbif_fetch_standard", function(taxon_key, limit, ...) pool[seq_len(min(limit, nrow(pool))), ], envir = globalenv())
  assign("gbif_counts", function(...) list(total = nrow(pool), living = 9, inat = 100), envir = globalenv())
  withr::defer(for (nm in names(originals)) assign(nm, originals[[nm]], envir = globalenv()), envir = env)
}

select_magnolia_fraseri <- function(session) {
  session$setInputs(taxon_genus = "Magnolia")
  session$setInputs(taxon_species = "fraseri")
  session$setInputs(taxon_rank = "species")
  session$setInputs(taxon_infra = "")
}

test_that("taxon selectors resolve the accepted GBIF taxon key", {
  analysis_data <- reactiveVal(data.frame()); selected_points <- reactiveVal(numeric(0))
  testServer(controlsModuleServer, args = list(analysis_data = analysis_data, selected_points = selected_points), {
    select_magnolia_fraseri(session)
    expect_equal(selected_taxon_id(), 3153619)
    expect_equal(selected_taxon()$canonicalName, "Magnolia fraseri")
    session$setInputs(taxon_rank = "variety")
    session$setInputs(taxon_infra = "pyramidata")
    expect_equal(selected_taxon_id(), 8091117)
  })
})

test_that("a GBIF-order request runs the standard (exact) download and reports it", {
  mock_gbif()
  analysis_data <- reactiveVal(data.frame()); selected_points <- reactiveVal(numeric(0))
  testServer(controlsModuleServer, args = list(analysis_data = analysis_data, selected_points = selected_points), {
    select_magnolia_fraseri(session)
    session$setInputs(gbif_limit = 100, apply_date_filter = FALSE, exclude_inat = FALSE,
                      include_synonyms = FALSE, reference_selection = "gbif", require_name_match = TRUE)
    session$setInputs(loadGBIF = 1)
    expect_equal(last_gather()$mode, "standard")
    expect_equal(nrow(gbif_cache()$pool), 100)                    # only what was asked for was fetched
    expect_true(startsWith(gbif_cache()$key, "standard|"))
    # the mock cannot top up, so what survives the name-match filter is loaded
    expect_equal(nrow(analysis_data()), nrow(gbif_apply_filters(pool[1:100, ], taxon_name = "Magnolia fraseri")$data))
    expect_equal(sum(analysis_data()$`Current Germplasm Type` == "G"), 9)
    # any other selection method switches to the pool download
    session$setInputs(reference_selection = "spatial")
    session$setInputs(loadGBIF = 2); session$setInputs(confirmLoadGBIF = 1)
    expect_equal(last_gather()$mode, "advanced")
    expect_true(startsWith(gbif_cache()$key, "advanced|"))
    expect_equal(nrow(gbif_cache()$pool), nrow(pool))
  })
})

test_that("gather loads a G-first dataset into analysis_data and records honest counts", {
  mock_gbif()
    analysis_data <- reactiveVal(data.frame()); selected_points <- reactiveVal(numeric(0))
    testServer(controlsModuleServer, args = list(analysis_data = analysis_data, selected_points = selected_points), {
      select_magnolia_fraseri(session)
      session$setInputs(gbif_limit = 150, apply_date_filter = FALSE, exclude_inat = FALSE,
                        include_synonyms = FALSE, reference_selection = "spatial", require_name_match = TRUE)
      session$setInputs(loadGBIF = 1)
      d <- analysis_data()
      expect_equal(nrow(d), 150)
      expect_true(!is.null(last_gather()$steps$scientific_name_matches))
      expect_equal(sum(d$`Current Germplasm Type` == "G"), 9)
      expect_true(all(d$source == "GBIF"))
      expect_equal(d$index, 1:150)
      expect_equal(last_gather()$n_g, 9)
      expect_equal(gbif_cache()$pool, pool)

      # A second gather with GBIF data present asks before overwriting
      session$setInputs(gbif_limit = 50)
      session$setInputs(loadGBIF = 2)
      expect_equal(nrow(analysis_data()), 150)     # unchanged until confirmed
      expect_equal(nrow(gbifData_temp()), 50)
      session$setInputs(confirmLoadGBIF = 1)
      expect_equal(nrow(analysis_data()), 50)
      expect_null(gbifData_temp())
    })
})

test_that("gather merges with uploaded data and keeps upload rows on overwrite", {
  mock_gbif()
    upload <- load_fixture_dataset("upload_sample_small.csv")
    analysis_data <- reactiveVal(upload); selected_points <- reactiveVal(c(1, 2))
    testServer(controlsModuleServer, args = list(analysis_data = analysis_data, selected_points = selected_points), {
      select_magnolia_fraseri(session)
      session$setInputs(gbif_limit = 20, apply_date_filter = FALSE, exclude_inat = FALSE,
                        include_synonyms = FALSE, reference_selection = "spatial")
      session$setInputs(loadGBIF = 1)
      d <- analysis_data()
      expect_equal(nrow(d), 25)
      expect_equal(sum(d$source == "upload"), 5)
      expect_equal(d$index, 1:25)
    })
})

test_that("uploading a file loads it and a missing-column file loads nothing", {
  analysis_data <- reactiveVal(data.frame()); selected_points <- reactiveVal(numeric(0))
  testServer(controlsModuleServer, args = list(analysis_data = analysis_data, selected_points = selected_points), {
    session$setInputs(uploadData = fixture_file("upload_sample_missing_2_cols.csv"))
    expect_equal(nrow(analysis_data()), 0)
    expect_equal(upload_status()$type, "error")            # #32: the failure is shown
    expect_match(upload_status()$text, "Missing columns")
    session$setInputs(uploadData = fixture_file("upload_sample_small.csv"))
    expect_equal(nrow(analysis_data()), 5)
    expect_true(all(analysis_data()$source == "upload"))
    expect_equal(upload_status()$type, "success")
    session$setInputs(uploadData = fixture_file("upload_sample_manual_15miss_coords.csv"))
    session$setInputs(confirmloadUpload = 1)
    expect_equal(upload_status()$type, "warning")
    expect_equal(nrow(analysis_data()), 200)
    # another upload triggers the overwrite modal; confirming replaces the rows
    session$setInputs(uploadData = fixture_file("Magnolia_acuminata_data_small.csv"))
    expect_equal(nrow(analysis_data()), 200)
    session$setInputs(confirmloadUpload = 2)
    expect_equal(nrow(analysis_data()), 8)
  })
})

# T-01: the 8-row small fixture plus one blank-typed and one "X"-typed row,
# both with coordinates, written to a fresh temp CSV (fileInput-style list).
mixed_type_upload <- function() {
  base <- readLines(fixture_file("Magnolia_acuminata_data_small.csv")$datapath)
  extra <- c(
    '90000001,Magnolia acuminata (L.) L.,,2015,36.1,-82.1,Extra locality 1,Tester,,300001',
    '90000002,Magnolia acuminata (L.) L.,X,2015,36.2,-82.2,Extra locality 2,Tester,,300002'
  )
  tmp <- tempfile(fileext = ".csv")
  writeLines(c(base, extra), tmp)
  list(name = "mixed_types.csv", datapath = tmp, size = file.size(tmp))
}

test_that("uploading rows without a G/H germplasm type asks before dropping them", {
  analysis_data <- reactiveVal(data.frame()); selected_points <- reactiveVal(numeric(0))
  testServer(controlsModuleServer, args = list(analysis_data = analysis_data, selected_points = selected_points), {
    # nothing changes until a modal button is clicked
    session$setInputs(uploadData = mixed_type_upload())
    expect_equal(nrow(analysis_data()), 0)
    expect_null(upload_status())
    expect_equal(pendingTypeDrop()$n_dropped_type, 2)

    # Cancel: dataset untouched, status box unchanged (still empty), nothing pending
    session$setInputs(cancelTypeDrop = 1)
    expect_equal(nrow(analysis_data()), 0)
    expect_null(upload_status())
    expect_null(pendingTypeDrop())

    # Confirm: the G/H rows load and the status box records the drop
    session$setInputs(uploadData = mixed_type_upload())
    expect_equal(nrow(analysis_data()), 0)
    session$setInputs(confirmTypeDrop = 1)
    expect_equal(nrow(analysis_data()), 8)
    expect_true(all(analysis_data()$`Current Germplasm Type` %in% c("G", "H")))
    expect_true(all(analysis_data()$source == "upload"))
    expect_equal(upload_status()$type, "warning")
    expect_match(upload_status()$text, "2 records")
    expect_null(pendingTypeDrop())

    # Cancelling a later attempt keeps the loaded data AND its status line:
    # the pending upload never wrote to the status box, so nothing is wiped
    before <- upload_status()
    session$setInputs(uploadData = mixed_type_upload())
    expect_equal(pendingTypeDrop()$n_dropped_type, 2)
    session$setInputs(cancelTypeDrop = 2)
    expect_equal(nrow(analysis_data()), 8)
    expect_identical(upload_status(), before)
    expect_null(pendingTypeDrop())
  })
})


# --- T-06 (audit L-5, L-6) ---------------------------------------------------------

test_that("the Max Occurrences slider cannot be set to zero and a zero request is refused (L-6)", {
  ui <- as.character(controlsModuleUI("x"))
  expect_true(grepl('data-min="50"', ui, fixed = TRUE))
  mock_gbif()
  analysis_data <- reactiveVal(data.frame()); selected_points <- reactiveVal(numeric(0))
  testServer(controlsModuleServer, args = list(analysis_data = analysis_data, selected_points = selected_points), {
    select_magnolia_fraseri(session)
    session$setInputs(gbif_limit = 0, apply_date_filter = FALSE, exclude_inat = FALSE,
                      include_synonyms = FALSE, reference_selection = "gbif", require_name_match = TRUE)
    session$setInputs(loadGBIF = 1)
    expect_null(last_gather())
    expect_equal(nrow(analysis_data()), 0)
  })
})

test_that("the standard-download summary separates requested from retrieved (L-5)", {
  mock_gbif()
  analysis_data <- reactiveVal(data.frame()); selected_points <- reactiveVal(numeric(0))
  testServer(controlsModuleServer, args = list(analysis_data = analysis_data, selected_points = selected_points), {
    select_magnolia_fraseri(session)
    session$setInputs(gbif_limit = 100, apply_date_filter = FALSE, exclude_inat = FALSE,
                      include_synonyms = FALSE, reference_selection = "gbif", require_name_match = TRUE)
    session$setInputs(loadGBIF = 1)
    session$elapse(600)                                   # the counts are debounced
    html <- as.character(output$gbif_summary_display$html)
    expect_true(grepl("100 records requested", html, fixed = TRUE))
    expect_true(grepl(sprintf("%d retrieved", last_gather()$steps$raw), html, fixed = TRUE))
  })
})


# --- T-08 (audit M-7, M-8) ---------------------------------------------------------

test_that("an incomplete taxon selection resolves to NULL instead of a silent error (M-7)", {
  mock_gbif()
  analysis_data <- reactiveVal(data.frame()); selected_points <- reactiveVal(numeric(0))
  testServer(controlsModuleServer, args = list(analysis_data = analysis_data, selected_points = selected_points), {
    select_magnolia_fraseri(session)
    expect_equal(selected_taxon_id(), 3153619)
    # changing the species clears the rank on the client; the server sees this state
    session$setInputs(taxon_species = "acuminata", taxon_rank = "")
    expect_null(selected_taxon())
    expect_null(selected_taxon_id())
    # a click in that state does nothing harmful
    session$setInputs(gbif_limit = 100, loadGBIF = 1)
    expect_null(last_gather())
    expect_equal(nrow(analysis_data()), 0)
  })
})

test_that("cancelling a GBIF overwrite leaves the sidebar describing what is loaded (M-8)", {
  mock_gbif()
  analysis_data <- reactiveVal(data.frame()); selected_points <- reactiveVal(numeric(0))
  testServer(controlsModuleServer, args = list(analysis_data = analysis_data, selected_points = selected_points), {
    select_magnolia_fraseri(session)
    session$setInputs(gbif_limit = 150, apply_date_filter = FALSE, exclude_inat = FALSE,
                      include_synonyms = FALSE, reference_selection = "spatial", require_name_match = TRUE)
    session$setInputs(loadGBIF = 1)
    first <- last_gather()
    expect_equal(nrow(analysis_data()), 150)

    session$setInputs(gbif_limit = 50)
    session$setInputs(loadGBIF = 2)                         # asks before overwriting
    expect_identical(last_gather(), first)                  # nothing new is loaded yet
    expect_equal(nrow(gbifData_temp()), 50)
    session$setInputs(cancelLoadGBIF = 1)
    expect_null(gbifData_temp())
    expect_null(pending_gather())
    expect_identical(last_gather(), first)
    expect_equal(nrow(analysis_data()), 150)

    session$setInputs(loadGBIF = 3)
    session$setInputs(confirmLoadGBIF = 1)                  # confirming promotes the new result
    expect_equal(nrow(analysis_data()), 50)
    expect_equal(last_gather()$steps$selected, 50)
    expect_null(pending_gather())
  })
})


# --- T-10: spatially spread default, reproducible between sessions -------------------

test_that("the sidebar offers GBIF order, random and spatially spread, with spread selected (T-10)", {
  ui <- as.character(controlsModuleUI("x"))
  expect_false(grepl("Most recent first", ui, fixed = TRUE))
  expect_false(grepl('value="recent"', ui, fixed = TRUE))
  for (v in c("gbif", "random", "spatial")) expect_true(grepl(sprintf('value="%s"', v), ui, fixed = TRUE))
  expect_true(grepl('value="spatial"[^>]*checked', ui))
  expect_false(grepl('value="gbif"[^>]*checked', ui))
})

test_that("a gather with no selection made is spatially spread, and a new session gets the same records (T-10)", {
  mock_gbif()
  one_session <- function() {
    analysis_data <- reactiveVal(data.frame()); selected_points <- reactiveVal(numeric(0))
    loaded <- NULL
    testServer(controlsModuleServer, args = list(analysis_data = analysis_data, selected_points = selected_points), {
      select_magnolia_fraseri(session)
      session$setInputs(gbif_limit = 100, loadGBIF = 1)          # reference_selection never set
      expect_equal(last_gather()$mode, "advanced")
      loaded <<- analysis_data()
    })
    loaded
  }
  set.seed(11); first <- one_session()
  set.seed(22); second <- one_session()
  expected <- gbif_gather(3153619, limit = 100, method = "spatial", pool = pool, taxon_name = "Magnolia fraseri")$data
  expect_equal(nrow(first), 100)
  expect_identical(first$`Accession Number`, expected$`Accession Number`)
  expect_identical(first[, c("Accession Number", "Latitude", "Longitude")], second[, c("Accession Number", "Latitude", "Longitude")])
})
