#!/usr/bin/bash

#SBATCH --job-name=mcmicro_iqview
#SBATCH --partition=b40x4-long
#SBATCH --time=24:00:00
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --output=mcmicro_iqview_%A_%a.log
#SBATCH --mem=200gb

# Submit an array with one task per manifest row (excluding the header):

# This script launches an array of jobs, each processing a single ROI from the samples.tsv
# SAMPLES:
# samples=/lustre/nvwulf/projects/GenomicsCore-nvwulf/agilgomez/workshop/tonsils_exp1r/2.samples.tsv
# sample_count=$(($(wc -l < "$samples") - 1))

#### For multiple ROIs use: --array=1-"$sample_count"
#### For one ROI use: --array=1

# PARAMS (select a params file, or make your own):
# params=4.params_p_cellpose3.yml (ROI1)
# params=4.params_r_cellpose3.yml (ROI1)
# params=4.params_r_s3seg_cytoring.yml (ROI2)
# params=4.params_r_s3seg_multichannel.yml

# sbatch --array=1 4.mcmicro_macsima2mc.sh  "$params"   "$samples"   0.nvwulf.config



# Starting with preprocessed data (already stitched and registered), use the following command:
# sbatch --array=1 4.mcmicro_macsima2mc.sh  "$params"   "$samples"   0.nvwulf.config


set -euo pipefail

# --- Argument Parsing ---
if [[ "$#" -lt 2 ]]; then
    echo "Error: Missing required arguments." >&2
    echo "Usage: sbatch --array=1-N $0 <path_to_params.yml> <path_to_samples.tsv> [path_to_config]" >&2
    exit 1
fi

if [[ -z "${SLURM_ARRAY_TASK_ID:-}" ]]; then
    echo "Error: Submit this script as a Slurm array, for example: sbatch --array=1-13 $0 ..." >&2
    exit 1
fi

# Convert input paths to absolute paths before changing directories.
params_file=$(readlink -f "$1")
array_config=$(readlink -f "$2")
config=$(readlink -f "${3:-/lustre/nvwulf/projects/ShroyerGroup-nvwulf/lyanne_results/0.nvwulf.config}")

for file in "$params_file" "$array_config" "$config"; do
    if [[ ! -f "$file" ]]; then
        echo "Error: File not found at '$file'" >&2
        exit 1
    fi
done

export SINGULARITY_CACHEDIR="/lustre/nvwulf/scratch/$USER/singularity"
export NXF_SINGULARITY_CACHEDIR="$SINGULARITY_CACHEDIR"

module load nextflow
export NXF_VER=25.10.1

sample_entry=$(awk -F '\t' -v task_id="$SLURM_ARRAY_TASK_ID" \
    'NR > 1 && $1 == task_id { print $2; exit }' "$array_config")
if [[ -z "$sample_entry" ]]; then
    echo "Error: No sample for ArrayTaskID=$SLURM_ARRAY_TASK_ID in $array_config" >&2
    exit 1
fi

sample=$(readlink -f "$sample_entry")
if [[ ! -d "$sample" ]]; then
    echo "Error: MCMICRO sample directory not found: $sample" >&2
    exit 1
fi

sample_dir=$(dirname "$sample")
work_directory="$sample_dir/work"

cd "$sample_dir"
nextflow run labsyspharm/mcmicro \
    -resume \
    --in "$sample" \
    --params "$params_file" \
    -work-dir "$work_directory" \
    -c "$config" -with-dag flowchart.mmd