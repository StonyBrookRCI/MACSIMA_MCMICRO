nextflow.enable.dsl=2

params.executor = 'slurm'
params.queue = 'b40x4'
params.rawdata = null
params.preprocessed = null
params.roi_pattern = '^ROI[1-9][0-9]*$'
params.qc_metrics = true
// Default true. For --rawdata, true passes -ic (BaSiC flat-field correction; needs multiple FOVs, use false for a single FOV).
// For --preprocessed this has no effect: the instrument already flat-field corrected those images.
params.illumination_correction = true


// module load nextflow
// export NXF_VER=25.10.1
// export SINGULARITY_CACHEDIR=/lustre/nvwulf/scratch/$USER/singularity; export NXF_SINGULARITY_CACHEDIR=/lustre/nvwulf/scratch/$USER/singularity

// --rawdata runs STAGING_RAWDATA (macsima2mc); --preprocessed runs STAGING_PREPROCESSED. Provide exactly one.

// RawData run example:
// --illumination_correction false (with single FOV)
// nextflow run 3.staging.nf --rawdata tonsils/exp1/RawData/R1/C1  --outdir tonsils_exp1r  -c 0.nvwulf.config --with-report report.html --with-timeline timeline.html  -resume --illumination_correction false

// Preprocessed run example (images are already flat-field corrected by the instrument):
// --illumination_correction false (always)
// nextflow run 3.staging.nf --preprocessed tonsils/exp1/PreprocessedData/R1/C1  --outdir tonsils_exp1p  -c 0.nvwulf.config --with-report report.html --with-timeline timeline.html  -resume --illumination_correction false
// Preprocessed is already stitched and registered
// The output directory contains samplesheet.csv for nf-core/mcmicro's --input_sample.

process STAGING_RAWDATA {
    tag "${sample_id}"
    executor params.executor
    queue params.queue

    cpus 16
    memory '64 GB'
    time '4h'

    beforeScript 'source /lustre/nvwulf/software/miniconda3/etc/profile.d/conda.sh && conda activate macsima2mc && module load gnu-parallel/202260722'

    publishDir "${params.outdir}", mode: 'copy'

    input:
    tuple val(sample_id), path(sample_dir)

    output:
    path("${sample_id}"), emit: staged_output

    script:
    def ic_flag = params.illumination_correction.toString() == 'true' ? '-ic' : ''
    """
    mkdir -p "./${sample_id}"

    for cycle in "${sample_dir}"/*Cycle*; do
        if [ -d "\$cycle" ]; then
            macsima2mc -i "\$cycle" -o "./${sample_id}" ${ic_flag} -he -qc
        fi
    done
    """
}

process STAGING_PREPROCESSED {
    tag "${sample_id}"
    executor params.executor
    queue params.queue
    cpus '16'
    memory '64 GB'
    time '4h'

    container "https://github.com/agilgom/singularity_images/releases/download/V1.0/macsima2mc.sif"

    publishDir "${params.outdir}", mode: 'copy'

    input:
    tuple val(sample_id), path(sample_dir)

    output:
    path("${sample_id}"), emit: staged_output

    script:
    """
    python - "${sample_dir}" "./${sample_id}" "${params.qc_metrics}" <<'PY'
    from pathlib import Path
    import csv
    import re
    import sys

    import numpy as np
    import tifffile
    from skimage.measure import blur_effect

    input_dir = Path(sys.argv[1])
    output_dir = Path(sys.argv[2])
    qc_enabled = sys.argv[3].lower() == "true"

    preprocessed_pattern = re.compile(
        r"C-(?P<cycle>[0-9]+)_S-[0-9]+_(?P<source>[BS])_"
        r"(?P<filter>[^_]+)_R-(?P<rack>[0-9]+)_W-(?P<well>[^_]+)_"
        r"ROI-(?P<roi>[0-9]+)_A-(?P<marker>.*?)"
        r"(?:_C-[^_]+)?\\.tif\$"
    )
    def exposure_time(path, fallback=1.0):
        with tifffile.TiffFile(path) as tif:
            metadata = tif.ome_metadata or ""
        match = re.search(r'K="ExposureTime">([^<]+)<', metadata)
        return float(match.group(1)) if match else fallback

    def cycle_number(path):
        match = re.search(r"C-(\\d+)", path.name)
        return int(match.group(1)) if match else 10**9

    def calculate_qc(array):
        scale = max(1, int(max(array.shape) / 2048))
        image = array[::scale, ::scale].astype(np.float32)
        differences = []
        for axis in (0, 1):
            differences.append(image - np.roll(image, 1, axis=axis))
            differences.append(image - np.roll(image, -1, axis=axis))
        contrast = np.sqrt(sum(difference ** 2 for difference in differences))
        return {
            "intensity_median": float(np.median(image)),
            "intensity_iqr": float(np.percentile(image, 75) - np.percentile(image, 25)),
            "contrast_median": float(np.median(contrast)),
            "contrast_iqr": float(np.percentile(contrast, 75) - np.percentile(contrast, 25)),
            "blur": float(blur_effect(image, h_size=3)),
        }

    def parse_record(path):
        match = preprocessed_pattern.match(path.name)
        if not match:
            raise RuntimeError("Unrecognized preprocessed filename: {}".format(path.name))
        record = match.groupdict()
        record["path"] = path
        record["cycle"] = int(record["cycle"])
        record["tile"] = 0
        record["exposure"] = exposure_time(path)
        return record

    cycle_dirs = sorted(
        (path for path in input_dir.iterdir() if path.is_dir() and "Cycle" in path.name),
        key=cycle_number,
    )
    if not cycle_dirs:
        raise RuntimeError("No Cycle directories found in {}".format(input_dir))

    markers = []
    qc_rows = []
    sample_metadata = None

    for cycle_dir in cycle_dirs:
        records = [parse_record(path) for path in sorted(cycle_dir.glob("*.tif"))]
        if not records:
            raise RuntimeError("No TIFF files found in {}".format(cycle_dir))
        sample_metadata = records[0]

        if qc_enabled:
            for record in records:
                metrics = calculate_qc(tifffile.imread(record["path"]))
                qc_rows.append({
                    "cycle": record["cycle"],
                    "source": record["source"],
                    "marker": record["marker"],
                    "filter": record["filter"],
                    "tile": record["tile"],
                    **metrics,
                })

        for source in ("B", "S"):
            source_records = [record for record in records if record["source"] == source]
            if not source_records:
                raise RuntimeError("Missing {} images in {}".format(source, cycle_dir))

            marker_keys = sorted(
                {(record["marker"], record["filter"]) for record in source_records},
                key=lambda key: (key[0] != "DAPI", key[1], key[0])
            )
            records_by_key = {(record["marker"], record["filter"]): record for record in source_records}

            marker_names = [key[0] for key in marker_keys]
            filters = [key[1] for key in marker_keys]
            sample_dir = output_dir / "rack-{}-well-{}-roi-{:03d}-exp-1".format(
                sample_metadata["rack"], sample_metadata["well"], int(sample_metadata["roi"])
            )
            raw_dir = sample_dir / "raw"
            raw_dir.mkdir(parents=True, exist_ok=True)
            marker_text = "__".join(name.replace("_", "-") for name in marker_names)
            filter_text = "__".join(name.replace("_", "-") for name in filters)
            output_name = (
                "cycle-{cycle:03d}-src-{source}-rack-{rack}-well-{well}-roi-{roi}-exp-1-"
                "markers-{markers}-filters-{filters}.ome.tiff"
            ).format(
                cycle=sample_metadata["cycle"], source=source, rack=sample_metadata["rack"],
                well=sample_metadata["well"], roi=int(sample_metadata["roi"]),
                markers=marker_text, filters=filter_text
            )
            output_path = raw_dir / output_name

            arrays = [tifffile.imread(records_by_key[key]["path"]) for key in marker_keys]
            if len({array.shape for array in arrays}) != 1:
                raise RuntimeError("Mismatched image dimensions in {}".format(cycle_dir))
            mosaic = np.stack(arrays, axis=0)

            # Stitched mosaics are huge; write tiled, compressed, pyramidal OME-TIFF
            # so napari/ASHLAR/MCMICRO can read them lazily instead of freezing.
            levels = 1
            while min(mosaic.shape[1:]) // (2 ** levels) >= 512 and levels < 6:
                levels += 1
            write_opts = dict(tile=(512, 512), compression="zlib", photometric="minisblack")
            with tifffile.TiffWriter(output_path, ome=True, bigtiff=True) as writer:
                writer.write(
                    mosaic,
                    subifds=levels - 1,
                    metadata={"axes": "CYX", "Channel": {"Name": marker_names}},
                    **write_opts,
                )
                level_data = mosaic
                for _ in range(levels - 1):
                    level_data = level_data[:, ::2, ::2]
                    writer.write(level_data, subfiletype=1, **write_opts)

            for key in marker_keys:
                marker_name, filter_name = key
                record = records_by_key[key]
                cycle = sample_metadata["cycle"]
                if source == "B":
                    output_marker = "bg_{:03d}_{}-{}".format(cycle, marker_name, filter_name)
                    background = ""
                    remove = "TRUE"
                else:
                    output_marker = marker_name
                    background = "" if marker_name == "DAPI" else "bg_{:03d}_{}-{}".format(
                        cycle, marker_name, filter_name
                    )
                    remove = ""
                markers.append([
                    cycle, output_marker, filter_name, background, record["exposure"], remove
                ])

    markers.sort(key=lambda row: (int(row[0]), 0 if row[1].startswith("bg_") else 1, row[1]))
    marker_path = output_dir / "rack-{}-well-{}-roi-{:03d}-exp-1".format(
        sample_metadata["rack"], sample_metadata["well"], int(sample_metadata["roi"])
    ) / "markers.csv"
    marker_path.parent.mkdir(parents=True, exist_ok=True)
    with marker_path.open("w", newline="") as handle:
        writer = csv.writer(handle)
        writer.writerow(["channel_number", "cycle_number", "marker_name", "Filter", "background", "exposure", "remove"])
        for channel, row in enumerate(markers, start=1):
            writer.writerow([channel] + row)

    if qc_enabled:
        qc_path = marker_path.parent / "cycle_info"
        qc_path.mkdir(parents=True, exist_ok=True)
        qc_fields = [
            "cycle", "source", "marker", "filter", "tile",
            "intensity_median", "intensity_iqr", "contrast_median", "contrast_iqr", "blur",
        ]
        with (qc_path / "all_cycles.csv").open("w", newline="") as handle:
            writer = csv.DictWriter(handle, fieldnames=qc_fields)
            writer.writeheader()
            writer.writerows(qc_rows)

    print("Created {} cycles and {} marker rows".format(len(cycle_dirs), len(markers)), flush=True)
    PY
    """
}


process MAKE_SAMPLES_TSV {
    tag 'samples manifest'
    executor params.executor
    queue params.queue
    cpus 1
    memory '1 GB'
    time '30m'

    publishDir "${params.outdir}", mode: 'copy'

    input:
    path staged_samples
    val output_root

    output:
    path '2.samples.tsv', emit: samples_tsv
    path 'samplesheet.csv', emit: samplesheet

    script:
    """
    set -euo pipefail

    printf 'ArrayTaskID\\tSample\\n' > 2.samples.tsv
    printf 'sample,image_directory\\n' > samplesheet.csv
    mapfile -t sample_paths < <(
        find -L . -mindepth 2 -maxdepth 2 -type d -name 'rack-*' -print | sort -V
    )

    if [ "\${#sample_paths[@]}" -eq 0 ]; then
        echo 'No staged rack-* sample directories found' >&2
        exit 1
    fi

    task_id=1
    for sample_path in "\${sample_paths[@]}"; do
        sample_path="\${sample_path#./}"
        sample_name="\${sample_path%%/*}"
        rack_path="\${sample_path#*/}"
        printf '%s\\t%s/%s/%s\\n' "\$task_id" "${output_root}" "\$sample_name" "\$rack_path" >> 2.samples.tsv

        sample_id="\${sample_name#*_}"
        image_directory="${output_root}/\${sample_name}/\${rack_path}/raw"
        printf '%s,%s\\n' "\$sample_id" "\$image_directory" >> samplesheet.csv

        task_id=\$((task_id + 1))
    done

    cat 2.samples.tsv
    cat samplesheet.csv
    """
}

workflow {
    if (!params.outdir) { error "Missing required parameter: --outdir" }
    if (params.rawdata && params.preprocessed) { error "Provide only one of --rawdata or --preprocessed" }
    if (!params.rawdata && !params.preprocessed) { error "Provide --rawdata or --preprocessed" }

    input_root = params.rawdata ?: params.preprocessed

    Channel
        .fromPath("${input_root}/ROI*", type: 'dir')
        .filter { dir -> !dir.name.matches(/^ROI0+$/) }
        .filter { dir -> dir.name.matches(params.roi_pattern) }
        .map { dir ->
            def task_id = (dir.name =~ /\d+/)[0]
            tuple("${task_id}_${dir.name}", dir)
        }
        .set { ch_samples }

    // --rawdata uses the original macsima2mc tool; --preprocessed uses the custom stacking
    if (params.rawdata) {
        ch_staged = STAGING_RAWDATA(ch_samples).staged_output
    } else {
        ch_staged = STAGING_PREPROCESSED(ch_samples).staged_output
    }

    output_root = file(params.outdir).toAbsolutePath().toString()
    MAKE_SAMPLES_TSV(ch_staged.collect(), output_root)
}
