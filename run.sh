#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="${SCRIPT_DIR}/config.yaml"

parse_yaml() {
    local key="$1"
    grep "^${key}:" "$CONFIG_FILE" | sed 's/^[^:]*: *//' | tr -d '"' | tr -d "'"
}

parse_yaml_nested() {
    local parent="$1" key="$2"
    awk "/^${parent}:/{found=1} found && /^  ${key}:/{print \$2; exit}" "$CONFIG_FILE" | tr -d '"' | tr -d "'"
}

VAULT_PATH=$(parse_yaml "obsidian_vault")
INPUT_DIR="${SCRIPT_DIR}/$(parse_yaml "input_dir")"
OUTPUT_SUBDIR=$(parse_yaml "output_subdir")
OCRD_IMAGE=$(parse_yaml "ocrd_image")
MARKER_IMAGE=$(parse_yaml "marker_image")

BINARIZE=$(parse_yaml_nested "preprocessing" "binarize")
DESKEW=$(parse_yaml_nested "preprocessing" "deskew")
DENOISE=$(parse_yaml_nested "preprocessing" "denoise")
CROP=$(parse_yaml_nested "preprocessing" "crop")

MARKER_MODE=$(parse_yaml_nested "marker" "mode")
FORCE_OCR=$(parse_yaml_nested "marker" "force_ocr")
PAGINATE=$(parse_yaml_nested "marker" "paginate_output")

VAULT_OUTPUT="${VAULT_PATH}/${OUTPUT_SUBDIR}"
TMP_DIR="${SCRIPT_DIR}/tmp"

echo "============================================"
echo " OCR Pipeline for Obsidian Vault"
echo "============================================"
echo " Vault:       ${VAULT_PATH}"
echo " Input:       ${INPUT_DIR}"
echo " Output:      ${VAULT_OUTPUT}"
echo " Preprocess:  binarize=${BINARIZE} deskew=${DESKEW} denoise=${DENOISE} crop=${CROP}"
echo " Marker:      mode=${MARKER_MODE} force_ocr=${FORCE_OCR}"
echo "============================================"

if [ ! -d "${INPUT_DIR}" ] || [ -z "$(ls -A "${INPUT_DIR}" 2>/dev/null)" ]; then
    echo "ERROR: No files found in ${INPUT_DIR}"
    echo "Place PDFs or images in ${INPUT_DIR} and re-run."
    exit 1
fi

mkdir -p "${VAULT_OUTPUT}" "${TMP_DIR}"

run_ocrd() {
    docker run --rm \
        --memory=4g --memory-swap=6g \
        --user "$(id -u):$(id -g)" \
        -v "$1:/data" \
        -w /data \
        -e BINARIZE="${BINARIZE}" \
        -e DESKEW="${DESKEW}" \
        -e DENOISE="${DENOISE}" \
        -e CROP="${CROP}" \
        "${OCRD_IMAGE}" \
        bash -c "$2"
}

run_marker() {
    docker run --rm \
        --memory=4g --memory-swap=6g \
        -v "$1:/data/input:ro" \
        -v "$2:/data/output" \
        "${MARKER_IMAGE}" \
        "${@:3}"
    docker run --rm -v "$2:/output" alpine chown -R "$(id -u):$(id -g)" /output 2>/dev/null || true
}

process_document() {
    local doc_name="$1"
    local doc_images_dir="$2"
    local doc_output_dir="$3"

    echo ""
    echo "--- Processing: ${doc_name} ---"

    local preprocessed_dir="${TMP_DIR}/preprocessed_${doc_name}"
    local page_count
    page_count=$(find "${doc_images_dir}" -type f | wc -l)

    if [ -d "${preprocessed_dir}" ] && [ "$(find "${preprocessed_dir}" -name '*.png' | wc -l)" -ge "${page_count}" ]; then
        echo "  [1/2] OCR-D preprocessing SKIPPED (found ${page_count} preprocessed pages)"
    else
    rm -rf "${preprocessed_dir}"
    mkdir -p "${preprocessed_dir}"

    echo "  [1/2] OCR-D preprocessing (${page_count} pages, one at a time)..."

    local page_num=0
    for img in "${doc_images_dir}"/*; do
        [ -f "$img" ] || continue
        page_num=$((page_num + 1))
        local img_basename=$(basename "$img")
        echo "    Page ${page_num}/${page_count}: ${img_basename}"

        local workspace="${TMP_DIR}/workspace_page"
        rm -rf "${workspace}"
        mkdir -p "${workspace}/OCR-D-IMG"
        cp "$img" "${workspace}/OCR-D-IMG/"

        run_ocrd "${workspace}" '
set -euo pipefail
ocrd workspace --directory . init
for img in OCR-D-IMG/*; do
    [ -f "$img" ] || continue
    id="PHYS_$(basename "$img" | sed "s/[^a-zA-Z0-9]/_/g")"
    ocrd workspace add -G OCR-D-IMG -i "$id" -g "$id" -m image/png "$img"
done

INPUT_GRP="OCR-D-IMG"

if [ "$BINARIZE" = "true" ]; then
    ocrd-cis-ocropy-binarize -I "$INPUT_GRP" -O OCR-D-BIN -P method otsu
    INPUT_GRP="OCR-D-BIN"
fi

if [ "$DESKEW" = "true" ]; then
    ocrd-cis-ocropy-deskew -I "$INPUT_GRP" -O OCR-D-DESKEW
    INPUT_GRP="OCR-D-DESKEW"
fi

if [ "$DENOISE" = "true" ]; then
    ocrd-cis-ocropy-denoise -I "$INPUT_GRP" -O OCR-D-DENOISE -P level-of-operation page
    INPUT_GRP="OCR-D-DENOISE"
fi

if [ "$CROP" = "true" ]; then
    ocrd-cis-ocropy-crop -I "$INPUT_GRP" -O OCR-D-CROP
    INPUT_GRP="OCR-D-CROP"
fi

mkdir -p preprocessed
ocrd workspace find -G "$INPUT_GRP" -k local_filename | while IFS= read -r line; do
    src=$(echo "$line" | awk "{print \$NF}")
    [ -f "$src" ] && cp "$src" preprocessed/
done
'
        for result in "${workspace}/preprocessed"/*.png; do
            [ -f "$result" ] || continue
            cp "$result" "${preprocessed_dir}/${img_basename}"
        done

        rm -rf "${workspace}"
        sync
    done
    fi

    if [ ! -d "${preprocessed_dir}" ] || [ -z "$(ls -A "${preprocessed_dir}" 2>/dev/null)" ]; then
        echo "  WARNING: OCR-D produced no output, using original images."
        preprocessed_dir="${doc_images_dir}"
    fi

    echo "  [2/2] Marker conversion..."
    mkdir -p "${doc_output_dir}"

    local marker_args=(
        --output_dir /data/output
        --mode "${MARKER_MODE}"
    )
    [ "${FORCE_OCR}" = "true" ] && marker_args+=(--force_ocr)
    [ "${PAGINATE}" = "true" ] && marker_args+=(--paginate_output)

    for img in "${preprocessed_dir}"/*; do
        [ -f "$img" ] || continue
        echo "    Converting: $(basename "$img")"
        run_marker "${preprocessed_dir}" "${doc_output_dir}" \
            "/data/input/$(basename "$img")" "${marker_args[@]}"
    done

    echo "  Cleaning up preprocessed images..."
    rm -rf "${preprocessed_dir}"
    sync
}

echo ""
echo "==> Step 1: Preparing documents..."

DOCS_DIR="${TMP_DIR}/docs"
rm -rf "${DOCS_DIR}"
mkdir -p "${DOCS_DIR}"

for file in "${INPUT_DIR}"/*; do
    [ -f "$file" ] || continue
    ext="${file##*.}"
    case "${ext,,}" in
        pdf)
            doc_name=$(basename "$file" .pdf)
            doc_pages="${DOCS_DIR}/${doc_name}"
            mkdir -p "${doc_pages}"
            echo "    Extracting pages: ${doc_name}.pdf"
            pdftoppm -png -r 200 "$file" "${doc_pages}/page"
            for f in "${doc_pages}"/page-*.png; do
                [ -f "$f" ] || continue
                num=$(basename "$f" .png | grep -oP '\d+$')
                padded=$(printf "%04d" "$((10#$num))")
                mv "$f" "${doc_pages}/page_${padded}.png"
            done
            ;;
        png|jpg|jpeg|tiff|tif|bmp)
            doc_name=$(basename "$file" | sed "s/\.[^.]*$//")
            doc_pages="${DOCS_DIR}/${doc_name}"
            mkdir -p "${doc_pages}"
            cp "$file" "${doc_pages}/"
            ;;
        *)
            echo "    Skipping: $(basename "$file")"
            ;;
    esac
done

echo ""
echo "==> Step 2: Processing documents..."

MARKER_OUTPUT="${TMP_DIR}/marker_output"
rm -rf "${MARKER_OUTPUT}"
mkdir -p "${MARKER_OUTPUT}"

for doc_dir in "${DOCS_DIR}"/*/; do
    [ -d "$doc_dir" ] || continue
    doc_name=$(basename "$doc_dir")
    doc_output="${MARKER_OUTPUT}/${doc_name}"
    process_document "${doc_name}" "${doc_dir}" "${doc_output}"
    echo "  Cleaning up extracted pages for ${doc_name}..."
    rm -rf "${doc_dir}"
    sync
done

echo ""
echo "==> Step 3: Copying results to Obsidian vault..."

found_output=false
for doc_dir in "${MARKER_OUTPUT}"/*/; do
    [ -d "$doc_dir" ] || continue
    doc_name=$(basename "$doc_dir")
    vault_doc_dir="${VAULT_OUTPUT}/${doc_name}"
    mkdir -p "${vault_doc_dir}"

    find "$doc_dir" -name "*.md" -exec cp {} "${vault_doc_dir}/" \;
    find "$doc_dir" \( -name "*.png" -o -name "*.jpg" -o -name "*.jpeg" \) -print0 | while IFS= read -r -d '' img; do
        mkdir -p "${vault_doc_dir}/images"
        cp "$img" "${vault_doc_dir}/images/"
    done
    found_output=true
    echo "    ${doc_name} -> ${vault_doc_dir}"
done

if [ "$found_output" = false ]; then
    echo "ERROR: No output was produced."
    exit 1
fi

echo ""
echo "============================================"
echo " Pipeline complete!"
echo " Results in: ${VAULT_OUTPUT}"
echo "============================================"
