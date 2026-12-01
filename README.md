# NYC Hydrant Density Analysis

## The question

Where is hydrant coverage densest in NYC, and which neighborhoods are underserved relative to their area?

## The data

- **NYC Neighborhoods.** 262 polygons (Source: [NYC Open Data](https://opendata.cityofnewyork.us))
- **NYC Fire Hydrants.** 109,725 points (Source: [NYC Open Data](https://opendata.cityofnewyork.us))
- License: NYC Open Data Terms of Use
- All data in EPSG:4326

## Methodology

Built the same analysis twice:

- **SQL (DuckDB, then PostGIS).** Five progressive queries in `analysis.sql`, going from simple filter to spatial join to area-normalized density to 100m-buffer coverage analysis. Queries 1-3 run in DuckDB (spatial extension) straight from the GeoPackage. For queries 4-5 I spun up a PostGIS Docker container (`kartoza/postgis`) to try PostGIS's spatial capabilities: GiST-indexed spatial joins, `ST_Transform` by SRID, and heavier buffer/union work.
- **Python (GeoPandas).** Equivalent pipeline in `analysis.ipynb`, with a static choropleth and interactive `.explore()` map. Final output exported to GeoParquet.

Both pipelines produce the same density values to within rounding. The Python version produces the visualization. The SQL version runs against a database at scale.

## Findings

- Top 5 neighborhoods by hydrant density (per km²):
  1. Gramercy	Manhattan	(384.73)
  2. SoHo-Little Italy-Hudson Square	Manhattan	(360.00)
  3. Tribeca-Civic Center	Manhattan	(343.25)
  4. West Village	Manhattan	(333.74)
  5. Financial District-Battery Park City	Manhattan	(319.11)
  
- Bottom 5 neighborhoods (least coverage):
  1. Shirley Chisholm State Park	Brooklyn (1.18)
  2. Fort Wadsworth	Staten Island	(1.09)
  3. Jamaica Bay (West)	Brooklyn (0.0)
  4. Hoffman & Swinburne Islands	Staten Island (0.0)
  5. The Evergreens Cemetery	Brooklyn (0.0)

- Median neighborhood has 165.51 hydrants per km².
- In the median neighborhood, about 95.2% of the area is within 100m of a hydrant.

![NYC hydrant density choropleth](images/density_choropleth.png)

## How to run it

Requires Python 3.11+ with GeoPandas and DuckDB for queries 1-3 and the Python pipeline. Queries 4-5 additionally need Docker with a PostGIS container (see "PostGIS container for queries 4-5" below).

```bash
git clone https://github.com/tomtom776/nyc-hydrant-analysis.git
cd nyc-hydrant-analysis

pip install duckdb geopandas jupyterlab matplotlib

# Get the data (see "Getting the data" below) and save the GeoPackage as
# data/raw/Exercise2_HydrantNYC.gpkg

# Queries 1-3 in DuckDB (creates nyc.duckdb): run the setup block and the
# first three queries from analysis.sql in the DuckDB CLI
duckdb nyc.duckdb

# Queries 4-5 run in PostGIS (see below), then the Python pipeline
jupyter lab analysis.ipynb
```

The first run downloads DuckDB's `spatial` extension (`INSTALL spatial;`), so it
needs internet access once.

### PostGIS container for queries 4-5

Queries 4 and 5 run against a PostGIS database in Docker (image
`kartoza/postgis`, container `gis_postgis`, database `gis`, port 5432). The two
layers are loaded as tables `nyc_neighborhoods` and `nyc_hydrants` (EPSG:4326,
geometry column `wkb_geometry`, GiST-indexed). Start the container, then paste
the queries into any PostGIS client (QGIS DB Manager, DBeaver, psql):

```bash
docker start gis_postgis
docker exec -it gis_postgis psql -h localhost -U gis -d gis
```

Because the engines differ, the PostGIS queries use slightly different syntax
than the DuckDB ones (`ST_Transform(wkb_geometry, 2263)`, stricter `GROUP BY`);
the differences are noted in the comments in `analysis.sql`.

### Getting the data

The raw data is not committed (`data/raw/` is git-ignored). To recreate it:

1. Download both layers from NYC Open Data as GeoJSON:
   - Neighborhoods (2020 NTAs): https://data.cityofnewyork.us/api/v3/views/9nt8-h7nd/query.geojson
   - Fire hydrants: https://data.cityofnewyork.us/api/v3/views/5bgh-vtsn/query.geojson
2. Load them into one GeoPackage (for example in QGIS: **Layer → Save Features As**,
   format GeoPackage) with these layer names, both in EPSG:4326:
   - `nyc_neighborhoods` (262 polygons)
   - `nyc_hydrants` (109,725 points)
3. Save it as `data/raw/Exercise2_HydrantNYC.gpkg`.

`analysis.sql` expects that exact path and those layer names. Each layer's
geometry column should be called `geom`.

## What I learned

I learned about the power of spatial indeces. When SQL queries are written in a way that they are able to use the spatial indeces that are stored in a Post GIS database, even complex queries only take seconds to run rather than the query falling back to running on a feature by feature basis. I also learned about SQL Common Table Expressions and how they can improve the performance of SQL queries. Finally, I learned about setting up python environments, properly configuring python packages, and the different syntax that python and SQL use to operate when calculating the same spatial equations.

## Stack

- DuckDB + spatial extension (queries 1-3)
- PostGIS in Docker (queries 4-5)
- GeoPandas + SQLAlchemy + matplotlib
- Jupyter Lab
- GeoParquet
