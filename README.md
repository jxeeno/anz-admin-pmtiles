# anz-admin-pmtiles

Administrative and locality boundaries for **Australia and New Zealand**, extracted
from the [Overture Maps](https://overturemaps.org) divisions theme and published as
ready-to-use files.

A GitHub Actions workflow builds the files monthly from the latest Overture release
and publishes them as a [GitHub Release](../../releases) tagged
`boundaries-<overture release>` (e.g. `boundaries-2026-08-19.0`). It can also be run
manually for a specific Overture release.

## Files

| File | Format | Description |
|---|---|---|
| `boundaries-pip.pmtiles` | [PMTiles](https://github.com/protomaps/PMTiles) (MVT) | Single zoom level (z15), no simplification, uncompressed tiles. Suited to point lookups from vector tiles. |
| `boundaries-pip.fgb` | [FlatGeobuf](https://flatgeobuf.org) | Full-precision, unclipped polygons with a packed Hilbert R-tree spatial index. Suited to point-in-polygon and bbox queries; can be memory-mapped or read over HTTP range requests. |
| `boundaries-render.pmtiles` | PMTiles (MVT) | Zoom levels 4–14 with standard simplification. Suited to map display. |
| `boundaries.csv` | CSV | One row per division with its parent in the Overture hierarchy. |

## Layers / subtypes

Each PMTiles file has one layer per Overture division subtype; the FlatGeobuf file
contains all of them, distinguished by the `subtype` column.

| Layer | What it contains |
|---|---|
| `country` | Countries |
| `region` | States and territories (AU), regions (NZ) |
| `county` | Local government areas (councils, shires, districts) |
| `locality` | Cities, towns, suburbs and localities |
| `macrohood` | Large named areas within a locality — in major cities this is often where suburbs are modelled |
| `neighborhood` | Neighbourhoods |
| `microhood` | Small named areas within neighbourhoods |

Overture's modelling varies by place: in some areas suburbs are `locality` polygons,
while in large metropolitan areas the `locality` may cover the whole city with
suburbs represented as `macrohood`. For the most specific named area at a point, check
the finer subtypes first.

Polygons of the same subtype can overlap — for example, a point in central Sydney is
inside both the `Sydney CBD` and `Haymarket` macrohoods. If you need a single answer,
prefer the smallest containing polygon.

## Attributes

| Attribute | Files | Description |
|---|---|---|
| `id` | all | Overture division area ID |
| `name` | all | Primary name |
| `subtype` | all | Division subtype (see above) |
| `admin_level` | all | Position in the country's administrative hierarchy (lower is higher level); not set for every subtype |
| `class` | `.fgb` | `land` or `maritime` boundary |
| `country` | `.fgb`, `.csv` | ISO 3166-1 alpha-2 code (`AU`, `NZ`) |
| `region` | `.fgb`, `.csv` | ISO 3166-2 code (e.g. `AU-NSW`) |
| `parent_division_id`, `parent_name`, `parent_subtype` | `.csv` | Parent division in Overture's default hierarchy |

Some divisions have both a `land` and a `maritime` area, so a point can fall inside
two features of the same subtype and name. Filter on `class = 'land'` (FlatGeobuf) if
you only want land boundaries.

## Examples

Inspect a PMTiles file:

```sh
pmtiles show https://github.com/jxeeno/anz-admin-pmtiles/releases/download/boundaries-2026-08-19.0/boundaries-pip.pmtiles
```

Query the FlatGeobuf file with GDAL (bbox around a point):

```sh
ogrinfo -ro -al -spat 151.20 -33.87 151.21 -33.86 boundaries-pip.fgb
```

Or with DuckDB:

```sql
INSTALL spatial; LOAD spatial;
SELECT name, subtype
FROM ST_Read('boundaries-pip.fgb')
WHERE ST_Contains(geom, ST_Point(151.2070, -33.8832));
```

## Source and licence

Data is derived from the Overture Maps Foundation
[divisions theme](https://docs.overturemaps.org/guides/divisions/), which includes
data from OpenStreetMap. Use of the data must follow the Overture divisions licence
and attribution requirements:

> © OpenStreetMap contributors, Overture Maps Foundation
