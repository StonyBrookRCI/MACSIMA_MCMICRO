# MCMICRO for MACSima on HPC

This repository contains the scripts and configuration files required to process MACSima spatial proteomics data using the MCMICRO pipeline on high-performance computing (HPC) cluster.

This workflow was specifically optimized for Tissue Microarray (TMA) analysis of Pancreatic Ductal Adenocarcinoma (PDAC). A sample taken from the Stony Brook University Department of Pathology, the pipeline is tailored to quantify the spatial dynamics of the Epithelial-Mesenchymal Transition (EMT).

![Pancreatic_Cancer](PDAC.gif))

**Color legend:**

| Marker | Description | Hex Code | Visual Swatch |
| :--- | :--- | :--- | :---: |
| **DAPI** | Dark Blue | `#5500ff` | 🟦 |
| **GATA6** | Yellow | `#FFFF00` | 🟨 |
| **K17** | Light Blue | `#55ffff` | 💎 |
| **CD324** | Red | `#FF0000` | 🟥 |
| **Ki-67** | Green | `#00ff00` | 🟩 |
| **CD31** | Orange | `#ffaa00` | 🟧 |
| **SMA1** | Medium Blue | `#0055ff` | 🔷 |
| **S100A2** | Orange | `#ffaa00` | 🟧 |
| **PanCK** | White | `#FFFFFF` | ⬜ |

---

## 🔬 Overview

Processing MACSima data involves converting raw cyclic imaging data into a format MCMICRO can understand, performing image registration, and executing single-cell segmentation, quantification, and downstream analysis.

### Key Technical Notes

- **Input data:**
  The workshop staging workflow supports both instrument `RawData` and `PreprocessedData`. Raw data is processed with `macsima2mc`; preprocessed data is already stitched and registered and is converted into the MCMICRO-ready layout directly. For MCMICRO to work, it is necessary to use the RawData.

- **Exposure Handling:**  
  The instrument generates two different exposure levels for each cycle, we use the high exposure images in this workflow as recommended by Miltenyi. While MACS IQView uses these for HDR to combine both high and low exposure images. It is generally recommended to use the high-exposure images only, which are the input to the MCMICRO pipeline.

- **Segmentation:**  
  This specific implementation uses Cellpose for primary nuclei and cell segmentation. But other segmentation methods are available, and trained on different tissue types.

> [!NOTE]
> The legacy `labsyspharm/mcmicro` launcher is retained for workflows that depend on its additional modules. The new `4.mcmicro_nfcore.sh` launcher provides an opt-in path to the pinned `nf-core/mcmicro` 2.0.0 release, including background subtraction.

---

## 🛠 Prerequisites

The current workshop workflows and examples are under `workshop/`. Before running the analysis, ensure you have access to the NVwulf cluster and that the following files are available:
- `workshop/0.nvwulf.config`
  A required Nextflow configuration file that defines the SLURM settings, GPU resource allocations, and Singularity container paths specific to the NVwulf environment.

- `workshop/2.append_experiments.nf` (optional)
  Combines two or more experiments from the same sample. Select exactly one input type with `--rawdata` or `--preprocessed`; cycle numbers are continued across experiments. Provide comma-separated `--inputs` directories and an `--outdir`. For preprocessed data, point each input at the ROI-containing directory (for example, `PreprocessedData/R1/C1`).

- `workshop/3.staging.nf`
  Stages ROI directories in parallel. Use exactly one of `--rawdata` or `--preprocessed`, and provide the directory containing the ROI folders as the selected parameter value. It excludes control ROIs such as `ROI0`. Raw data is processed with `macsima2mc` and can use illumination correction; preprocessed images are already flat-field corrected, stitched, and registered.

- Staging manifests
  Staging writes `2.samples.tsv` for the existing MCMICRO Slurm-array workflow and `samplesheet.csv` for nf-core/mcmicro 2.0.0. The nf-core sheet has the `sample,image_directory` columns and points to each staged sample's `raw/` directory; use it with `--input_sample`. The files are published at the staging output root.

- `workshop/2.mcmicro_macsima2mc.sh`
  Adjust its Slurm array range to match the number of rows in `2.samples.tsv`.

- `2.params.yml`  
  Defines the MCMICRO workflow steps (e.g., starting at registration, stopping at downstream analysis), and command flags.

- `markers.csv`  
  Maps the imaging channels and cycles to specific antibody markers. Used for the example run with mcmicro_example.sh.

---

## 🚀 Execution Guide

### 0. Transferring MACSima Data to NVwulf

Transfer your MACSima Rawdata folder to NVwulf using **FileZilla (GUI)**, **rsync**, or **rclone**. Ideally, command-line transfers should be run from a workstation with the mounted R drive (VAST) using a WSL or Linux terminal.

---

## Option 1: FileZilla GUI (Recommended for Visual Transfers)

Because NVwulf requires Duo 2FA, FileZilla must be configured using the **Interactive** logon type with restricted connection limits to avoid repeated Duo prompts during transfer.

### 1. Download & Install
* Download the **FileZilla Client** (free version) from the official site: [https://filezilla-project.org](https://filezilla-project.org/).
* Run the installer using default settings.

### 2. Configure Connection
1. Open FileZilla and go to **File** > **Site Manager...** (or press `Ctrl+S`).
2. Click **New site** and name it `NVwulf`.
3. Under the **General** tab, set:
   * **Protocol:** `SFTP - SSH File Transfer Protocol`
   * **Host:** `login.nvwulf.stonybrook.edu`
   * **Port:** `22`
   * **Logon Type:** `Interactive`
   * **User:** `<username>`
4. Under the **Transfer Settings** tab:
   * Check **Limit number of simultaneous connections**.
   * Set **Maximum number of connections** to `1`. *(This ensures active session reuse so you are not spammed with Duo push notifications).*
5. Click **OK** or **Connect**.

### 3. Connect & Transfer
1. Click **File > Site Manager**.
2. Select your site and click connect
3. Enter your password when prompted.
4. When the Duo prompt appears, enter your option (e.g., `1` for Duo Push) and approve the notification on your mobile device.
5. Drag the folder from your mapped research drive (VAST) to the remote server (HPC-NVwulf)

## Option 2: Command line transfer using a UNIX terminal (WSL or MAC)

Run `rsync` from your local terminal (WSL or Mac) with the mapped R drive path after mounting it:

```bash
sudo mount -t drvfs '\\research-share.uhmc.sunysb.edu\Example_Path$' /mnt/folder_name

rsync -avP /path/to/local/folder_name <username>@login.nvwulf.stonybrook.edu:/lustre/nvwulf/projects/SmithGroup-nvwulf/<destination_folder>
```
### 0. Appending experiments (`workshop/2.append_experiments.nf`) [optional]

If you have multiple experiments on the same tissue, append them before staging. Choose either raw or preprocessed inputs, and do not mix the two types in one run.

```bash
module load nextflow
export NXF_VER=25.10.1

# RawData
nextflow run workshop/2.append_experiments.nf --rawdata \
  --inputs './Experiment1/RawData/R1/C1,./Experiment2/RawData/R1/C1' \
  --outdir './CombinedExperiment/RawData/R1/C1' \
  -c workshop/0.nvwulf.config -resume

# Or PreprocessedData
nextflow run workshop/2.append_experiments.nf --preprocessed \
  --inputs './Experiment1/PreprocessedData/R1/C1,./Experiment2/PreprocessedData/R1/C1' \
  --outdir './CombinedExperiment/PreprocessedData/R1/C1' \
  -c workshop/0.nvwulf.config -resume
```

The output preserves the ROI directory structure. Check the completed output before removing source data or Nextflow work files.

### 1. Data Staging (`workshop/3.staging.nf`)

Stage the ROI directories into a structure compatible with MCMICRO. Pass the directory that directly contains ROI folders (for example, `RawData/R1/C1` or `PreprocessedData/R1/C1`).

```bash
module load nextflow
export NXF_VER=25.10.1

# RawData
nextflow run workshop/3.staging.nf --rawdata RawData/R1/C1 \
  --outdir Exp_MCMICRO -c workshop/0.nvwulf.config -resume

# Or PreprocessedData (instrument-corrected)
nextflow run workshop/3.staging.nf --preprocessed PreprocessedData/R1/C1 \
  --outdir Exp_MCMICRO -c workshop/0.nvwulf.config -resume \
  --illumination_correction false
```

#### What it does

It discovers ROIs, stages them in parallel, and writes `2.samples.tsv` and `samplesheet.csv` in the output directory. Use `2.samples.tsv` with the legacy Slurm-array workflow. For nf-core/mcmicro 2.0.0, use `samplesheet.csv` with `--input_sample`, for example:

```bash
nextflow run nf-core/mcmicro -r 2.0.0 \
  --input_sample Exp_MCMICRO/samplesheet.csv \
  --outdir mcmicro_results \
  --marker_sheet Exp_MCMICRO/<sample-directory>/markers.csv
```

The staging workflow keeps each sample's `markers.csv` inside its sample directory; it does not create a shared top-level marker sheet.

---

### 2. Running the legacy Pipeline (`workshop/4.mcmicro_macsima2mc.sh`)

Once the data is staged, you can run the full MCMICRO pipeline. This script orchestrates the computational heavy lifting, including:

- **Registration:** Aligning the cyclic images using ASHLAR
- **Segmentation:** Using Cellpose (utilizing NVwulf GPUs)
- **Quantification:** Extracting intensity data for every cell

#### Example for 4 ROIs

```bash
sbatch sbatch --array=1-4 4.mcmicro_macsima2mc.sh  "$params"   "$samples"   0.nvwulf.config
```

### 3. Running nf-core/mcmicro 2.0.0 with background subtraction

The nf-core release uses different parameters from the legacy pipeline. After staging,
run the wrapper from `workshop/` with either the staged sample directory or its `raw/`
directory. For example, to run the ROI4 sample:

```bash
cd /lustre/nvwulf/projects/GenomicsCore-nvwulf/agilgomez/MACSIMA_MCMICRO/workshop

sbatch 5.mcmicro_nfcore.sh \
  --input tonsils_exp1r/4_ROI4/rack-01-well-C01-roi-004-exp-2
```

To run multiple staged ROIs concurrently, submit a Slurm array using the
`2.samples.tsv` manifest produced by `3.staging.nf`. Each array task runs one
sample. From `workshop/`:

```bash
samples=tonsils_exp1r/2.samples.tsv
sample_count=$(($(wc -l < "$samples") - 1))

sbatch --array=1-"$sample_count" 5.mcmicro_nfcore.sh \
  --samples "$samples"
```

By default, each ROI writes to its own `nfcore/` and `work_nfcore/` directories
beside the staged sample. With `--samples`, optional `--outdir DIR` and
`--work-dir DIR` values are treated as base directories; the wrapper creates a
subdirectory for each sample to keep array tasks separate. Each task also runs
Nextflow from its own sample directory, keeping the Nextflow session cache
separate and avoiding lock conflicts between array tasks.

The wrapper:

- writes an nf-core `samplesheet.csv` row for each B and S OME-TIFF, as required by
  `--input_cycle`;
- converts the staging `markers.csv` into the nf-core markersheet, preserving
  `exposure`, `background`, and `remove` for background subtraction. Repeated
  legacy marker names are given cycle suffixes because nf-core requires global
  marker-name uniqueness; and
- writes both generated CSV files under `sample/nfcore_input/`.

Background subtraction is enabled by default. The example above submits the full
nf-core/mcmicro workflow. Check its status with `squeue -u "$USER"` and read the
`slurm-<JOBID>.out` file for the job log.

To only generate the input files without running Nextflow, add `--prepare-only`:

```bash
sbatch 5.mcmicro_nfcore.sh \
  --input tonsils_exp1r/4_ROI4/rack-01-well-C01-roi-004-exp-2 \
  --prepare-only
```

The default Nextflow configuration is `0.nvwulf.config` in the submission directory,
so submit the job from `workshop/` as shown above, or provide its path with `--config`.
Use `--no-backsub` to disable background subtraction.

### A note on disk space

Delete the Nextflow work directories after an experiment completes successfully. These directories contain the intermediate files generated during the workflow and can substantially increase disk usage, consuming your project quota.

# Check total project space
```bash
du -sh /lustre/nvwulf/projects/group_name

# Delete work directories from a completed experiment
rm -rfv *ROI*/work
```
You should also transfer and archive data when you no longer need it on the cluster. Before graduating or leaving the project, make sure collaborators can access and manage the data by setting group permissions appropriately:

```bash
chmod g=u -R .
```

This gives group members the same permissions as the corresponding user permissions, making it easier for collaborators to archive or delete the data when necessary.

---

### 3. Napari + Extensions

Visualize the processed images, segmentation masks, and quantification results using the OOD NVwulf app napari. Inspect segmentation overlays against the original imaging data to evaluate whether the selected markers and segmentation models are performing accurately before relying on downstream cell-level quantification.

Launch an OOD job on NVwulf and load your backsub.ome.tif using napari-builtin. Load additional segmentation masks to inspect the segmentation accuracy.

### 4. Testing with Example Data (`mcmicro_example.sh`)

If you are new to the cluster or the pipeline, it is recommended to run the included `mcmicro_example.sh`.

This uses a small, validated dataset and the `markersheet.csv` to ensure your environment and the `nvwulf.config` are set up correctly.

---

## 💻 Stony Brook HPC Access & Open OnDemand

### Getting Started with NVwulf (GPU-based cluster)

Official getting started documentation for NVwulf:

- https://rci.stonybrook.edu/HPC/faqs/getting-started-nvwulf

This guide includes:

- SSH login instructions
- Open OnDemand access
- Slurm usage examples
- GPU partition information
- Interactive job examples
- Data transfer instructions using `rsync`

### Open OnDemand Portal

The NVwulf Open OnDemand (OOD) web portal can be accessed at:

- https://nvwulf-ood.nvwulf.stonybrook.edu/pun/sys/dashboard

OOD can be used for:

- Interactive Jupyter notebooks
- VS Code / Code Server sessions
- File browsing
- Terminal access
- Job monitoring
- Interactive desktop applications

---

## 📊 Visualization & Downstream Analysis

The output of this pipeline (OME-TIFFs and segmentation masks) can be combined and visualized using various Open OnDemand (OOD) applications or desktop tools:

- **Napari / QuPath:**  
  Interactive viewing of high-plex images and masks

- **Minerva:**  
  Web-based, multi-scale narrations of the data

- **Cylinter / CellProfiler:**  
  Quality control and further feature extraction

---

## 📖 References

- [MCMICRO Official Documentation](https://mcmicro.org/)
- [MACSima Pipeline GitHub](https://github.com/nf-core/mcmicro)
- [MACSima2mc Pipeline GitHub](https://github.com/SchapiroLabor/macsima2mc)
- [MCMICRO Nature Methods Paper](https://www.nature.com/articles/s41592-021-01308-y)
- [Getting Started on NVwulf](https://rci.stonybrook.edu/HPC/faqs/getting-started-nvwulf)
- [NVwulf Open OnDemand Dashboard](https://nvwulf-ood.nvwulf.stonybrook.edu/pun/sys/dashboard)
