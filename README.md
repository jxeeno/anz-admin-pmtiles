# anz-admin-pmtiles

Administrative boundaries for **Australia and New Zealand**, built from official
sources and published as ready-to-use files.

A GitHub Actions workflow builds the files monthly and publishes them as a
[GitHub Release](../../releases) tagged `boundaries-au<YYYYMM>-nz<YYYYMMDD>`: the
Geoscape data version for Australia and the retrieval date for New Zealand.

## Sources

| Country | Areas | Source |
|---|---|---|
| Australia | Localities (suburbs and gazetted localities), local government areas | [Geoscape Administrative Boundaries](https://data.gov.au/data/dataset/geoscape-administrative-boundaries), published quarterly on data.gov.au |
| Australia | States and territories | ABS Australian Statistical Geography Standard, supplied in the same Geoscape package |
| New Zealand | Suburbs, localities, islands, bays and lakes | [LINZ NZ Suburbs and Localities](https://data.linz.govt.nz/layer/113764-nz-suburbs-and-localities/) |
| New Zealand | Territorial authorities | Derived by dissolving NZ Suburbs and Localities by territorial authority |

## Files

| File | Format | Description |
|---|---|---|
| `boundaries-pip.fgb` | [FlatGeobuf](https://flatgeobuf.org) | Full-precision, unclipped polygons with a packed Hilbert R-tree spatial index. Suited to point-in-polygon and bbox queries; can be memory-mapped or read over HTTP range requests. |
| `boundaries-pip.pmtiles` | [PMTiles](https://github.com/protomaps/PMTiles) (MVT) | Single zoom level (z15), no simplification, uncompressed tiles. |
| `boundaries-render.pmtiles` | PMTiles (MVT) | Zoom levels 4–14 with standard simplification, for map display. |
| `boundaries.csv` | CSV | One row per area with its region and county. |

## Layers

The PMTiles files have one layer per kind of area. The FlatGeobuf contains every
area, distinguished by `subtype` and `class`.

| Layer | `subtype` / `class` | Contents |
|---|---|---|
| `locality` | `locality` / `land` | Australian localities; New Zealand suburbs, localities, islands and conservation land |
| `water` | `locality` or `county` / `maritime` | New Zealand coastal bays, inland bays and lakes; Australian unincorporated harbour and bay areas (Sydney Harbour, Botany Bay) |
| `county` | `county` / `land` | Australian local government areas; New Zealand territorial authorities |
| `region` | `region` / `land` | Australian states and territories |

Water areas are kept separate so that a point-in-polygon lookup on `class = 'land'`
returns the suburb or locality a place belongs to rather than the bay or harbour
it sits over. For points just offshore (wharves, jetties), use the nearest land
locality.

Areas can be split into several polygons, so the same `id` may appear on more than
one feature.

## Attributes

| Attribute | Description |
|---|---|
| `id` | Stable identifier, prefixed by source: `au-loc:`, `au-lga:`, `au-state:`, `nz-sal:`, `nz-ta:` |
| `name` | Name. For Australian LGAs, the short name (e.g. `Upper Lachlan`) |
| `additional_name` | NZ: alternative names for the suburb or locality |
| `official_name` | AU LGAs: full name (e.g. `Upper Lachlan Shire Council`) |
| `subtype` | `locality`, `county` or `region` |
| `class` | `land` or `maritime` |
| `country` | `AU` or `NZ` |
| `region` | AU: ISO 3166-2 state code (e.g. `AU-NSW`) |
| `source` | `Geoscape`, `ABS` or `LINZ` |
| `source_type` | Classification in the source, e.g. `Gazetted Locality`, `Local Government Area`, `Suburb`, `Coastal Bay` |
| `major_name` | NZ: the town or city a suburb or locality belongs to |
| `territorial_authority` | NZ: the territorial authority a suburb or locality is in |
| `population_estimate` | NZ: estimated population |
| `county` | `boundaries.csv` only: the LGA or territorial authority an area is in |

## Examples

Query the FlatGeobuf with DuckDB:

```sql
INSTALL spatial; LOAD spatial;
SELECT name, subtype, class, source_type
FROM ST_Read('boundaries-pip.fgb')
WHERE ST_Contains(geom, ST_Point(151.2070, -33.8832));
```

With GDAL (bbox around a point):

```sh
ogrinfo -ro -al -spat 151.20 -33.89 151.21 -33.88 boundaries-pip.fgb
```

Inspect a PMTiles file:

```sh
pmtiles show boundaries-pip.pmtiles
```

## Building locally

Requires `curl`, `unzip`, `python3`, [DuckDB](https://duckdb.org) and
[tippecanoe](https://github.com/felt/tippecanoe), plus a
[LINZ Data Service API key](https://data.linz.govt.nz/my/api/).

```sh
LINZ_API_KEY=... scripts/build.sh              # outputs to dist/
SKIP_TILES=1 LINZ_API_KEY=... scripts/build.sh # FlatGeobuf and CSV only
```

Downloads are cached in `work/`.

## Earlier releases

Releases tagged `boundaries-<Overture release>` (up to `boundaries-2026-08-19.0`) were
built from the Overture Maps divisions theme with a different layer set (`locality`,
`macrohood`, `neighborhood`, `microhood`, `county`, `region`, `country`). They remain
available but are no longer updated.

## Licence and attribution

- Incorporates or developed using Administrative Boundaries © Geoscape Australia
  licensed by the Commonwealth of Australia under
  [Creative Commons Attribution 4.0 International licence (CC BY 4.0)](https://creativecommons.org/licenses/by/4.0/).
- Based on Australian Bureau of Statistics data, licensed under CC BY 4.0.
- Sourced from the LINZ Data Service and licensed for reuse under the CC BY 4.0
  licence.
