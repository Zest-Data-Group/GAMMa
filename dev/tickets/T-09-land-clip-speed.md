# T-09: Dissolve buffers before clipping to land (about 13x to 27x faster at 1,000+ records)

Status: done, not for merge until you have read "Hull method" below
Branch: `perf/t09-land-clip` (from `chore/t10-ci-dev`)
Spec: none. See `dev/REVIEW_2026-11-25.md` section 4.1
Audit: not an audit finding
Depends on: nothing in code; read alongside T-04

## Context

`run_gap_analysis()` clipped every record's buffer to the land layer one at a
time. At 1,000 records that single `terra::intersect()` was 2.95 s of a 3.57 s
run, and it runs on the one R process every session shares.

## Change

`R/gap_analysis_functions.R`, one step: the buffers are dissolved by type
(`terra::aggregate(..., by = "processing_type")`) and the two resulting
polygons are clipped. Nothing downstream used per-record buffers.

## Result

Old and new code run side by side on all three fixtures, both methods, at
1, 10, 50 and 250 km (24 runs):

- SRS, ERS, the set of ecoregions, each ecoregion's status and the priority
  category are identical in all 24.
- GRS and model area differ by at most 8.3e-06 relative. The test tolerance
  is 1e-4. No golden value was changed.

| Records | Method | Before | After |
|---|---|---|---|
| 200 (Magnolia fixture) | buffer, 50 km | 0.83 s | 0.19 s |
| 200 (Magnolia fixture) | hull, 50 km | 1.04 s | 0.40 s |
| 1,000 (synthetic) | buffer, 50 km | 3.66 s | 0.28 s |
| 1,000 (synthetic) | hull, 50 km | 3.63 s | 0.48 s |
| 3,000 (synthetic) | buffer, 50 km | 10.50 s | 0.39 s |
| 3,000 (synthetic) | hull, 50 km | 9.73 s | 0.57 s |

The synthetic sets are the Magnolia fixture resampled with about 0.5 degrees
of jitter. Timings are from this machine.

## Hull method: read before merging

On the two synthetic sets the hull method's GRS moved more than the
tolerance:

| Records | GRS before | GRS after | Relative |
|---|---|---|---|
| 1,000 | 1.8207 | 1.7697 | 2.8% |
| 3,000 | 2.5605 | 2.5448 | 0.6% |

The buffer method on the same data moved by 1e-5, and the hull method on
every real fixture by at most 5e-6.

The cause is T-04, not this change. Measured independently (sf, equal-area
projection), the G polygons the two versions draw are the same area to
0.01% (203,062 vs 203,044 km² at 1,000 records). What differs is the number
the hull branch reports, which it gets by subtracting the erased hull from the
hull: 212,290 km² before, 206,348 km² after, against about 203,050 km²
measured directly. Both overstate; that subtraction is unstable because the
hull's edges are planar and the areas are geodesic, and its error depends on
how the G polygon happens to cut the hull's edges. Dissolving changes those
cuts.

So this branch does not make the hull method wrong, but it does change hull
numbers that are already unreliable, on data shaped like the synthetic sets.
Options:

1. Merge after T-04. Once the hull G area is computed stably, old and new
   should agree and this is a pure speed-up. This is what I would do.
2. Merge now. Buffer-method results are unaffected; hull-method results on
   large datasets shift by up to a few percent until T-04 lands.

## Acceptance criteria

- [x] Golden tests unchanged and passing at their existing tolerance.
- [x] `Rscript tests/testthat.R` FAIL 0 (`PASS 623`).
- [ ] Hull-method agreement on large datasets: depends on T-04.

## Files

- `R/gap_analysis_functions.R`
- `CHANGELOG.md`, `dev/tickets/README.md`

## Notes

- 2026-11-25: no new test was added; the six golden cases and the hull tests
  are the check, and a timing assertion would be flaky on CI.
- The later `group_by() + st_union()` that builds `sf_buffers` is now nearly a
  no-op in buffer mode. Left in place: the hull branch still needs it.
