#!/bin/bash

export SINGULARITY_CACHEDIR=/lustre/nvwulf/scratch/$USER/singularity
export NXF_SINGULARITY_CACHEDIR=/lustre/nvwulf/scratch/$USER/singularity

module load nextflow
export NXF_VER=25.10.1

nextflow run labsyspharm/mcmicro/exemplar.nf --name exemplar-001 --path .

nextflow run labsyspharm/mcmicro/exemplar.nf --name exemplar-002 --path .

rm work -rfv