#!/usr/bin/env bash

# Submit one nf-core/mcmicro run for a staged MACSima sample.
# The staged sample must contain a raw/ directory and markers.csv.
#SBATCH --job-name=mcmicro_nfcore
#SBATCH --partition=b40x4-long
#SBATCH --time=24:00:00
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --mem=200gb

set -euo pipefail

usage() {
    cat >&2 <<'EOF'
Usage:
  4.mcmicro_nfcore.sh --input <raw-or-sample-directory> [options]

The input may be either a staged sample directory containing raw/ and
markers.csv, or the raw/ directory itself. Per-cycle input directories,
samplesheet.csv, and markersheet.csv are created beside the staged sample.

Options:
  --outdir DIR          nf-core output directory (default: <sample>/nfcore)
  --config FILE         Nextflow config (default: ./0.nvwulf.config)
  --work-dir DIR        Nextflow work directory (default: <sample>/work_nfcore)
  --profile PROFILE     Nextflow profile (default: singularity)
  --segmentation LIST   nf-core segmentation list (default: mccellpose)
  --tma                 Enable TMA dearraying
  --no-backsub          Do not run background subtraction
  --prepare-only        Create input files but do not run Nextflow
  -h, --help            Show this help
EOF
}

input_path=
outdir=
config=
work_dir=
profile=singularity
segmentation=mccellpose
backsub=true
tma=false
prepare_only=false

while [[ "$#" -gt 0 ]]; do
    case "$1" in
        --input)
            [[ "$#" -ge 2 ]] || { echo "Error: --input requires a value." >&2; exit 2; }
            input_path=$2
            shift 2
            ;;
        --outdir|--config|--work-dir|--profile|--segmentation)
            [[ "$#" -ge 2 ]] || { echo "Error: $1 requires a value." >&2; exit 2; }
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
            usage
            exit 2
            ;;
    esac
done

[[ -n "$input_path" ]] || { echo "Error: --input is required." >&2; usage; exit 2; }
input_path=$(readlink -f "$input_path")
[[ -d "$input_path" ]] || { echo "Error: Input directory not found: $input_path" >&2; exit 1; }

if [[ "$(basename "$input_path")" == "raw" ]]; then
    raw_dir=$input_path
    sample_dir=$(dirname "$raw_dir")
else
    sample_dir=$input_path
    raw_dir="$sample_dir/raw"
fi

[[ -d "$raw_dir" ]] || {
    echo "Error: Expected staged image directory at '$raw_dir'." >&2
    exit 1
}
markers_source="$sample_dir/markers.csv"
[[ -f "$markers_source" ]] || {
    echo "Error: Staging manifest not found at '$markers_source'." >&2
    echo "Run the staging step first or place markers.csv beside raw/." >&2
    exit 1
}

outdir=${outdir:-"$sample_dir/nfcore"}
work_dir=${work_dir:-"$sample_dir/work_nfcore"}
config=${config:-"$(dirname "$0")/0.nvwulf.config"}
outdir=$(readlink -m "$outdir")
work_dir=$(readlink -m "$work_dir")
config=$(readlink -f "$config")
[[ -f "$config" ]] || { echo "Error: Config file not found: $config" >&2; exit 1; }

input_dir="$sample_dir/nfcore_input"
cycle_root="$input_dir/cycles"
samplesheet="$input_dir/samplesheet.csv"
markersheet="$input_dir/markersheet.csv"
mkdir -p "$cycle_root"

declare -A cycle_dirs=()
image_count=0
while IFS= read -r -d '' image; do
    filename=$(basename "$image")
    if [[ "$filename" =~ cycle-([0-9]+)- ]]; then
        cycle_number=$((10#${BASH_REMATCH[1]}))
    else
        echo "Error: Cannot determine cycle number from '$filename'." >&2
        exit 1
    fi
    cycle_name=$(printf 'cycle-%03d' "$cycle_number")
    cycle_dir="$cycle_root/$cycle_name"
    mkdir -p "$cycle_dir"
    link="$cycle_dir/$filename"
    if [[ -e "$link" || -L "$link" ]]; then
        [[ "$(readlink -f "$link")" == "$image" ]] || {
            echo "Error: Refusing to replace existing input link '$link'." >&2
            exit 1
        }
    else
        ln -s "$image" "$link"
    fi
    cycle_dirs["$cycle_number"]=$cycle_dir
    image_count=$((image_count + 1))
done < <(find "$raw_dir" -maxdepth 1 -type f \( -name '*.ome.tif' -o -name '*.ome.tiff' \) -print0 | sort -z)

(( image_count > 0 )) || { echo "Error: No OME-TIFF images found in '$raw_dir'." >&2; exit 1; }

sample_name=$(basename "$sample_dir")
[[ "$sample_name" != *[[:space:]]* ]] || {
    echo "Error: Sample name cannot contain whitespace: '$sample_name'." >&2
    exit 1
}
{
    printf 'sample,cycle_number,image_tiles\n'
    for cycle_number in $(printf '%s\n' "${!cycle_dirs[@]}" | sort -n); do
        printf '%s,%s,%s\n' "$sample_name" "$cycle_number" "${cycle_dirs[$cycle_number]}"
    done
} > "$samplesheet"

python3 - "$markers_source" "$markersheet" "$backsub" <<'PY'
import csv
import sys

source, destination, backsub = sys.argv[1], sys.argv[2], sys.argv[3] == "true"
required = {"channel_number", "cycle_number", "marker_name"}
columns = [
    "channel_number", "cycle_number", "marker_name", "filter",
    "exposure", "background", "remove",
]

with open(source, newline="") as source_file:
    reader = csv.DictReader(source_file)
    if reader.fieldnames is None or not required.issubset(
        {name.lower() for name in reader.fieldnames}
    ):
        raise SystemExit(
            "Error: markers.csv must contain channel_number, cycle_number, "
            "and marker_name."
        )
    names = {name.lower(): name for name in reader.fieldnames}
    rows = []
    for row in reader:
        output = {}
        for column in columns:
            value = row.get(names.get(column, ""), "")
            if column == "remove":
                value = {"TRUE": "true", "FALSE": "false"}.get(
                    value.strip().upper(), value
                )
            output[column] = value
        if backsub and not output["exposure"].strip():
            raise SystemExit(
                "Error: Background subtraction requires exposure values in "
                f"{source} (channel {output['channel_number']})."
            )
        rows.append(output)

if not rows:
    raise SystemExit(f"Error: No marker rows found in {source}.")

# nf-core validates marker_name globally, whereas the legacy manifest permits
# the same marker (for example DAPI) once per cycle.
seen = {}
for row in rows:
    original = row["marker_name"]
    count = seen.get(original, 0) + 1
    seen[original] = count
    if count > 1:
        row["marker_name"] = f"{original}__cycle_{row['cycle_number']}"

renamed = {name for name, count in seen.items() if count > 1}
for row in rows:
    background = row["background"].strip()
    if background in renamed:
        raise SystemExit(
            f"Error: Background marker '{background}' occurs in multiple cycles "
            "and cannot be disambiguated automatically."
        )

with open(destination, "w", newline="") as destination_file:
    writer = csv.DictWriter(destination_file, fieldnames=columns)
    writer.writeheader()
    writer.writerows(rows)
PY

echo "Created:"
echo "  samplesheet: $samplesheet"
echo "  markersheet: $markersheet"
echo "  cycle directories: $cycle_root"

if [[ "$prepare_only" == true ]]; then
    exit 0
fi

export SINGULARITY_CACHEDIR="${SINGULARITY_CACHEDIR:-/lustre/nvwulf/scratch/$USER/singularity}"
export NXF_SINGULARITY_CACHEDIR="${NXF_SINGULARITY_CACHEDIR:-$SINGULARITY_CACHEDIR}"
if ! command -v nextflow >/dev/null 2>&1; then
    command -v module >/dev/null 2>&1 || {
        echo "Error: nextflow is not on PATH and the module command is unavailable." >&2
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

printf 'Launching nf-core/mcmicro 2.0.0 with background subtraction=%s\n' "$backsub"
nextflow "${nextflow_args[@]}"
