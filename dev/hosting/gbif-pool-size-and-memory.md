# GBIF pool size and memory

Written 2026-12-20, for the hosting discussion. The size of the GBIF download
pool is limited by memory. A host with more memory would let the app choose
reference records from a wider set of localities.

## Decision

Keep `GBIF_POOL_CAP` at 2,000 for now. Revisit it when the hosting has more
memory than the present 1 GB.

## What the pool is

With spatially spread selection (the default since T-10), random selection, a
date filter, or iNaturalist excluded, the app downloads a pool of records
larger than the slider and selects from it. `gbif_pool_limits()` in
`R/gbif_functions.R` asks for five times the slider, capped at
`GBIF_POOL_CAP`.

## What a pool costs

Measured 19 December 2026 on the development server, through the app's own
`gbif_occ_search()`, one download per fresh R process with the app's code
loaded. Medians over the species that had enough records to fill the pool
(Magnolia fraseri, Acer saccharum, Sarracenia purpurea, Fagus sylvatica,
Banksia serrata; Torreya taxifolia has 462 records and arrives whole in 4 s).

| Pool | Download time | R process at peak | Kept after the download |
|---|---|---|---|
| none (app loaded, idle) | | 549 MB | |
| 1,000 | 9 s | 561 MB | 0.3 MB |
| 2,000 | 17 s | 714 MB | 0.6 MB |
| 3,000 | 24 s | 778 MB | 0.9 MB |
| 5,000 | 40 s | 846 MB | 1.4 MB |

- GAMMA runs on the 1 GB shinyapps.io instance size ("large"). A 5,000 pool
  leaves about 170 MB for the gap analysis.
- The process does not shrink after the download, although the app keeps
  about 1 MB of it.
- Time was about 8 s per 1,000 records that day. The same requests took about
  three times as long the day before, so time depends on GBIF's load.
- A request that starts at record 10,000 or later never completed, on either
  day. About 10,000 records is the ceiling whatever the memory.
- These figures are from a plain R session. They do not include the gap
  analysis's own memory and were not taken in the deployed app.

## What a larger pool buys

One-degree squares covered by the 200 reference records that spatially spread
selection picks, by pool size.

| Species | Pool 1,000 | Pool 2,000 | Pool 3,000 | Pool 5,000 |
|---|---|---|---|---|
| Magnolia fraseri (3,165 records on GBIF) | 35 | 37 | 59 | 74 |
| Acer saccharum | 159 | 183 | 189 | 189 |
| Sarracenia purpurea | 161 | 177 | 193 | 195 |
| Fagus sylvatica | 140 | 179 | 181 | 195 |
| Banksia serrata | 36 | 41 | 48 | 53 |

- Going from 2,000 to 5,000 adds 3% to 29% more squares. Magnolia fraseri
  doubles because 5,000 takes in its whole record set, herbarium specimens
  included.
- The source mix does not change. GBIF returns the current year first, from
  January onward, and that year is mostly iNaturalist: the first 5,000 Acer
  saccharum records held 2 of GBIF's 4,741 herbarium specimens.

## Before raising the cap

1. Download one page at a time. `gbif_fetch()` hands the whole limit to rgbif
   in one call. Asking for 300 records at a time and keeping only
   `GBIF_RAW_FIELDS` from each page returned the same 5,000 Acer saccharum
   records in the same order with a peak of 672 MB in place of 847 MB (45 s
   in place of 41 s).
2. Consider one page of herbarium specimens before a larger pool. Adding 300
   `PRESERVED_SPECIMEN` records to the 1,000 pool took about 3 s and gave
   52 / 177 / 194 / 179 / 50 squares for the five species above, close to the
   5,000 pool. Check the dates and coordinate precision of those records
   first; the spread selection took 52 to 98 of its 200 records from them.
3. Update the test that pins the limits ("gbif_pool_limits scales with the
   slider and is capped" in `tests/testthat/test-gbif_functions.R`) and the
   "each capped at 2,000" line in `www/gbif_pipeline.svg`.
4. Measure memory in the deployed app with a gap analysis running.
