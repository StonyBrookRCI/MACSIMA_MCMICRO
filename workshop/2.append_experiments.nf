nextflow.enable.dsl=2

// Example run:
// Open a tmux session:
// tmux
// export SINGULARITY_CACHEDIR=/lustre/nvwulf/scratch/$USER/singularity
// export NXF_SINGULARITY_CACHEDIR=/lustre/nvwulf/scratch/$USER/singularity
// export JAVA_HOME=/usr/lib/jvm/java-17-openjdk-17.0.21.0.9-2.2.el9_8.x86_64
// export PATH="$JAVA_HOME/bin:$PATH"
// export NXF_VER=25.10.1
// module load nextflow

// RawData:
// nextflow run 2.append_experiments.nf --rawdata --inputs '/lustre/nvwulf/projects/GenomicsCore-nvwulf/agilgomez/workshop/tonsils/exp1/RawData/R1/C1,/lustre/nvwulf/projects/GenomicsCore-nvwulf/agilgomez/workshop/tonsils/exp2/RawData/R1/C1' --outdir '/lustre/nvwulf/projects/GenomicsCore-nvwulf/agilgomez/workshop/tonsils/appended_r' -c 0.nvwulf.config
// PreprocessedData:
// nextflow run 2.append_experiments.nf --preprocessed --inputs '/lustre/nvwulf/projects/GenomicsCore-nvwulf/agilgomez/workshop/tonsils/exp1/PreprocessedData/R1/C1,/lustre/nvwulf/projects/GenomicsCore-nvwulf/agilgomez/workshop/tonsils/exp2/PreprocessedData/R1/C1' --outdir '/lustre/nvwulf/projects/GenomicsCore-nvwulf/agilgomez/workshop/tonsils/appended_p' -c 0.nvwulf.config


// ============================================================================
// Parameters
// ============================================================================

params.inputs = null
params.outdir = null


// ============================================================================
if (!params.inputs) {
    error "Missing --inputs (comma-separated experiment directories)."
}

// Convert comma-separated input string into a Groovy list
// ============================================================================

def input_dirs = params.inputs
    .split(',')
    .collect { it.trim() }
    .findAll { it }


if (input_dirs.size() < 2) {
    error "At least two input experiment directories are required."
}

if (!params.outdir) {
    error "Missing --outdir"
}

if (params.rawdata && params.preprocessed) {
    error "Provide only one of --rawdata or --preprocessed."
}
if (!params.rawdata && !params.preprocessed) {
    error "Provide either --rawdata or --preprocessed."
}


// ============================================================================
// Validate input directories
// ============================================================================

input_dirs.each { dir ->

    def f = new File(dir)

    if (!f.exists() || !f.isDirectory()) {
        error "Input experiment directory does not exist:\n  ${dir}"
    }
}


// ============================================================================
// Validate output
//
// We deliberately do this before starting the workflow.
// This prevents accidentally mixing results from different runs.
// ============================================================================

def output_dir = new File(params.outdir)

if (output_dir.exists()) {
    log.warn """
Output directory already exists:

    ${params.outdir}

The workflow will continue and may overwrite existing files.
"""
}

// ============================================================================
// Find ROIs
//
// ROI0 is excluded.
//
// Example:
//   R1/A1/ROI1
//   R1/A1/ROI2
//   R1/A1/ROI10
// ============================================================================

def first_input = new File(input_dirs[0])

def roi_dirs = []


first_input.eachFileRecurse { f ->

    if (f.isDirectory() &&
        f.name ==~ /ROI[0-9]+/ &&
        f.name != 'ROI0') {

        def relative = first_input.toPath()
            .relativize(f.toPath())
            .toString()

        roi_dirs << relative
    }
}


roi_dirs = roi_dirs.unique().sort()


if (roi_dirs.isEmpty()) {
    error """
No usable ROI directories were found in:

  ${input_dirs[0]}

ROI0 is excluded by design.
"""
}


// ============================================================================
// Print summary
// ============================================================================

println ""
println "============================================================"
println "MACSima ${params.preprocessed ? 'PreprocessedData' : 'RawData'} append"
println "============================================================"
println ""

println "Input experiments:"

input_dirs.eachWithIndex { dir, i ->
    println "  ${i + 1}: ${dir}"
}

println ""
println "Output:"
println "  ${params.outdir}"

println ""
println "ROIs discovered (ROI0 excluded):"

roi_dirs.each {
    println "  ${it}"
}

println ""
println "Total ROI tasks: ${roi_dirs.size()}"
println "Parallelizing by ROI."
println "============================================================"
println ""



// ============================================================================
// ROI channel
// ============================================================================

Channel
    .fromList(roi_dirs)
    .set { roi_ch }



// ============================================================================
// APPEND_ROI
// ============================================================================

process APPEND_ROI_RAW {

    tag "${roi}"

    executor 'slurm'

    queue 'b40x4'

    cpus 2
    memory '64 GB'
    time '8h'


    // ------------------------------------------------------------------------
    // Publish the completed ROI to the final output directory.
    //
    // "link" creates a hard link rather than copying the files.
    //
    // Therefore:
    //
    //   work/.../R1/A1/ROI1/file.tif
    //              |
    //              +---- hard link ----> output/R1/A1/ROI1/file.tif
    //
    // Deleting the Nextflow work directory does NOT delete the published
    // file because the published filename is another hard link to the same
    // inode.
    // ------------------------------------------------------------------------

    publishDir "${params.outdir}",
        mode: 'link',
        overwrite: false


    input:

    val roi


    // ------------------------------------------------------------------------
    // The actual ROI directory is the process output.
    //
    // Because "roi" is something like:
    //
    //   R1/A1/ROI1
    //
    // publishDir will produce:
    //
    //   ${params.outdir}/R1/A1/ROI1
    // ------------------------------------------------------------------------

    output:

    path "${roi}"

script:
def bash_inputs = input_dirs
    .collect { "'${it.replace("'", "'\\''")}'" }
    .join(' ')

"""
set -euo pipefail

INPUT_DIRS=($bash_inputs)

ROI="${roi}"
DEST_ROI="\$ROI"

echo "=========================================="
echo "Processing ROI: \$ROI"
echo "Output: \$DEST_ROI"
echo "=========================================="

mkdir -p "\$DEST_ROI"

LAST_CYCLE=0
EXPERIMENT=0

for INPUT in "\${INPUT_DIRS[@]}"; do

    ((EXPERIMENT+=1))

    echo
    echo "------------------------------------------------------------"
    echo "Experiment \$EXPERIMENT"
    echo "------------------------------------------------------------"

    SOURCE_ROI="\$INPUT/\$ROI"

    if [[ ! -d "\$SOURCE_ROI" ]]; then
        echo "ERROR: ROI directory does not exist:"
        echo "  \$SOURCE_ROI"
        exit 1
    fi

    mapfile -t CYCLE_DIRS < <(
        find "\$SOURCE_ROI" \
            -mindepth 1 \
            -maxdepth 1 \
            -type d \
            -regextype posix-extended \
            -regex '.*/[0-9]+_Cycle[0-9]+' |
        sort -V
    )

    if [[ \${#CYCLE_DIRS[@]} -eq 0 ]]; then
        echo "ERROR: No cycle directories found in:"
        echo "  \$SOURCE_ROI"
        exit 1
    fi

    for CYCLE_DIR in "\${CYCLE_DIRS[@]}"; do

        CYCLE_BASENAME="\$(basename "\$CYCLE_DIR")"

        if [[ "\$CYCLE_BASENAME" =~ ^([0-9]+)_Cycle([0-9]+)\$ ]]; then
            ORIGINAL_CYCLE="\${BASH_REMATCH[2]}"
        else
            echo "ERROR: Cannot parse cycle directory:"
            echo "  \$CYCLE_DIR"
            exit 1
        fi

        if [[ \$EXPERIMENT -eq 1 ]]; then
            NEW_CYCLE="\$ORIGINAL_CYCLE"
        else
            ((NEW_CYCLE=LAST_CYCLE+1))
        fi

        printf -v NEW_CYCLE_DIR "%d_Cycle%d" "\$NEW_CYCLE" "\$NEW_CYCLE"

        DEST_CYCLE="\$DEST_ROI/\$NEW_CYCLE_DIR"

        mkdir -p "\$DEST_CYCLE"

        echo "  \$CYCLE_BASENAME -> \$NEW_CYCLE_DIR"

        while IFS= read -r -d '' FILE; do

            REL_FILE="\${FILE#"\$CYCLE_DIR"/}"
            REL_DIR="\$(dirname "\$REL_FILE")"

            DEST_DIR="\$DEST_CYCLE/\$REL_DIR"
            mkdir -p "\$DEST_DIR"

            BASENAME="\$(basename "\$FILE")"
            DEST_BASENAME="\$BASENAME"

            if [[ "\$BASENAME" =~ \\.tif(f)?\$ ]]; then

                if [[ "\$BASENAME" =~ ^CYC-[0-9]+(.*)\$ ]]; then

                    SUFFIX="\${BASH_REMATCH[1]}"

                    printf -v NEW_CYC_NAME "CYC-%03d" "\$NEW_CYCLE"

                    DEST_BASENAME="\${NEW_CYC_NAME}\${SUFFIX}"

                else
                    echo "ERROR: TIFF does not start with CYC-###:"
                    echo "  \$FILE"
                    exit 1
                fi
            fi

            DEST_FILE="\$DEST_DIR/\$DEST_BASENAME"

            ln "\$FILE" "\$DEST_FILE"

        done < <(find "\$CYCLE_DIR" -type f -print0)

        LAST_CYCLE="\$NEW_CYCLE"

    done
done

echo
echo "Finished ROI: \$ROI"
"""
}

process APPEND_ROI_PREPROC {

    tag "${roi}"

    executor 'slurm'
    queue 'b40x4'
    cpus 2
    memory '64 GB'
    time '8h'

    publishDir "${params.outdir}", mode: 'link', overwrite: false

    input:
    val roi

    output:
    path "${roi}"

    script:
    def bash_inputs = input_dirs
        .collect { "'${it.replace("'", "'\\''")}'" }
        .join(' ')

    """
    set -euo pipefail

    INPUT_DIRS=($bash_inputs)
    ROI="${roi}"
    DEST_ROI="\$ROI"
    mkdir -p "\$DEST_ROI"

    LAST_CYCLE=0
    EXPERIMENT=0

    for INPUT in "\${INPUT_DIRS[@]}"; do
        EXPERIMENT=\$((EXPERIMENT + 1))
        SOURCE_ROI="\$INPUT/\$ROI"
        if [[ ! -d "\$SOURCE_ROI" ]]; then
            echo "ERROR: ROI directory does not exist: \$SOURCE_ROI" >&2
            exit 1
        fi

        mapfile -t CYCLE_DIRS < <(
            find "\$SOURCE_ROI" -mindepth 1 -maxdepth 1 -type d \\
                -regextype posix-extended -regex '.*/[0-9]+_Cycle[0-9]+' |
                sort -V
        )
        if [[ \${#CYCLE_DIRS[@]} -eq 0 ]]; then
            echo "ERROR: No Cycle directories found in \$SOURCE_ROI" >&2
            exit 1
        fi

        for CYCLE_DIR in "\${CYCLE_DIRS[@]}"; do
            CYCLE_BASENAME="\$(basename "\$CYCLE_DIR")"
            ORIGINAL_CYCLE="\${CYCLE_BASENAME##*_Cycle}"
            if [[ \$EXPERIMENT -eq 1 ]]; then
                NEW_CYCLE="\$ORIGINAL_CYCLE"
            else
                NEW_CYCLE=\$((LAST_CYCLE + 1))
            fi

            printf -v NEW_CYCLE_DIR "%d_Cycle%d" "\$NEW_CYCLE" "\$NEW_CYCLE"
            DEST_CYCLE="\$DEST_ROI/\$NEW_CYCLE_DIR"
            mkdir -p "\$DEST_CYCLE"
            echo "\$CYCLE_BASENAME -> \$NEW_CYCLE_DIR"

            while IFS= read -r -d '' FILE; do
                REL_FILE="\${FILE#"\$CYCLE_DIR"/}"
                DEST_DIR="\$DEST_CYCLE/\$(dirname "\$REL_FILE")"
                mkdir -p "\$DEST_DIR"

                BASENAME="\$(basename "\$FILE")"
                DEST_BASENAME="\$BASENAME"
                if [[ "\$BASENAME" =~ \\.tif(f)?\$ ]]; then
                    if [[ "\$BASENAME" =~ ^C-[0-9]+(.*)\$ ]]; then
                        SUFFIX="\${BASH_REMATCH[1]}"
                        printf -v NEW_CYC_NAME "C-%03d" "\$NEW_CYCLE"
                        DEST_BASENAME="\${NEW_CYC_NAME}\${SUFFIX}"
                    else
                        echo "ERROR: TIFF does not start with C-###: \$FILE" >&2
                        exit 1
                    fi
                fi

                ln "\$FILE" "\$DEST_DIR/\$DEST_BASENAME"
            done < <(find "\$CYCLE_DIR" -type f -print0)

            LAST_CYCLE="\$NEW_CYCLE"
        done
    done
    """
}


// ============================================================================
// Workflow
// ============================================================================

workflow {
    if (!params.outdir) { error "Missing required parameter: --outdir" }
    if (params.rawdata && params.preprocessed) { error "Provide only one of --rawdata or --preprocessed" }
    if (!params.rawdata && !params.preprocessed) { error "Provide --rawdata or --preprocessed" }


    if (params.rawdata) {
        APPEND_ROI_RAW(roi_ch)
    } else if (params.preprocessed) {
        APPEND_ROI_PREPROC(roi_ch)
    }

}