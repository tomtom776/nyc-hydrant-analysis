-- =============================================================================
-- NYC Hydrant Density Analysis. analysis.sql
-- Portfolio Project 2, Modern GIS Accelerator
--
-- Five progressive spatial SQL queries that build up to a normalized density
-- analysis and a 100-meter coverage analysis, run on two engines:
--
--   Queries 1-3: DuckDB (spatial extension), run locally from a GeoPackage.
--   Queries 4-5: PostGIS, in a Docker container (kartoza/postgis, container
--                "gis_postgis"), to try PostGIS's spatial capabilities.
--
-- Because the engines differ, so does the SQL:
--   - DuckDB tables (setup below): geometry column is "geom".
--       ST_Transform(geom, 'EPSG:4326', 'EPSG:2263', always_xy := true)
--   - PostGIS tables (nyc_neighborhoods, nyc_hydrants): geometry column is
--     "wkb_geometry", with a GiST spatial index on each.
--       ST_Transform(wkb_geometry, 2263)   -- source CRS is read from the SRID
--     PostGIS is also stricter about GROUP BY (every selected column must be
--     grouped or aggregated) and does not allow reusing a SELECT alias in the
--     same SELECT list.
--
-- Both engines use the same two layers, both EPSG:4326:
--   nyc_neighborhoods (polygon; attributes include "ntaname" and "boroname")
--   nyc_hydrants      (point;   attributes include "unitid")
--
-- Run queries 1-3 (CLI, from the repo root): run the setup block and Queries
-- 1-3 in the DuckDB CLI (do not pipe the whole file in: 4-5 are PostGIS syntax).
-- Run queries 4-5: paste into any PostGIS client (QGIS DB Manager, DBeaver,
-- psql) connected to the Docker container.
-- =============================================================================


-- -----------------------------------------------------------------------------
-- Setup for DuckDB (queries 1-3 only; run once)
--
-- The PostGIS tables for queries 4-5 were loaded separately into the Docker
-- container, so none of the setup below applies to them.
--
-- Reads the two layers from the GeoPackage in data/raw/ (path is relative to
-- the repo root, so run DuckDB from there). The file is git-ignored.
-- Check layer names with:  SELECT * FROM ST_Read_Meta('data/raw/Exercise2_HydrantNYC.gpkg');
-- ST_Read names the geometry column "geom".
-- -----------------------------------------------------------------------------

INSTALL spatial;
LOAD spatial;

CREATE OR REPLACE TABLE nyc_neighborhoods AS
  SELECT * FROM ST_Read('data/raw/Exercise2_HydrantNYC.gpkg', layer = 'nyc_neighborhoods');

CREATE OR REPLACE TABLE nyc_hydrants AS
  SELECT * FROM ST_Read('data/raw/Exercise2_HydrantNYC.gpkg', layer = 'nyc_hydrants');

-- Quick check: expect 262 and 109725.
SELECT (SELECT count(*) FROM nyc_neighborhoods) AS neighborhoods,
       (SELECT count(*) FROM nyc_hydrants)      AS hydrants;


-- -----------------------------------------------------------------------------
-- Query 1: Filter
--
-- Goal: Sanity check that the data loaded. Pull all neighborhoods in Manhattan.
-- Expected output: ~37 rows (Manhattan neighborhoods).
-- source link: https://data.cityofnewyork.us/api/v3/views/9nt8-h7nd/query.geojson
-- -----------------------------------------------------------------------------

select ntaname, boroname
from nyc_neighborhoods
where boroname = 'Manhattan'
order by ntaname;


-- -----------------------------------------------------------------------------
-- Query 2: Spatial join
--
-- Goal: Match each hydrant to the neighborhood that contains it, using
-- ST_Contains.
-- Expected output: one row per hydrant (~109,725) with the neighborhood name.
-- -----------------------------------------------------------------------------

-- Selects h.unitid (the hydrant ID), n.ntaname, n.boroname by joining
-- nyc_hydrants h to nyc_neighborhoods n using ST_Contains(n.geom, h.geom).
-- Use LIMIT 10 for a first peek so you don't print the whole result set.
-- hydrant source: https://data.cityofnewyork.us/api/v3/views/5bgh-vtsn/query.geojson

select h.unitid, n.ntaname, n.boroname, h.geom
from nyc_hydrants h
join nyc_neighborhoods n on ST_Contains(n.geom, h.geom)
order by ntaname
LIMIT 10;


-- -----------------------------------------------------------------------------
-- Query 3: Aggregate
--
-- Goal: Count hydrants per neighborhood.
-- Expected output: 262 rows (one per neighborhood) with a hydrant_count.
-- -----------------------------------------------------------------------------

-- Query 2 wrapped in a GROUP BY, counting hydrants per neighborhood, ordered by
-- hydrant_count DESC. A LEFT JOIN keeps neighborhoods with zero hydrants.
-- (In DuckDB, COUNT(*) or COUNT(h.unitid) works; COUNT(h.*) does not.
-- any_value(n.geom) carries the geometry through the GROUP BY.)

select n.ntaname, n.boroname, COUNT(h.unitid) as hydrant_count, any_value(n.geom) as geom
from nyc_neighborhoods n
left join nyc_hydrants h on ST_Contains(n.geom, h.geom)
group by n.ntaname, n.boroname
order by hydrant_count DESC;

-- -----------------------------------------------------------------------------
-- Query 4: Normalize (this is your headline result)   [PostGIS / Docker]
--
-- Goal: Compute density per square kilometer. Reproject to EPSG:2263
-- (NY State Plane Long Island, feet) before computing area, then convert
-- square feet to square kilometers.
-- Expected output: 262 rows with hydrant_count, area_km2, density_per_km2.
--
-- Switched from DuckDB to PostGIS here (Docker container "gis_postgis").
-- Notes on the PostGIS version of Query 3 + normalization:
--   - Geometry column is wkb_geometry, not geom.
--   - ST_Transform(n.wkb_geometry, 2263) takes just the target SRID; the
--     4-argument DuckDB form (with 'EPSG:4326' and always_xy) does not exist.
--   - n.gid and n.wkb_geometry must be in the GROUP BY (DuckDB let us use
--     any_value(geom) instead).
--   - The SELECT alias area_km2 can't be reused in the same SELECT, so the
--     area expression is repeated for density_per_km2.
--   - 10,763,910.42 square feet = 1 square kilometer.
-- -----------------------------------------------------------------------------


select n.ntaname, n.boroname, COUNT(h.unitid) as hydrant_count, 
       ST_Area(ST_Transform(n.wkb_geometry, 2263)) / 10763910.42 AS area_km2,
       COUNT(h.unitid) / (ST_Area(ST_Transform(n.wkb_geometry, 2263)) / 10763910.42) AS density_per_km2
from nyc_neighborhoods n
left join nyc_hydrants h on ST_Contains(n.wkb_geometry, h.wkb_geometry)
group by n.ntaname, n.boroname, n.gid, n.wkb_geometry
order by density_per_km2 DESC;


-- -----------------------------------------------------------------------------
-- Query 5: Buffer + Union + Intersection (coverage analysis)   [PostGIS / Docker]
--
-- Goal: For each neighborhood, what percent of its area is within 100 meters
-- of a hydrant? This is the deeper finding.
-- Expected output: 262 rows with neighborhood, area_km2, covered_pct.
-- -----------------------------------------------------------------------------

-- How it works (CTEs):
--   hyd, nta           each layer transformed to EPSG:2263 once (feet).
--   area_km2           neighborhood area in km2 (10,763,910.42 sq ft = 1 km2).
--   hydrant_coverage   ST_Union of ST_Buffer(hydrant, 328.084) across ALL
--                      hydrants: one multipolygon of 100 m buffers.
--                      EPSG:2263 is in FEET, so 100 meters = 328.084 feet.
--                      PostGIS's aggregate is ST_Union (DuckDB's is
--                      ST_Union_Agg).
--   Final SELECT       area of ST_Intersection(neighborhood, coverage) divided
--                      by neighborhood area = percent within 100 m of a hydrant.
--                      The intersection area is in sq ft, so it is converted to
--                      km2 before dividing by area_km2 (mixing units gives
--                      nonsense percentages).
-- The full citywide union ran in about 7 seconds, so no per-borough testing or
-- per-neighborhood union was needed.
with hyd as (
  select gid, ST_Transform(wkb_geometry, 2263) as g from nyc_hydrants
),
nta as (
  select gid, ntaname, boroname, ST_Transform(wkb_geometry, 2263) as g from nyc_neighborhoods
),
area_km2 as (
  select gid, ST_Area(g) / 10763910.42 as area_km2 from nta
),
hydrant_coverage as (
  select ST_Union(ST_Buffer(g, 328.084)) as coverage_geom from hyd
)
select n.ntaname, n.boroname, a.area_km2,
        ST_Area(ST_Intersection(n.g, hc.coverage_geom)) / 10763910.42 / a.area_km2 * 100 as covered_pct
        from nta n
        join area_km2 a on n.gid = a.gid
        join hydrant_coverage hc on true
order by covered_pct DESC;


-- =============================================================================
-- Notes for your README
--
-- - Query 1 is your sanity check. Don't skip it.
-- - Query 4 is your headline. Identify the top 5 and bottom 5 neighborhoods.
-- - Query 5 is the deeper insight. Look at the median covered_pct. That number
--   is your case-study finding.
-- =============================================================================


-- -----------------------------------------------------------------------------
-- Median coverage   [PostGIS / Docker]
--
-- Query 5's headline number: the median covered_pct across all neighborhoods.
-- Same CTEs as Query 5, with the result named "coverage" and then summarized.
-- PostGIS has no median(); percentile_cont(0.5) is the equivalent.
-- -----------------------------------------------------------------------------

with hyd as (
  select gid, ST_Transform(wkb_geometry, 2263) as g from nyc_hydrants
),
nta as (
  select gid, ntaname, boroname, ST_Transform(wkb_geometry, 2263) as g from nyc_neighborhoods
),
area_km2 as (
  select gid, ST_Area(g) / 10763910.42 as area_km2 from nta
),
hydrant_coverage as (
  select ST_Union(ST_Buffer(g, 328.084)) as coverage_geom from hyd
),
coverage as (
  select n.ntaname, n.boroname, a.area_km2,
        ST_Area(ST_Intersection(n.g, hc.coverage_geom)) / 10763910.42 / a.area_km2 * 100 as covered_pct
        from nta n
        join area_km2 a on n.gid = a.gid
        join hydrant_coverage hc on true
)
select percentile_cont(0.5) within group (order by covered_pct) as median_covered_pct
from coverage;

-- Result: median_covered_pct = 95.1689648349099 (about 95.2% of the median
-- neighborhood is within 100 m of a hydrant).