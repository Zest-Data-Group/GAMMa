# T-10: Spatially spread by default; "Most recent first" removed

Status: done, not merged
Branch: `feat/t10-spread-default` (from `dev`)
Spec: none; decided with the owner on 2026-12-19 and 2026-12-20 from the
measurements below
Audit: not in the audit
GitHub: #72 (make spatially spread the default)
Depends on: nothing

## Context

Three decisions by the owner:

1. Remove "Most recent first" and keep "GBIF order".
2. Make spatially spread the default reference selection, on condition that
   it is reproducible: closing a session and opening a new one gives the same
   localities, barring changes in GBIF's own data.
3. Keep the pool cap at 2,000. A larger pool is a question for the hosting
   discussion, since memory is the limit. Recorded in
   `dev/hosting/gbif-pool-size-and-memory.md`.

What the measurements showed (six species from six genera, 19 and 20 December
2026: Magnolia fraseri, Acer saccharum, Sarracenia purpurea, Torreya
taxifolia, Fagus sylvatica, Banksia serrata):

- GBIF returns records newest year first, then January to December within the
  year, then by `gbifID`. No exception in the first 3,000 records of any of
  the six.
- "GBIF order" at 200 records is therefore the first months of the current
  year for a well-recorded taxon (Acer saccharum: 1 January to 31 March 2026).
- "Most recent first" sorted the pool, and the pool is the first 1,000 records
  in that order. For Acer saccharum it returned 23 May to 14 June 2026 while
  GBIF held more than 3,000 later records. It shared 0 of 200 records with
  GBIF order for three species, 9 for one, 124 for one, and all 200 only for
  the species with too few records to differ.
- Spatially spread covered 1.3 to 2.7 times as many one-degree squares as
  GBIF order, and 1.5 to 2.5 times as many as random where the taxon has more
  records than the pool.

## Change

`R/gbif_functions.R`

1. `GBIF_DEFAULT_SELECTION <- "spatial"`, the one place the sidebar's default
   is set.
2. `gbif_select_records()`: methods are `gbif`, `random`, `spatial`. The
   `recent` branches are gone, so `method = "recent"` is an error.
3. Comments: the reason `GBIF_POOL_CAP` stays at 2,000, why the spread
   selection is reproducible, what GBIF's order is.

`R/module_controls.R`

4. Radio buttons: spatially spread (selected), GBIF order (fastest), random.
   Tooltips rewritten for the new default and for what GBIF order is.
5. The server falls back to `GBIF_DEFAULT_SELECTION` when the input is not
   set.
6. Sidebar summary says "pool download" and "GBIF-order download" in place of
   "advanced download" and "standard download". The mode values in code are
   still `advanced` and `standard`.

`appData/about.md`, `appData/data_analysis_instructions.md`,
`www/gbif_pipeline.svg`: text for the new default, the removed option, GBIF's
order and which choices are repeatable.

No change to the pool size, the standard download, the filters or the spread
algorithm.

## Acceptance criteria

- The sidebar offers three choices with spatially spread selected and no
  "Most recent first".
- A gather with no selection made downloads the pool and returns the
  spatially spread set.
- The spread selection returns identical records on repeated runs with
  different random seeds, through `gbif_select_records()`, through
  `gbif_gather()` (with and without a date filter), and through two separate
  `testServer` sessions.
- `gbif_select_records(method = "recent")` is an error.
- `Rscript tests/testthat.R` reports FAIL 0.

## Files

- `R/gbif_functions.R`, `R/module_controls.R`
- `appData/about.md`, `appData/data_analysis_instructions.md`,
  `www/gbif_pipeline.svg`
- `tests/testthat/test-gbif_functions.R`, `tests/testthat/test-module_controls.R`
- `CHANGELOG.md`, `dev/tickets/README.md`,
  `dev/hosting/gbif-pool-size-and-memory.md`

## Notes

- 2026-12-20: the tests were written first and run red: 9 failures in the two
  test files against the unchanged code.
- 2026-12-20: `Rscript tests/testthat.R`:
  `[ FAIL 0 | WARN 3 | SKIP 1 | PASS 665 ]` (640 before; the skip is the
  browser test, no Chrome on this machine).
- The app was started locally and its page fetched: the three radio buttons
  are served with spatially spread checked and no "Most recent first". No
  click-through in a browser was done.
- Live reproducibility check, 20 December 2026, 20:46 to 20:48 UTC:
  `gbif_gather(key, limit = 200, method = "spatial", taxon_name = ...)` for
  the six species in two separate R processes with different random seeds.
  The loaded datasets were identical for all six. The 1,000-record pools were
  also identical, in the same order, to the pools downloaded 23 hours earlier,
  and gave the same 200 spread-selected records.
- What reproducible does not cover: GBIF adds and updates records continually
  and returns the newest year first, so the pool shifts as current-year
  records arrive, and from 1 January records dated in the new year come
  first. Drift over weeks is expected. Random selection is not reproducible
  by design.
- The default download is slower than before: 5 to 12 s for these species on
  20 December, and 18 to 28 s for two species on 18 December when GBIF was
  slower, against about 5 s then for the GBIF-order download.
- Seen during the live check, not changed here: living specimens fill the
  slider first, so a taxon with many living-specimen records on GBIF gets few
  or no reference records. At the default slider Acer saccharum and Fagus
  sylvatica loaded 200 G and 0 H, and Torreya taxifolia 178 G and 22 H,
  whatever the selection method. Worth its own ticket.
- Not bumped: `VERSION`. This is a behaviour change (1.3.0), for the owner to
  release.
- `manifest.json` was not regenerated; its file list was already out of date.
