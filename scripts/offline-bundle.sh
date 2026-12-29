#!/usr/bin/env bash
# Collects Helm charts and every container image they deploy into one
# directory, to carry into a network without internet access. See
# docs/offline.md.
set -euo pipefail

REPO=https://linus-berg.github.io/helm-charts/

usage() {
  cat <<'EOF'
Usage: scripts/offline-bundle.sh [options] CHART[@VERSION]...

Downloads each chart, and every image it deploys with all its platforms and
digests, into a bundle directory to carry into an offline network:

  charts/<chart>-<version>.tgz    the charts, for helm install
  images/<image>.tar              one OCI archive per image, named inside
                                  with its full reference
  images.txt                      the image references, one per line
  values/<chart>.yaml             the values files given with --values
  SHA256SUMS                      checksums of all of it

Options:
  -o, --output DIR          bundle directory (default: offline-bundle)
  -f, --values CHART=FILE   values to render CHART with when looking for its
                            images, e.g. bento=bento.yaml. Use the values you
                            will install with: they decide which images are
                            needed (bento's ui.enabled adds the UI image,
                            backpack's collectors and processors add theirs).
                            backpack can't be rendered without them.
      --repo URL            chart repository (default: the published one,
                            https://linus-berg.github.io/helm-charts/)
      --from-source DIR     package the charts from DIR/charts/<chart> (a
                            checkout of this repository) instead of
                            downloading them
  -h, --help

Needs helm and skopeo. Run it again to resume: archives already in the
bundle are kept.

Example:
  scripts/offline-bundle.sh -f bento=bento.yaml bento dashi noodle@0.1.0 nugget
EOF
}

die() {
  echo "offline-bundle: $*" >&2
  exit 1
}

output=offline-bundle
source_dir=""
declare -A values=()
charts=()
while (($#)); do
  case "$1" in
    -o | --output) output=${2:?--output needs a directory}; shift 2 ;;
    -f | --values)
      [[ ${2:-} == *=* ]] || die "--values needs CHART=FILE"
      values[${2%%=*}]=${2#*=}
      [[ -f ${2#*=} ]] || die "values file not found: ${2#*=}"
      shift 2
      ;;
    --repo) REPO=${2:?--repo needs a URL}; shift 2 ;;
    --from-source) source_dir=${2:?--from-source needs a directory}; shift 2 ;;
    -h | --help) usage; exit 0 ;;
    -*) die "unknown option $1 (see --help)" ;;
    *) charts+=("$1"); shift ;;
  esac
done
((${#charts[@]})) || { usage >&2; exit 2; }
for tool in helm skopeo sha256sum; do
  command -v "$tool" >/dev/null || die "$tool is needed"
done

mkdir -p "$output/charts" "$output/images" "$output/values"
images=()
for spec in "${charts[@]}"; do
  chart=${spec%%@*}
  version=""
  [[ $spec == *@* ]] && version=${spec#*@}

  # 1. The chart.
  if [[ -n $source_dir ]]; then
    [[ -d $source_dir/charts/$chart ]] || die "no chart $chart in $source_dir/charts"
    package=$(helm package "$source_dir/charts/$chart" -d "$output/charts" |
      sed -n 's/^Successfully packaged chart and saved it to: //p')
    [[ -z $version || $package == *"/$chart-$version.tgz" ]] ||
      die "$source_dir/charts/$chart is not version $version"
  else
    if [[ -z $version ]]; then
      version=$(helm show chart "$chart" --repo "$REPO" | sed -n 's/^version: *//p')
      [[ -n $version ]] || die "no chart $chart in $REPO"
    fi
    helm pull "$chart" --repo "$REPO" --version "$version" -d "$output/charts"
    package="$output/charts/$chart-$version.tgz"
  fi
  echo "chart: $(basename "$package")"

  # 2. The images it deploys with these values, hook and test pods included.
  args=()
  if [[ -n ${values[$chart]:-} ]]; then
    cp "${values[$chart]}" "$output/values/$chart.yaml"
    args=(-f "${values[$chart]}")
  fi
  manifests=$(helm template bundle "$package" "${args[@]}") ||
    die "$chart doesn't render; give the values you will install it with: -f $chart=FILE"
  while read -r image; do
    [[ -n $image ]] && images+=("$image")
  done < <(sed -n 's/^[[:space:]]*image:[[:space:]]*//p' <<<"$manifests" | tr -d "\"'" | sort -u)
done

# 3. One archive per image. The archive names the image with its full
# reference (org.opencontainers.image.ref.name), which Bento, skopeo and
# containerd read. A digest pins what is copied; the name keeps the tag.
mapfile -t images < <(printf '%s\n' "${images[@]}" | sort -u)
printf '%s\n' "${images[@]}" >"$output/images.txt"
for image in "${images[@]}"; do
  # skopeo copies by tag or by digest, not both: a digest wins, and the
  # archive keeps the reference without it. A colon after the last slash
  # starts the tag; one before it is a registry port.
  source=$image
  name=${image%@*}
  if [[ $image == *@* ]]; then
    repository=$name
    [[ ${name##*/} == *:* ]] && repository=${name%:*}
    source="$repository@${image#*@}"
  fi
  file="$output/images/$(tr '/:@' '_' <<<"$name").tar"
  if [[ -f $file ]]; then
    echo "image: $image (already in the bundle)"
    continue
  fi
  echo "image: $image"
  rm -f "$file.partial"
  skopeo copy --all --preserve-digests --retry-times 3 \
    "docker://$source" "oci-archive:$file.partial:$name"
  mv "$file.partial" "$file"
done

# 4. Checksums, to check the copy on the other side.
(cd "$output" && find charts images values images.txt -type f ! -name '*.partial' -print0 |
  sort -z | xargs -0 sha256sum >SHA256SUMS)

echo
echo "Bundle in $output: ${#charts[@]} chart(s), ${#images[@]} image(s)."
echo "Check it after copying with: (cd $output && sha256sum -c SHA256SUMS)"
