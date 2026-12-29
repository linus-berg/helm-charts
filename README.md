# Helm charts

Helm charts for [Backpack](https://github.com/linus-berg/backpack) and the
offline mirrors and portal around it, published to
`https://linus-berg.github.io/helm-charts/` on every push to `main` that
bumps a chart version.

```bash
helm repo add backpack https://linus-berg.github.io/helm-charts/
helm repo update
```

| Chart | Description |
| :--- | :--- |
| [`backpack`](charts/backpack/README.md) | The Backpack API, GUI, gateway, collectors and processors. |
| [`bento`](charts/bento/README.md) | Bento, an offline container registry backed by S3 that answers as Docker Hub, ghcr.io, quay.io, ... Optionally Bento UI to browse it. |
| [`dashi`](charts/dashi/README.md) | Dashi, a developer portal for package mirrors, internal services and tools. |
| [`noodle`](charts/noodle/README.md) | Noodle, an offline npm registry backed by S3 that answers as registry.npmjs.org. |
| [`nugget`](charts/nugget/README.md) | Nugget, an offline NuGet server backed by S3 that answers as api.nuget.org. |

## Without internet access

The bento, dashi, noodle and nugget charts install in networks without
internet access: no chart dependencies, one image per chart, and schemas
that validate offline. [docs/offline.md](docs/offline.md) shows how to carry
the charts and their images in, make the images pullable (from Bento itself,
another registry or the nodes) and install, and
[`scripts/offline-bundle.sh`](scripts/offline-bundle.sh) collects a bundle
of charts and images on a machine with internet access:

```bash
scripts/offline-bundle.sh -o offline-bundle bento@0.1.0 dashi@0.1.0 noodle@0.1.0 nugget@0.1.0
```

## Development

Bump `version` in the chart's `Chart.yaml` with every change. Every push to
`main` lints the charts and then publishes every chart whose version is not
released yet. Pull requests are linted too, and fail when a changed chart's
version was not bumped.

Linting runs [chart-testing](https://github.com/helm/chart-testing) with
each `charts/<chart>/ci/*-values.yaml` file, validates the rendered
manifests (also of each `values.example.yaml`) with
[kubeconform](https://github.com/yannh/kubeconform), and renders every
packaged chart without network access. To run the same locally:

```bash
docker run --rm -v "$PWD":/repo -w /repo quay.io/helmpack/chart-testing:v3.15.0 \
  sh -c "git config --global --add safe.directory '*' && ct lint --config ct.yaml --all"
helm template ci charts/backpack -f charts/backpack/ci/full-values.yaml \
  | docker run --rm -i ghcr.io/yannh/kubeconform:v0.8.0 -strict -summary
helm package charts/noodle -d /tmp && unshare -rn helm template ci /tmp/noodle-0.1.0.tgz \
  -f charts/noodle/ci/minimal-values.yaml > /dev/null
```
