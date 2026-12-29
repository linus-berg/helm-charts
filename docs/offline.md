# Installing the charts without internet access

The [bento](../charts/bento/README.md), [dashi](../charts/dashi/README.md),
[noodle](../charts/noodle/README.md) and [nugget](../charts/nugget/README.md)
charts are made for networks without internet access, and so are the
services they deploy. Nothing in them reaches out at install time or at run
time:

- **No chart dependencies.** Each chart is a single package; `helm install`
  doesn't download anything.
- **One image per chart**: the service's own (bento with `ui.enabled` adds
  the UI's). There are no init containers, sidecars or hook jobs with images
  of their own, and the `helm test` pods run the chart's own image.
- **Self-contained schemas.** `values.schema.json` has no remote references,
  so Helm validates the values without network access.
- **Every image can be moved** to an internal registry with one value,
  `global.imageRegistry`, and pinned by digest.

So two things have to be carried in: the chart packages, and the images.
This guide follows them from a machine with internet access to a running
release:

1. [Make a bundle](#1-make-a-bundle) of charts and images on a machine with
   internet access.
2. [Carry it in](#2-carry-it-in) and check it.
3. [Make the images pullable](#3-make-the-images-pullable): from Bento,
   from another registry, or straight from the nodes.
4. [Install the charts](#4-install-the-charts) from their packages.
5. [Point the public names at the mirrors](#5-point-the-public-names-at-the-mirrors),
   so clients use them with their stock configuration.

[Upgrading](#upgrading) repeats the same steps;
[Troubleshooting](#troubleshooting) lists the usual problems.

## What each chart needs

| Chart | Images | Platforms | Inside the network it needs |
| :--- | :--- | :--- | :--- |
| `bento` | `ghcr.io/linus-berg/bento/api:<appVersion>`; with `ui.enabled` also `ghcr.io/linus-berg/bento-ui:<ui.image.tag>` | `linux/amd64` | an S3 compatible store |
| `dashi` | `ghcr.io/linus-berg/dashi/api:<appVersion>` | `linux/amd64`, `linux/arm64` | nothing |
| `noodle` | `ghcr.io/linus-berg/noodle/api:<appVersion>` | `linux/amd64`, `linux/arm64` | an S3 compatible store |
| `nugget` | `ghcr.io/linus-berg/nugget/api:<appVersion>` | `linux/amd64`, `linux/arm64` | an S3 compatible store |

`helm show chart <chart>` prints the `appVersion`; `helm template` with your
values prints the exact references (see below). The images are OCI image
indexes, so they copy with every platform and the same digests.

What these charts don't cover is everything around them: your cluster's own
images (pause, CoreDNS, the CNI, the ingress controller), the S3 store, and
a CA to issue certificates from.

## 1. Make a bundle

On a machine with internet access, [`scripts/offline-bundle.sh`](../scripts/offline-bundle.sh)
(needs `helm` and `skopeo`) downloads the charts and every image they deploy
into one directory:

```bash
git clone https://github.com/linus-berg/helm-charts && cd helm-charts
scripts/offline-bundle.sh -o offline-bundle \
  -f bento=my-bento-values.yaml \
  bento@0.1.0 dashi@0.1.0 noodle@0.1.0 nugget@0.1.0
```

```
offline-bundle/
  charts/bento-0.1.0.tgz ...                     the chart packages, for helm install
  images/ghcr.io_linus-berg_bento_api_0.0.1.tar  one OCI archive per image, all platforms
  images.txt                                     the image references, one per line
  values/bento.yaml                              the values files you gave
  SHA256SUMS                                     checksums of all of it
```

- **Give it the values you will install with** (`-f <chart>=<file>`): they
  decide which images are needed. For bento, `ui.enabled: true` adds the UI's
  image; an `image.digest` makes it copy exactly that digest.
- **Pin versions** (`chart@version`): without one it takes the latest, and
  the offline side has no way to check what "latest" was.
- The archives keep every platform and the registry's digests, and name the
  image inside with its full reference (`ghcr.io/linus-berg/bento/api:0.0.1`).
  Bento, `skopeo`, `podman load` and containerd read that name.
- Run it again to resume or to add charts: archives already in the bundle
  are kept.
- `--from-source .` packages the charts from your checkout instead of
  downloading them, for charts that aren't published yet.

The same works for the [backpack](../charts/backpack/README.md) chart with
its values (`-f backpack=my-values.yaml`), which list the collectors and
processors whose images are needed.

### By hand

The script does nothing you can't do yourself:

```bash
helm pull bento --repo https://linus-berg.github.io/helm-charts/ --version 0.1.0

# The images the chart deploys with your values (test pods included):
helm template bento bento-0.1.0.tgz -f my-bento-values.yaml | grep 'image:' | sort -u

# One OCI archive per image, every platform, digests preserved, named with
# the full reference:
skopeo copy --all --preserve-digests \
  docker://ghcr.io/linus-berg/bento/api:0.0.1 \
  oci-archive:bento-api.tar:ghcr.io/linus-berg/bento/api:0.0.1
```

Without skopeo, Bento's
[`scripts/mirror-images.sh`](https://github.com/linus-berg/bento#mirror-imagessh)
fetches images with bash and curl: `--download-only` on the connected side
fills its cache, `--upload-only` inside uploads it to Bento.

### Pinning by digest

Tags can move; digests can't. To install exactly what you bundled, look the
digests up while you are still online and put them in the values:

```bash
skopeo inspect --format '{{.Digest}}' docker://ghcr.io/linus-berg/noodle/api:0.0.2
```

```yaml
image:
  digest: sha256:...     # the image is then <repository>:<tag>@<digest>
```

## 2. Carry it in

The bundle is plain files. Copy it in however your network allows, then
check it on the other side:

```bash
cd offline-bundle && sha256sum -c SHA256SUMS
```

## 3. Make the images pullable

Kubernetes nodes pull images with their own container runtime (containerd
or CRI-O), using the node's DNS and trust store, not the cluster's. There
are three ways to give them the bundled images. Pick one; they mix too.

| | Images come from | Chart values |
| :--- | :--- | :--- |
| [A. Bento](#a-from-bento) | Bento, deployed with the bento chart | none, when `ghcr.io` resolves to Bento; or `global.imageRegistry: bento.corp.example/ghcr.io` |
| [B. Another registry](#b-from-another-registry) | Harbor, Nexus, Zot, distribution, ... | `global.imageRegistry: registry.corp.example` (and pull secrets) |
| [C. The nodes](#c-from-the-nodes) | each node's image store | none |

### A. From Bento

Bento is itself an offline registry that answers as `ghcr.io`, where every
image of these charts comes from. Once it runs, it can serve the images of
every other chart, and its own. It just can't serve its own image before it
runs, so it is installed first, from images placed on the nodes:

1. **Put Bento's image (and the UI's) on the nodes** that will run it, as in
   [C](#c-from-the-nodes), or in any registry you already have, as in
   [B](#b-from-another-registry).
2. **Install Bento** from its package, see [step 4](#4-install-the-charts)
   and the [example values](../charts/bento/values.example.yaml). With
   images on the nodes, pin Bento to them:

   ```yaml
   nodeSelector:
     kubernetes.io/hostname: node-1   # the nodes that have Bento's image
   ```

3. **Upload every archive** of the bundle, to Bento's own name (not one of
   the registry names) and with an API key:

   ```bash
   for archive in offline-bundle/images/*.tar; do
     curl --fail-with-body -X PUT -H "Authorization: Bearer $BENTO_API_KEY" \
       --data-binary @"$archive" https://bento.corp.example/bento/v1/archives
   done
   ```

   Each answer lists the images it brought (`"tag_status":"set"`). Uploads
   are idempotent: running the loop again is safe.

4. **Let the nodes pull from Bento**, in one of two ways:

   - **The public names.** Resolve `ghcr.io` (and the other registry names,
     see [step 5](#5-point-the-public-names-at-the-mirrors)) to Bento in the
     DNS the nodes use, and trust Bento's CA in their container runtime (see
     [Bento's table](https://github.com/linus-berg/bento#pointing-the-registry-names-at-bento):
     for containerd the OS trust store and a restart, or
     `/etc/containerd/certs.d/ghcr.io/hosts.toml`). The charts then need no
     image settings at all: `ghcr.io/linus-berg/...` simply comes from Bento.
   - **Bento's own name**, without touching the public names. Bento maps
     requests to its own name to a registry by the first part of the path,
     so `bento.corp.example/ghcr.io/linus-berg/noodle/api:0.0.2` is
     `ghcr.io/linus-berg/noodle/api:0.0.2`. Set that prefix in each chart:

     ```yaml
     global:
       imageRegistry: bento.corp.example/ghcr.io
     ```

     and trust Bento's CA for that name in the container runtime, e.g.
     `/etc/containerd/certs.d/bento.corp.example/hosts.toml`:

     ```toml
     server = "https://bento.corp.example"

     [host."https://bento.corp.example"]
       capabilities = ["pull", "resolve"]
       ca = "/etc/containerd/certs.d/bento.corp.example/corp-root-ca.crt"
     ```

     containerd reads these files when its registry `config_path` includes
     `/etc/containerd/certs.d`; k3s and RKE2 write them from
     `registries.yaml`.

5. **Keep Bento's own image on its nodes.** A Bento pod scheduled to a node
   without its image, while Bento is down, can't pull it from Bento. Keep
   the image imported on the nodes Bento runs on (and `nodeSelector` on
   them), or in a second registry, and pin it by digest so the copy there is
   what runs. With `imagePullPolicy: IfNotPresent`, the default, a node
   that has the image never asks a registry for it.

### B. From another registry

Copy each archive into the registry, under the same path without its
registry name (`registry.corp.example/linus-berg/noodle/api:0.0.2`), or with
it as the first part of the path
(`registry.corp.example/ghcr.io/linus-berg/noodle/api:0.0.2`, the layout of
a Nexus or a Bento):

```bash
cd offline-bundle
while read -r image; do
  name=${image%@*}                                   # without a digest
  archive="images/$(echo "$name" | tr '/:@' '_').tar"
  # ${name#*/} drops the registry name; use $name to keep it as the first part.
  skopeo copy --all --preserve-digests --dest-creds "$REGISTRY_USER:$REGISTRY_PASSWORD" \
    "oci-archive:$archive" "docker://registry.corp.example/${name#*/}"
done < images.txt
```

and set the registry, with credentials if it needs them, in each chart:

```yaml
global:
  imageRegistry: registry.corp.example           # or registry.corp.example/ghcr.io
  imagePullSecrets: [internal-registry]
```

```bash
kubectl create secret docker-registry internal-registry -n <namespace> \
  --docker-server=registry.corp.example --docker-username=... --docker-password=...
```

The nodes have to trust the registry's certificate, as for Bento above.

### C. From the nodes

For a small cluster, or to bootstrap Bento, import the archives into every
node's image store. A pod with `imagePullPolicy: IfNotPresent` (the charts'
default) then starts without asking any registry, but only on nodes that
have the image.

```bash
# containerd (kubeadm and most others): the k8s.io namespace is the one the kubelet uses
sudo ctr -n k8s.io images import offline-bundle/images/ghcr.io_linus-berg_bento_api_0.0.1.tar
# k3s and RKE2 also import every archive in this directory when they start
sudo cp offline-bundle/images/*.tar /var/lib/rancher/k3s/agent/images/    # RKE2: /var/lib/rancher/rke2/agent/images/
# CRI-O
sudo skopeo copy oci-archive:offline-bundle/images/ghcr.io_linus-berg_bento_api_0.0.1.tar \
  containers-storage:ghcr.io/linus-berg/bento/api:0.0.1

sudo crictl images | grep linus-berg    # check: the full names, as the charts reference them
```

## 4. Install the charts

`helm install` takes the package files directly; no chart repository is
needed:

```bash
cd offline-bundle
helm show values charts/noodle-0.1.0.tgz       # the defaults, documented
helm show readme charts/noodle-0.1.0.tgz       # the chart's README
helm install noodle charts/noodle-0.1.0.tgz -n mirrors --create-namespace -f my-noodle-values.yaml
helm test noodle -n mirrors
```

Each chart ships a `values.example.yaml` for exactly this situation
(`tar -xzf charts/noodle-0.1.0.tgz noodle/values.example.yaml`): the image
from an internal registry, the S3 store with an internal CA, credentials
from a Secret, and TLS. Values the offline network usually needs:

| Concern | Values | Charts |
| :--- | :--- | :--- |
| Where the images come from | `global.imageRegistry`, `global.imagePullSecrets`, `image.digest` | all |
| The S3 store | `storage.endpoint`, `storage.bucket`; credentials in `existingSecret` | bento, noodle, nugget |
| The CA of the S3 store's certificate | `ca.certificates` or `ca.existingConfigMap` | bento, noodle, nugget |
| Names the cluster's DNS doesn't know | `hostAliases` | all |
| TLS for the public names | `ingress` with `tls`, or `tls.enabled` with a LoadBalancer | all |
| CA certificates the portal publishes, and trusts for its checks | `files` | dashi |

`helm test` runs the chart's own image, so it works offline too. It checks
that the service answers through its Service and has loaded its catalog from
S3 (Dashi's validates the deployed config); `helm test <release> --logs`
shows why it failed.

The installs work the same with Helm 3 and Helm 4. Should you want a chart
repository inside the network anyway, any static web server can be one:

```bash
helm repo index charts/ --url https://files.corp.example/charts/   # writes charts/index.yaml
# copy charts/ to the web server, then:
helm repo add internal https://files.corp.example/charts/
```

## 5. Point the public names at the mirrors

Bento, Noodle and Nugget answer under the public names clients already use,
so clients keep their stock configuration. That takes three things around
them, the same as for the nodes in [step 3](#3-make-the-images-pullable):

1. **DNS**: the internal DNS resolves the public names to the Service's
   LoadBalancer IP, or to the ingress controller.
2. **A certificate** for those names, from your CA, on the Ingress
   (`ingress.tls`) or in the service itself (`tls.enabled`).
3. **Clients trust the CA.** Each project's README lists where each client
   keeps it; Dashi publishes the CA and the install steps per OS and tool.

| Chart | Public names | README |
| :--- | :--- | :--- |
| `bento` | `docker.io`, `registry-1.docker.io`, `index.docker.io`, `auth.docker.io`, `ghcr.io`, `quay.io`, `gcr.io`, `registry.k8s.io`, `mcr.microsoft.com`, `public.ecr.aws`, `nvcr.io` | [Pointing the registry names at Bento](https://github.com/linus-berg/bento#pointing-the-registry-names-at-bento) |
| `noodle` | `registry.npmjs.org`, `registry.yarnpkg.com` | [Pointing registry.npmjs.org at Noodle](https://github.com/linus-berg/noodle#pointing-registrynpmjsorg-at-noodle) |
| `nugget` | `api.nuget.org` (and `www.nuget.org` for scripts that download through it) | [Pointing api.nuget.org at Nugget](https://github.com/linus-berg/nugget#pointing-apinugetorg-at-nugget) |
| `dashi` | a name of its own, e.g. `dashi.corp.example` | [Operations](https://github.com/linus-berg/dashi#operations) |

Give each service a name of its own as well (`bento.corp.example`,
`npm.corp.example`, `nuget.corp.example`) for uploads and administration;
Bento needs it, since its registry names each mean one registry.

**Pods inside the cluster** (CI runners, image builds) resolve names through
the cluster's DNS, which usually forwards to the internal DNS, so the public
names work there too. Where it doesn't, CoreDNS can answer them itself, in
the `Corefile` (the `coredns` ConfigMap in `kube-system`):

```
hosts {
  10.0.20.10 registry-1.docker.io docker.io index.docker.io auth.docker.io ghcr.io quay.io gcr.io registry.k8s.io mcr.microsoft.com public.ecr.aws nvcr.io
  10.0.20.11 registry.npmjs.org registry.yarnpkg.com api.nuget.org
  fallthrough
}
```

**Uploads come from outside.** Packages and images arrive through the same
kind of bundle: Bento takes image archives, Noodle npm tarballs, Nugget
`.nupkg` files, each with an HTTP `PUT` and an API key. Each project has a
script that downloads on the connected side and uploads inside
(`mirror-images.sh`, `mirror-packages.sh`), with a cache in between to carry
across.

## Upgrading

New chart versions come in the same way: make a bundle of the new versions
with the same values, carry it in, upload or copy the images, then
`helm upgrade` from the new package:

```bash
helm upgrade noodle charts/noodle-0.2.0.tgz -n mirrors -f my-noodle-values.yaml
```

A chart version usually brings a new `appVersion`, so a new image tag: get
the image in before upgrading, or the new pods stay in `ImagePullBackOff`
while the old ones keep running. Bento keeps the old images, by digest, so
`helm rollback` still finds them. For Bento itself, update its image on its
nodes too (step 3A, point 5).

## Troubleshooting

| Symptom | Cause |
| :--- | :--- |
| `ImagePullBackOff`, `ErrImagePull` | `kubectl describe pod` names the reference. Check that it exists where the node looks for it (`skopeo inspect docker://<reference>` from a machine with the node's DNS and CA), that the node resolves the registry name, and trusts its certificate (`x509: certificate signed by unknown authority`). For Bento, `curl https://bento.corp.example/bento/v1/repositories` lists what it has. |
| `exec format error`, a pod that crashes at once | An image built for another platform: bento and the UI are `linux/amd64` only; set `nodeSelector: {kubernetes.io/arch: amd64}`. |
| Bento, Noodle or Nugget never become ready, logs show "The SSL connection could not be established" | They don't trust the S3 store's certificate: set `ca.certificates`. |
| They never become ready, logs show the S3 endpoint can't be resolved | The cluster's DNS doesn't know the store's name: add it to `hostAliases`, or to the DNS. |
| Uploads to Bento fail with `413`, or are cut off after a while | A proxy in front limits the body size or times out: see the Ingress annotations in the bento chart's README, or let Bento terminate TLS on a LoadBalancer. |
| The Bento UI restarts, nginx logs `host not found in upstream` | nginx resolves `ui.bentoUrl` when it starts; Bento's Service name must resolve by then. It recovers once it does. |
| The Bento UI lists nothing, or only one registry's images | `ui.bentoUrl` is one of the registry names instead of Bento's own name or Service. |
| A Dashi service shows down with a TLS error | Dashi doesn't trust its certificate: put the CA in `files` (it is trusted from there). |
| `helm install` fails with `additional properties '...' not allowed` | A key the chart doesn't know, usually a typo: the schema rejects them instead of ignoring them. |
