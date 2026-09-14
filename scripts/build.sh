#!/usr/bin/env bash
# Build AU/NZ administrative boundaries from official sources.
#
#   AU  Geoscape Administrative Boundaries (data.gov.au, quarterly): localities and
#       local government areas, plus the ABS ASGS state/territory boundaries that
#       ship in the same package.
#   NZ  LINZ NZ Suburbs and Localities (LINZ Data Service layer 113764, via WFS);
#       territorial authorities are dissolved from it.
#
# Environment:
#   LINZ_API_KEY   required — LINZ Data Service API key
#   WORK           download/scratch directory (default: work); downloads are reused
#   OUT            output directory (default: dist)
#   DUCKDB         duckdb binary (default: duckdb)
#   SKIP_TILES     set to skip the tippecanoe PMTiles steps
#
# Outputs in $OUT: boundaries-pip.fgb, boundaries.csv, boundaries-pip.pmtiles,
# boundaries-render.pmtiles, versions.env. When run in GitHub Actions the release
# tag and source versions are also written to $GITHUB_OUTPUT.
set -euo pipefail

: "${LINZ_API_KEY:?LINZ_API_KEY is required}"
WORK="${WORK:-work}"
OUT="${OUT:-dist}"
DUCKDB="${DUCKDB:-duckdb}"
PIP_ZOOM="${PIP_ZOOM:-15}"
RENDER_MIN_ZOOM="${RENDER_MIN_ZOOM:-4}"
RENDER_MAX_ZOOM="${RENDER_MAX_ZOOM:-14}"
ATTRIBUTION="© Geoscape Australia (CC BY 4.0); based on ABS data (CC BY 4.0); sourced from Toitū Te Whenua LINZ (CC BY 4.0)"

# Water areas published as local government areas in the Geoscape data.
AU_WATER_LGAS="'Unincorporated - Sydney Harbour Area', 'Unincorporated - Botany Bay Area'"
# NZ Suburbs and Localities types that are water rather than named land areas.
NZ_WATER_TYPES="'Coastal Bay', 'Inland Bay', 'Lake'"

log() { echo "[build $(date -u +%H:%M:%S)] $*"; }

mkdir -p "$WORK" "$OUT"
WORK="$(cd "$WORK" && pwd)"
OUT="$(cd "$OUT" && pwd)"

# ── AU: Geoscape Administrative Boundaries ──────────────────────────────────
log "Resolving the latest Geoscape Administrative Boundaries shapefile (GDA2020)"
read -r GEOSCAPE_RELEASE GEOSCAPE_URL < <(
  curl -fsS "https://data.gov.au/data/api/3/action/package_show?id=geoscape-administrative-boundaries" |
    python3 -c '
import json, sys
resources = json.load(sys.stdin)["result"]["resources"]
shp = [r for r in resources if "ESRI Shapefile" in r.get("name", "") and "GDA2020" in r.get("name", "")]
if not shp:
    sys.exit("no GDA2020 shapefile resource found")
latest = max(shp, key=lambda r: r.get("created") or r.get("last_modified") or "")
print(latest["name"].split()[0], latest["url"])
')
GEOSCAPE_ZIP="$WORK/$(basename "$GEOSCAPE_URL")"
if [ -s "$GEOSCAPE_ZIP" ]; then
  log "Using cached $GEOSCAPE_ZIP"
else
  log "Downloading Geoscape $GEOSCAPE_RELEASE"
  curl -fSL --retry 5 --retry-delay 10 -o "$GEOSCAPE_ZIP.part" "$GEOSCAPE_URL"
  mv "$GEOSCAPE_ZIP.part" "$GEOSCAPE_ZIP"
fi

log "Extracting localities, local government areas and state boundaries"
rm -rf "$WORK/geoscape"
mkdir -p "$WORK/geoscape"
unzip -qo "$GEOSCAPE_ZIP" 'LOCALITIES_*' 'LOCAL-GOVERNMENT-AREAS_*' 'ABS-ASGS-*-MAIN-STRUCTURE_*/*_state_*' -d "$WORK/geoscape"
LOC_DIR="$(ls -d "$WORK"/geoscape/LOCALITIES_*/ | head -1)"
LGA_DIR="$(ls -d "$WORK"/geoscape/LOCAL-GOVERNMENT-AREAS_*/ | head -1)"
STATE_DIR="$(ls -d "$WORK"/geoscape/ABS-ASGS-*-MAIN-STRUCTURE_*/ | head -1)"
AU_VERSION="$(basename "$LOC_DIR" | grep -oE '_[0-9]{6}_' | tr -d _)"
log "Geoscape release $GEOSCAPE_RELEASE (data version $AU_VERSION)"

# union_shp <dir> <glob suffix> [with_region]: UNION ALL of every state file; with
# with_region the state code comes from the file name (nsw_state_2026.shp -> AU-NSW).
union_shp() {
  local sql="" f region
  for f in "$1"/*_"$2".shp; do
    region="AU-$(basename "$f" | cut -d_ -f1 | tr '[:lower:]' '[:upper:]')"
    sql="${sql:+$sql UNION ALL BY NAME }SELECT *${3:+, '$region' AS file_region} FROM ST_Read('$f')"
  done
  [ -n "$sql" ] || { echo "no $2 shapefiles in $1" >&2; exit 1; }
  echo "$sql"
}

# ── NZ: LINZ NZ Suburbs and Localities ──────────────────────────────────────
NZ_GEOJSON="$WORK/nz-suburbs-and-localities.geojson"
log "Downloading LINZ NZ Suburbs and Localities (layer 113764)"
curl -fsS --retry 5 --retry-delay 10 -o "$NZ_GEOJSON.part" \
  "https://data.linz.govt.nz/services;key=${LINZ_API_KEY}/wfs?service=WFS&version=2.0.0&request=GetFeature&typeNames=layer-113764&outputformat=json"
NZ_COUNT="$(python3 -c 'import json, sys; print(len(json.load(open(sys.argv[1]))["features"]))' "$NZ_GEOJSON.part")"
[ "$NZ_COUNT" -gt 6000 ] || { echo "LINZ returned only $NZ_COUNT features" >&2; exit 1; }
mv "$NZ_GEOJSON.part" "$NZ_GEOJSON"
NZ_VERSION="$(date -u +%Y%m%d)"
log "LINZ: $NZ_COUNT features (retrieved $NZ_VERSION)"

# ── Combine ─────────────────────────────────────────────────────────────────
rm -f "$OUT"/boundaries-pip.fgb "$OUT"/boundaries.csv "$WORK"/layer-*.geojsonl
log "Building the combined areas table"
# In-memory database; .bail makes any SQL error fail the build. Geometries are
# repaired and tagged EPSG:4326 so GDA2020 (AU) and NZGD2000 (NZ) sources can be
# combined — both datums agree with WGS84 to within a couple of metres.
"$DUCKDB" <<SQL
.bail on
INSTALL spatial; LOAD spatial;
SET geometry_always_xy = true;

CREATE TABLE au_localities AS
  SELECT LOC_PID AS id, LOC_NAME AS name, LOC_CLASS AS source_type, STATE AS state,
         ST_SetCRS(ST_MakeValid(geom), 'EPSG:4326') AS geom
  FROM ($(union_shp "$LOC_DIR" localities));
CREATE TABLE au_lgas AS
  SELECT LGA_PID AS id, LGA_NAME AS official_name, coalesce(nullif(ABB_NAME, ''), LGA_NAME) AS name, STATE AS state,
         ST_SetCRS(ST_MakeValid(geom), 'EPSG:4326') AS geom
  FROM ($(union_shp "$LGA_DIR" lga));
CREATE TABLE au_states AS
  SELECT ST_PID_26 AS id, ST_NAME_26 AS name, file_region AS region,
         ST_SetCRS(ST_MakeValid(geom), 'EPSG:4326') AS geom
  FROM ($(union_shp "$STATE_DIR" state_2026 with_region));
CREATE TABLE nz AS
  SELECT * EXCLUDE (geom), ST_SetCRS(ST_MakeValid(geom), 'EPSG:4326') AS geom FROM ST_Read('$NZ_GEOJSON');

CREATE TABLE areas AS
  SELECT 'au-loc:' || id AS id, name, NULL::VARCHAR AS additional_name, NULL::VARCHAR AS official_name,
         'locality' AS subtype, 'land' AS class, 'AU' AS country, 'AU-' || state AS region,
         'Geoscape' AS source, source_type, NULL::VARCHAR AS major_name,
         NULL::VARCHAR AS territorial_authority, NULL::INTEGER AS population_estimate, geom
  FROM au_localities
  UNION ALL
  SELECT 'au-lga:' || id, name, NULL, official_name,
         'county', CASE WHEN official_name IN ($AU_WATER_LGAS) THEN 'maritime' ELSE 'land' END, 'AU', 'AU-' || state,
         'Geoscape', 'Local Government Area', NULL, NULL, NULL, geom
  FROM au_lgas
  UNION ALL
  SELECT 'au-state:' || id, name, NULL, NULL, 'region', 'land', 'AU', region,
         'ABS', 'State/Territory', NULL, NULL, NULL, geom
  FROM au_states
  UNION ALL
  SELECT 'nz-sal:' || id, name, nullif(additional_name, ''), NULL,
         'locality', CASE WHEN type IN ($NZ_WATER_TYPES) THEN 'maritime' ELSE 'land' END, 'NZ', NULL,
         'LINZ', type, nullif(major_name, ''),
         nullif(territorial_authority, 'Area outside Territorial Authority'), population_estimate, geom
  FROM nz
  UNION ALL
  SELECT 'nz-ta:' || territorial_authority, territorial_authority, NULL, NULL, 'county', 'land', 'NZ', NULL,
         'LINZ', 'Territorial Authority', NULL, NULL, NULL, ST_Union_Agg(geom)
  FROM nz
  WHERE territorial_authority <> 'Area outside Territorial Authority'
  GROUP BY territorial_authority;

SELECT country, subtype, class, count(*) AS rows, count(DISTINCT id) AS areas FROM areas GROUP BY ALL ORDER BY ALL;

COPY (SELECT * FROM areas)
  TO '$OUT/boundaries-pip.fgb' WITH (FORMAT GDAL, DRIVER 'FlatGeobuf', LAYER_CREATION_OPTIONS 'SPATIAL_INDEX=YES');

-- One row per area. Australian localities get the LGA containing a point on their
-- surface. Both sides are filtered first so the join condition is purely spatial,
-- which lets DuckDB use a spatial join instead of testing every pair.
CREATE TABLE au_locality_points AS
  SELECT id, ST_PointOnSurface(geom) AS pt FROM areas WHERE subtype = 'locality' AND country = 'AU';
CREATE TABLE au_county_polygons AS
  SELECT name, geom FROM areas WHERE subtype = 'county' AND class = 'land' AND country = 'AU';
COPY (
  WITH loc AS (
    SELECT p.id, any_value(c.name) AS county
    FROM au_locality_points p JOIN au_county_polygons c ON ST_Contains(c.geom, p.pt)
    GROUP BY p.id
  )
  SELECT a.id, any_value(a.name) AS name, any_value(a.additional_name) AS additional_name,
         any_value(a.official_name) AS official_name, any_value(a.subtype) AS subtype, any_value(a.class) AS class,
         any_value(a.country) AS country, any_value(a.region) AS region,
         coalesce(any_value(loc.county), any_value(a.territorial_authority)) AS county,
         any_value(a.major_name) AS major_name, any_value(a.population_estimate) AS population_estimate,
         any_value(a.source) AS source, any_value(a.source_type) AS source_type
  FROM areas a LEFT JOIN loc USING (id)
  GROUP BY a.id
  ORDER BY country, subtype, name
) TO '$OUT/boundaries.csv' (HEADER, DELIMITER ',');

-- Per-layer newline-delimited GeoJSON for tippecanoe.
COPY (SELECT id, name, additional_name, subtype, country, region, source_type, major_name, territorial_authority, population_estimate, geom
      FROM areas WHERE subtype = 'locality' AND class = 'land')
  TO '$WORK/layer-locality.geojsonl' WITH (FORMAT GDAL, DRIVER 'GeoJSONSeq');
COPY (SELECT id, name, subtype, country, region, source_type, geom
      FROM areas WHERE class = 'maritime')
  TO '$WORK/layer-water.geojsonl' WITH (FORMAT GDAL, DRIVER 'GeoJSONSeq');
COPY (SELECT id, name, official_name, subtype, country, region, source_type, geom
      FROM areas WHERE subtype = 'county' AND class = 'land')
  TO '$WORK/layer-county.geojsonl' WITH (FORMAT GDAL, DRIVER 'GeoJSONSeq');
COPY (SELECT id, name, subtype, country, region, source_type, geom
      FROM areas WHERE subtype = 'region')
  TO '$WORK/layer-region.geojsonl' WITH (FORMAT GDAL, DRIVER 'GeoJSONSeq');
SQL
ls -lh "$OUT/boundaries-pip.fgb" "$OUT/boundaries.csv"

# ── Tiles ───────────────────────────────────────────────────────────────────
if [ -z "${SKIP_TILES:-}" ]; then
  LAYERS=(--named-layer=locality:"$WORK/layer-locality.geojsonl"
          --named-layer=water:"$WORK/layer-water.geojsonl"
          --named-layer=county:"$WORK/layer-county.geojsonl"
          --named-layer=region:"$WORK/layer-region.geojsonl")

  log "Generating PIP PMTiles (zoom $PIP_ZOOM, full precision)"
  tippecanoe --output="$OUT/boundaries-pip.pmtiles" --force \
    --name="AU/NZ Boundaries (PIP)" \
    --description="High-precision boundaries for point-in-polygon queries" \
    --attribution="$ATTRIBUTION" \
    --minimum-zoom="$PIP_ZOOM" --maximum-zoom="$PIP_ZOOM" \
    --no-feature-limit --no-tile-size-limit --no-tile-compression \
    --detect-shared-borders --no-simplification-of-shared-nodes --simplification=1 \
    --read-parallel "${LAYERS[@]}"

  log "Generating render PMTiles (zooms $RENDER_MIN_ZOOM-$RENDER_MAX_ZOOM, simplified)"
  tippecanoe --output="$OUT/boundaries-render.pmtiles" --force \
    --name="AU/NZ Boundaries (Render)" \
    --description="Boundaries optimised for map rendering" \
    --attribution="$ATTRIBUTION" \
    --minimum-zoom="$RENDER_MIN_ZOOM" --maximum-zoom="$RENDER_MAX_ZOOM" \
    --no-feature-limit --no-tile-size-limit \
    --detect-shared-borders --no-simplification-of-shared-nodes \
    --read-parallel "${LAYERS[@]}"
fi

# ── Versions ────────────────────────────────────────────────────────────────
TAG="boundaries-au${AU_VERSION}-nz${NZ_VERSION}"
cat > "$OUT/versions.env" <<EOF
TAG=$TAG
GEOSCAPE_RELEASE=$GEOSCAPE_RELEASE
AU_VERSION=$AU_VERSION
NZ_VERSION=$NZ_VERSION
NZ_FEATURES=$NZ_COUNT
EOF
if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "tag=$TAG"
    echo "geoscape_release=$GEOSCAPE_RELEASE"
    echo "au_version=$AU_VERSION"
    echo "nz_version=$NZ_VERSION"
  } >> "$GITHUB_OUTPUT"
fi
log "Done: $TAG"
ls -lh "$OUT"
