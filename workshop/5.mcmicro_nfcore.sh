#!/usr/bin/env bash
#SBATCH --job-name=mcmicro_nfcore
#SBATCH --partition=b40x4-long
#SBATCH --time=24:00:00
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=2
#SBATCH --mem=32G
#SBATCH --output=mcmicro_nfcore_%A_%a.out

# sbatch /lustre/nvwulf/projects/GenomicsCore-nvwulf/agilgomez/MACSIMA_MCMICRO/workshop/5.mcmicro_nfcore.sh --input /lustre/nvwulf/projects/GenomicsCore-nvwulf/agilgomez/MACSIMA_MCMICRO/workshop/tonsils_exp1r/4_ROI4/rack-01-well-C01-roi-004-exp-2 --prepare-only

set -euo pipefail

usage() {
    cat <<'EOF'
Run nf-core/mcmicro 2.0.0 on staged MACSima samples.

Usage:
  sbatch 5.mcmicro_nfcore.sh --input <sample-dir-or-raw-dir> [options]
  sbatch --array=1-N 5.mcmicro_nfcore.sh --samples <2.samples.tsv> [options]

The sample directory must contain raw/ and markers.csv. Alternatively,
--input may point directly to raw/.
The TSV manifest must have ArrayTaskID and Sample columns, as written by
3.staging.nf. Each array task runs one sample.

Options:
  --outdir DIR          Output directory; in array mode, each sample gets a
                        subdirectory named after its sample (default: <sample>/nfcore)
  --config FILE         Nextflow config (default: workshop/0.nvwulf.config)
  --work-dir DIR        Nextflow work directory; in array mode, each sample
                        gets a subdirectory named after its sample
                        (default: <sample>/work_nfcore)
  --profile NAME        Nextflow profile (default: singularity)
  --segmentation NAME   Segmentation module (default: mccellpose)
  --tma                 Enable TMA dearraying
  --no-backsub          Disable background subtraction
  --prepare-only        Generate input files without running Nextflow
  -h, --help            Show this help
EOF
}

input_path=
samples_manifest=
outdir=
config=
work_dir=
profile=singularity
segmentation=mccellpose
backsub=true
tma=false
prepare_only=false

while (($#)); do
    case "$1" in
        --input)
            (($# >= 2)) || { echo "Error: --input requires a value." >&2; exit 2; }
            input_path=$2
            shift 2
            ;;
        --samples)
            (($# >= 2)) || { echo "Error: --samples requires a value." >&2; exit 2; }
            samples_manifest=$2
            shift 2
            ;;
        --outdir|--config|--work-dir|--profile|--segmentation)
            (($# >= 2)) || { echo "Error: $1 requires a value." >&2; exit 2; }
            case "$1" in
                --outdir) outdir=$2 ;;
                --config) config=$2 ;;
                --work-dir) work_dir=$2 ;;
                --profile) profile=$2 ;;
                --segmentation) segmentation=$2 ;;
            esac
            shift 2
            ;;
        --tma) tma=true; shift ;;
        --no-backsub) backsub=false; shift ;;
        --prepare-only) prepare_only=true; shift ;;
        -h|--help) usage; exit 0 ;;
        *)
            echo "Error: Unknown argument '$1'." >&2
            usage >&2
            exit 2
            ;;
    esac
done

if [[ -n "$input_path" && -n "$samples_manifest" ]]; then
    echo "Error: Use either --input or --samples, not both." >&2
    exit 2
fi

if [[ -z "$input_path" && -z "$samples_manifest" ]]; then
    echo "Error: Either --input or --samples is required." >&2
    usage >&2
    exit 2
fi

array_mode=false
if [[ -n "$samples_manifest" ]]; then
    [[ -n "${SLURM_ARRAY_TASK_ID:-}" ]] || {
        echo "Error: --samples requires submission as a Slurm array." >&2
        exit 1
    }
    [[ "$SLURM_ARRAY_TASK_ID" =~ ^[0-9]+$ ]] || {
        echo "Error: Invalid SLURM_ARRAY_TASK_ID: $SLURM_ARRAY_TASK_ID" >&2
        exit 1
    }
    samples_manifest=$(readlink -f "$samples_manifest")
    [[ -f "$samples_manifest" ]] || {
        echo "Error: Sample manifest not found: $samples_manifest" >&2
        exit 1
    }
    input_path=$(awk -F '\t' -v task_id="$SLURM_ARRAY_TASK_ID" \
        'NR > 1 && $1 == task_id { print $2; exit }' "$samples_manifest")
    [[ -n "$input_path" ]] || {
        echo "Error: No sample for ArrayTaskID=$SLURM_ARRAY_TASK_ID in $samples_manifest" >&2
        exit 1
    }
    array_mode=true
elif [[ -n "${SLURM_ARRAY_TASK_ID:-}" ]]; then
    echo "Error: Array jobs must use --samples <2.samples.tsv>, not --input." >&2
    exit 1
fi

input_path=$(readlink -f "$input_path")
[[ -d "$input_path" ]] || { echo "Error: Input directory not found: $input_path" >&2; exit 1; }

if [[ "$(basename "$input_path")" == raw ]]; then
    raw_dir=$input_path
    sample_dir=$(dirname "$raw_dir")
else
    sample_dir=$input_path
    raw_dir="$sample_dir/raw"
fi

raw_dir=$(readlink -f "$raw_dir")
[[ -d "$raw_dir" ]] || { echo "Error: Staged raw/ directory not found: $raw_dir" >&2; exit 1; }
markers_source="$sample_dir/markers.csv"
[[ -f "$markers_source" ]] || {
    echo "Error: Expected per-sample markers.csv at $markers_source" >&2
    exit 1
}
sample_name=$(basename "$sample_dir")
[[ "$sample_name" != *[[:space:]]* ]] || {
    echo "Error: Sample name cannot contain whitespace: '$sample_name'." >&2
    exit 1
}

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
if [[ "$array_mode" == true ]]; then
    outdir=${outdir:+"$outdir/$sample_name"}
    work_dir=${work_dir:+"$work_dir/$sample_name"}
fi
outdir=${outdir:-"$sample_dir/nfcore"}
work_dir=${work_dir:-"$sample_dir/work_nfcore"}
if [[ -z "$config" ]]; then
    if [[ -n "${SLURM_SUBMIT_DIR:-}" && -f "$SLURM_SUBMIT_DIR/0.nvwulf.config" ]]; then
        config="$SLURM_SUBMIT_DIR/0.nvwulf.config"
    else
        config="$script_dir/0.nvwulf.config"
    fi
fi
outdir=$(readlink -m "$outdir")
work_dir=$(readlink -m "$work_dir")
config=$(readlink -f "$config")
[[ -f "$config" ]] || { echo "Error: Nextflow config not found: $config" >&2; exit 1; }

input_dir="$sample_dir/nfcore_input"
samplesheet="$input_dir/samplesheet.csv"
markersheet="$input_dir/markersheet.csv"
mkdir -p "$input_dir"

python3 - "$markers_source" "$markersheet" "$backsub" "$samplesheet" "$raw_dir" "$sample_name" <<'PY'
import csv
import re
import sys
from collections import Counter
from pathlib import Path

source, destination, backsub, samplesheet, raw_dir, sample_name = (
    sys.argv[1], sys.argv[2], sys.argv[3] == "true",
    sys.argv[4], Path(sys.argv[5]), sys.argv[6],
)
required = {"channel_number", "cycle_number", "marker_name", "remove"}
columns = [
    "channel_number", "cycle_number", "marker_name", "filter",
    "exposure", "background", "remove",
]
image_pattern = re.compile(r"^cycle-(\d+)-src-([BS])-.*\.ome\.tiff?$")

with open(source, newline="") as source_file:
    reader = csv.DictReader(source_file)
    if reader.fieldnames is None:
        raise SystemExit(f"Error: No header found in {source}.")
    names = {name.strip().lower(): name for name in reader.fieldnames}
    if not required.issubset(names):
        raise SystemExit(
            "Error: markers.csv must contain channel_number, cycle_number, "
            "and marker_name."
        )

    marker_rows = []
    for row in reader:
        output = {
            column: (row.get(names.get(column, ""), "") or "").strip()
            for column in columns
        }
        remove_flag = output["remove"].upper()
        if remove_flag not in {"", "TRUE", "FALSE"}:
            raise SystemExit(
                f"Error: Invalid remove value '{output['remove']}' in {source}."
            )
        output["_source"] = "B" if remove_flag == "TRUE" else "S"
        output["_original_cycle"] = int(output["cycle_number"])
        output["_original_marker"] = output["marker_name"]
        if output["remove"]:
            output["remove"] = {"TRUE": "true", "FALSE": "false"}[remove_flag]
        if backsub and not output["exposure"] and output["background"]:
            raise SystemExit(
                f"Error: Background subtraction requires an exposure for "
                f"channel {output['channel_number']} in {source}."
            )
        marker_rows.append(output)

if not marker_rows:
    raise SystemExit(f"Error: No marker rows found in {source}.")

images = []
for image in raw_dir.iterdir():
    if not image.is_file() or not image.name.endswith((".ome.tif", ".ome.tiff")):
        continue
    match = image_pattern.match(image.name)
    if not match:
        raise SystemExit(
            f"Error: Cannot parse original cycle/source from OME-TIFF '{image}'."
        )
    images.append((int(match.group(1)), match.group(2), image.resolve()))

images.sort(key=lambda item: (item[0], 0 if item[1] == "B" else 1))
if not images:
    raise SystemExit(f"Error: No MACSima cycle OME-TIFF files found in {raw_dir}.")

original_cycles = sorted({cycle for cycle, _, _ in images})
if original_cycles != list(range(1, max(original_cycles) + 1)):
    raise SystemExit(
        "Error: MACSima image cycles must start at 1 and be sequential."
    )

image_cycle_by_source = {}
for original_cycle in original_cycles:
    for source_name in ("B", "S"):
        matches = [
            image for cycle, source_type, image in images
            if cycle == original_cycle and source_type == source_name
        ]
        if len(matches) != 1:
            raise SystemExit(
                f"Error: Expected one src-{source_name} OME-TIFF for original "
                f"cycle {original_cycle}, found {len(matches)}."
            )
        image_cycle_by_source[(original_cycle, source_name)] = (
            2 * (original_cycle - 1) + (1 if source_name == "B" else 2)
        )

image_rows = []
with open(samplesheet, "w", newline="") as sample_file:
    writer = csv.DictWriter(
        sample_file, fieldnames=["sample", "cycle_number", "image_tiles"]
    )
    writer.writeheader()
    for original_cycle, source_type, image in images:
        cycle_number = image_cycle_by_source[(original_cycle, source_type)]
        image_rows.append({
            "sample": sample_name,
            "cycle_number": cycle_number,
            "image_tiles": str(image),
        })
    writer.writerows(image_rows)

marker_rows.sort(key=lambda row: int(row["channel_number"]))
channel_numbers = [int(row["channel_number"]) for row in marker_rows]
if channel_numbers != list(range(1, len(marker_rows) + 1)):
    raise SystemExit("Error: Marker channel_number values must be sequential from 1.")

name_counts = Counter(row["_original_marker"] for row in marker_rows)
renamed_by_cycle = {}
used_names = set()
for row in marker_rows:
    original_cycle = row["_original_cycle"]
    source_type = row["_source"]
    if (original_cycle, source_type) not in image_cycle_by_source:
        raise SystemExit(
            f"Error: Marker rows refer to missing src-{source_type} image in "
            f"cycle {original_cycle}."
        )

    original_name = row["_original_marker"]
    marker_name = (
        f"{original_name}__cycle_{original_cycle}"
        if name_counts[original_name] > 1
        else original_name
    )
    if marker_name in used_names:
        raise SystemExit(
            f"Error: Marker names remain duplicated after cycle suffixing: {marker_name}"
        )
    used_names.add(marker_name)
    renamed_by_cycle[(original_cycle, original_name)] = marker_name
    row["marker_name"] = marker_name
    row["cycle_number"] = image_cycle_by_source[(original_cycle, source_type)]

marker_cycles = {int(row["cycle_number"]) for row in marker_rows}
expected_cycles = set(range(1, len(images) + 1))
sample_cycles = {row["cycle_number"] for row in image_rows}
if marker_cycles != expected_cycles or marker_cycles != sample_cycles:
    raise SystemExit(
        "Error: Marker-sheet cycles do not match the B/S image cycles."
    )

for row in marker_rows:
    background = row["background"]
    if background:
        original_cycle = row["_original_cycle"]
        if (original_cycle, background) not in renamed_by_cycle:
            raise SystemExit(
                f"Error: Background marker '{background}' is missing from "
                f"cycle {original_cycle}."
            )
        row["background"] = renamed_by_cycle.get(
            (original_cycle, background), background
        )

with open(destination, "w", newline="") as destination_file:
    writer = csv.DictWriter(destination_file, fieldnames=columns)
    writer.writeheader()
    writer.writerows(
        {column: row[column] for column in columns}
        for row in marker_rows
    )
PY

echo "Created nf-core input files:"
echo "  samplesheet: $samplesheet"
echo "  markersheet: $markersheet"
echo "  B/S image rows: $(($(wc -l < "$samplesheet") - 1))"

if [[ "$prepare_only" == true ]]; then
    exit 0
fi

export SINGULARITY_CACHEDIR="${SINGULARITY_CACHEDIR:-/lustre/nvwulf/scratch/$USER/singularity}"
export NXF_SINGULARITY_CACHEDIR="${NXF_SINGULARITY_CACHEDIR:-$SINGULARITY_CACHEDIR}"
if ! command -v nextflow >/dev/null 2>&1; then
    command -v module >/dev/null 2>&1 || {
        echo "Error: Nextflow is not on PATH and the module command is unavailable." >&2
        exit 1
    }
    module load nextflow
fi
export NXF_VER="${NXF_VER:-25.10.1}"

nextflow_args=(
    run nf-core/mcmicro -r 2.0.0 -resume
    --input_cycle "$samplesheet"
    --marker_sheet "$markersheet"
    --outdir "$outdir"
    --backsub "$backsub"
    --segmentation "$segmentation"
    --tma_dearray "$tma"
    -profile "$profile"
    -work-dir "$work_dir"
    -c "$config"
)

printf 'Launching nf-core/mcmicro 2.0.0 (backsub=%s) for sample %s\n' "$backsub" "$sample_name"
cd "$sample_dir"
nextflow "${nextflow_args[@]}"