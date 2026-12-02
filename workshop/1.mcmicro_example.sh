#!/bin/bash

#SBATCH --job-name=mcmicro_head
#SBATCH --partition=b40x4-long
#SBATCH --ntasks=1
#SBATCH --mem=8G                   
#SBATCH --time=08:00:00
#SBATCH --output=mcmicro_head_%j.log

# --- Execution ---
# Note: Nextflow will now submit individual tasks to the GPU nodes 
# automatically if your 'nvwulf.config' is configured for SLURM.

# srun -p b40x4-long --ntasks=1 --mem=8G --time=8:00:00 --job-name=mcmicro_head   --pty bash

# --- Environment Setup ---
export SINGULARITY_CACHEDIR=/lustre/nvwulf/scratch/$USER/singularity
export NXF_SINGULARITY_CACHEDIR=/lustre/nvwulf/scratch/$USER/singularity

module load nextflow
export NXF_VER=25.10.1


nextflow run labsyspharm/mcmicro \
    -resume \
    --in exemplar-001 \
    -profile singularity \
    -c 0.nvwulf.config \
    --params exemplar-001/params.yml

    # Ex1: 18 min
    # Ex2: 27 min