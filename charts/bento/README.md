# Bento Helm chart

Deploys [Bento](https://github.com/linus-berg/bento) on Kubernetes: an
offline container registry for air-gapped networks, backed only by S3. It
answers like Docker Hub (`docker.io`, `registry-1.docker.io`,
`index.docker.io`), `ghcr.io`, `quay.io`, `gcr.io`, `registry.k8s.io`,
`mcr.microsoft.com`, `public.ecr.aws` and `nvcr.io`, so once your DNS
points those names at it, Docker, containerd, Kubernetes nodes, Podman,
skopeo, Helm (OCI) and the rest pull with their stock configuration.
Images arrive as archives uploaded over HTTP.

Optionally it also deploys [Bento UI](https://github.com/linus-berg/bento-ui)
(`ui.enabled`), a web page to browse the repositories, tags and images.

The chart does **not** deploy the S3 compatible store (MinIO, Ceph, RustFS,
...) Bento keeps everything in; it must be reachable from the cluster.
Nothing else is needed: no database, no volumes.

## Installing

```bash
helm repo add backpack https://linus-berg.github.io/helm-charts/
helm repo update
helm show values backpack/bento   # every key with its default
```

[`values.yaml`](values.yaml) holds the defaults and
[`values.example.yaml`](values.example.yaml) a complete example. Start from
the example:

```bash
helm pull backpack/bento --untar
cp bento/values.example.yaml my-values.yaml
# edit my-values.yaml
helm install bento backpack/bento -n registry --create-namespace -f my-values.yaml
helm test bento -n registry
```

**Without internet access**, install from the chart package and images you
copied into the network. Bento's own image has to be on the nodes before
Bento can serve any; after that it can serve the images of every other chart,
its own included. [docs/offline.md](../../docs/offline.md) walks through it.

The values are checked against [`values.schema.json`](values.schema.json),
which needs no network access: unknown keys (a typo such as `storge`), wrong
types and invalid URLs fail the install with a message pointing at the key.

Resources are named after the release, `<release>-bento`, or just the
release name when it contains `bento` (as with `helm install bento`), so
several releases can share a namespace. The UI's are called
`<fullname>-ui`.

## What gets deployed

| Resource | Kind | Notes |
| :--- | :--- | :--- |
| `<fullname>` | Deployment | Bento, the image `ghcr.io/linus-berg/bento/api`, tag the chart's `appVersion`. |
| `<fullname>` | Service | Port `http` (80 → 8080), and `https` (443 → 8443) with `tls.enabled`. |
| `<fullname>` | Ingress | Only with `ingress.enabled`. |
| `<fullname>` | Secret | The API keys and S3 credentials, unless `existingSecret` is set. |
| `<fullname>-ca` | ConfigMap | Only with `ca.certificates`. |
| `<fullname>-ui` | Deployment, Service | Only with `ui.enabled`: the image `ghcr.io/linus-berg/bento-ui`, tag `ui.image.tag`. Port `http` (80 → 8080). |
| `<fullname>-ui` | Ingress | Only with `ui.enabled` and `ui.ingress.enabled`. |
| `<fullname>` | ServiceAccount | Only with `serviceAccount.create`. |
| `<fullname>`, `<fullname>-ui` | PodDisruptionBudget | Only with `podDisruptionBudget`, `ui.podDisruptionBudget`. |
| `<fullname>-test`, `<fullname>-ui-test` | Pod | `helm test` only, see [Testing](#testing). |

Every resource has the `app.kubernetes.io/name`, `app.kubernetes.io/instance`,
`app.kubernetes.io/component` (`registry`, `ui` or `test`),
`app.kubernetes.io/version`, `app.kubernetes.io/managed-by` and
`helm.sh/chart` labels; the pods are selected by the first three.

Bento's pods restart when the Secret or the CA ConfigMap the chart manages
changes. A Secret or ConfigMap you manage is not watched: restart the pods
yourself after changing it (`kubectl rollout restart deployment/<fullname>`).

## Configuration

`values.yaml` has the default of every key.

### Images

| Key | Description | Default |
| :--- | :--- | :--- |
| `image.registry`, `image.repository` | Bento's image is `<registry>/<repository>`. | `ghcr.io`, `linus-berg/bento/api` |
| `image.tag` | Image tag. | the chart's `appVersion` |
| `image.digest` | `sha256:...` pins the image; the tag is then only for show. | unset |
| `image.pullPolicy` | | `IfNotPresent` |
| `ui.image.*` | The same for the UI, which is versioned separately. | `ghcr.io`, `linus-berg/bento-ui`, the latest release at the time of the chart release |
| `global.imageRegistry` | Replaces `image.registry` and `ui.image.registry`, e.g. an internal mirror. It may have a path: `registry.corp.example/ghcr.io` pulls `registry.corp.example/ghcr.io/linus-berg/bento/api`. | unset |
| `global.imagePullSecrets`, `imagePullSecrets` | Secrets to pull both images with, names or `{name: ...}`. | unset |

Both images are built for `linux/amd64` only. On clusters with other nodes,
set `nodeSelector` and `ui.nodeSelector` to `kubernetes.io/arch: amd64`.

### Bento

| Key | Description | Default |
| :--- | :--- | :--- |
| `apiKeys` | API keys for uploads and administration (`Bento__ApiKeys__<n>`), sent as `Authorization: Bearer` or `X-Api-Key`. Without any, uploads are disabled. Stored in the chart's Secret. | unset |
| `settings` | Any further settings of Bento's [configuration](https://github.com/linus-berg/bento#configuration), written as in `appsettings.json`. | unset |
| `replicas` | Number of pods, see [Several replicas](#several-replicas). | `1` |

`settings` becomes environment variables the way .NET reads them, nested
keys joined with `__` and list entries numbered, and wins over the chart's
own keys:

```yaml
settings:
  Bento:
    MaxConcurrentUploads: 8            # Bento__MaxConcurrentUploads
    Gc:
      GraceHours: 48                   # Bento__Gc__GraceHours
    # Answer as these registries instead of the eight built in.
    Registries:
      - Name: docker.io                # Bento__Registries__0__Name
        Aliases: [registry-1.docker.io, index.docker.io, auth.docker.io]
        Accept: STORED
      - Name: harbor.corp.example
  Logging:
    LogLevel:
      Default: Warning
```

### Storage

| Key | Description | Default |
| :--- | :--- | :--- |
| `storage.endpoint` | S3 endpoint (`Storage__ServiceUrl`), e.g. `https://minio.corp.example:9000`. Unset means AWS S3, which an offline network can't reach. | unset |
| `storage.bucket`, `storage.prefix`, `storage.region` | Where everything lives. The bucket is created at startup unless `createBucket` is false. | `bento`, none, `us-east-1` |
| `storage.accessKey`, `storage.secretKey` | Static credentials, stored in the chart's Secret. Unset: the AWS default credential chain (e.g. IRSA through `serviceAccount.annotations`). | unset |
| `storage.forcePathStyle` | `host/bucket/key` URLs, needed by MinIO and most stores that aren't AWS. | `true` |
| `storage.conditionalWrites` | `If-Match` / `If-None-Match` on writes, needed for more than one replica. | `true` |
| `storage.createBucket` | Create the bucket when it is missing. | `true` |
| `storage.useChunkEncoding` | `aws-chunked` payload signing; set false for stores that reject it. | `true` |

### Credentials

The API keys and S3 credentials go into the Secret `<fullname>`, loaded into
Bento's container with `envFrom`; each key in it is the environment variable
it sets. Helm also keeps the values, credentials included, in its release
Secret (`sh.helm.release.v1.<release>.v<revision>`), so anyone who can read
Secrets in the namespace can read them there too.

To keep them out of the values, create the Secret yourself with the same
keys and name it in `existingSecret`. The chart then creates none and
ignores `apiKeys`, `storage.accessKey` and `storage.secretKey`:

```bash
kubectl create secret generic bento-credentials -n registry \
  --from-literal=Bento__ApiKeys__0="$(openssl rand -hex 24)" \
  --from-literal=Storage__AccessKey=bento \
  --from-literal=Storage__SecretKey=...
```

```yaml
existingSecret: bento-credentials
```

Every key of that Secret becomes an environment variable, so it can hold
any number of API keys (`Bento__ApiKeys__<n>`).

### Trusting an internal CA

Bento checks the S3 endpoint's certificate against the image's CA bundle.
For a store whose certificate comes from an internal CA, give the CA:

```yaml
ca:
  certificates: |
    -----BEGIN CERTIFICATE-----
    ...
    -----END CERTIFICATE-----
```

| Key | Description |
| :--- | :--- |
| `ca.certificates` | PEM certificates, one or more, stored in the ConfigMap `<fullname>-ca`. |
| `ca.existingConfigMap` | A ConfigMap you manage instead, every key a PEM file, e.g. `kubectl create configmap internal-ca --from-file=corp-root-ca.crt`. |

The ConfigMap is mounted at `/etc/bento/ca` and added to `SSL_CERT_DIR`
(`/etc/ssl/certs:/etc/bento/ca`), so these CAs are trusted **in addition**
to the image's.

### Exposing Bento

Clients and nodes pull from `https://registry-1.docker.io`, `https://ghcr.io`
and so on, so whatever answers there needs one certificate for every
registry name Bento answers as (and its own name), from a CA they trust, and
your DNS must resolve the names to it. Bento tells the registries apart by
the request's `Host`. See
[Pointing the registry names at Bento](https://github.com/linus-berg/bento#pointing-the-registry-names-at-bento)
for the clients' side (every runtime keeps its trusted CAs somewhere else).
Requests to any other name, such as `bento.corp.example`, take the registry
from the first part of the path (`bento.corp.example/ghcr.io/org/app`):
that is the name to upload to, and the one to use as a pull-through name
when you'd rather not redirect the public names.

**TLS in Bento itself**, on a LoadBalancer Service (the recommended setup).
Uploads are single requests of up to 256 GiB and large layers stream for a
long time; with nothing in between, no proxy limits them. Use a
`kubernetes.io/tls` Secret (from cert-manager or
`kubectl create secret tls bento-tls --cert=bento.crt --key=bento.key`;
Bento's `deploy/generate-certs.sh` makes one for every registry name). Bento
then serves HTTPS on container port 8443 next to HTTP on 8080. After
renewing the certificate, restart the pods.

```yaml
tls:
  enabled: true
  secretName: bento-tls
service:
  type: LoadBalancer
  httpsPort: 443
  annotations:
    metallb.universe.tf/loadBalancerIPs: 10.0.20.10   # what the names resolve to
```

**TLS at an Ingress**, with every registry name as a host. Lift the
proxy's limits for uploads and long downloads, for ingress-nginx:

```yaml
ingress:
  enabled: true
  className: nginx
  annotations:
    nginx.ingress.kubernetes.io/proxy-body-size: "0"
    nginx.ingress.kubernetes.io/proxy-request-buffering: "off"
    nginx.ingress.kubernetes.io/proxy-buffering: "off"
    nginx.ingress.kubernetes.io/proxy-read-timeout: "14400"
    nginx.ingress.kubernetes.io/proxy-send-timeout: "14400"
  hosts:
    - host: registry-1.docker.io
    - host: docker.io
    - host: index.docker.io
    - host: auth.docker.io
    - host: ghcr.io
    - host: quay.io
    - host: gcr.io
    - host: registry.k8s.io
    - host: mcr.microsoft.com
    - host: public.ecr.aws
    - host: nvcr.io
    - host: bento.corp.example
  tls:
    - secretName: bento-tls
      hosts: [registry-1.docker.io, docker.io, index.docker.io, auth.docker.io, ghcr.io,
              quay.io, gcr.io, registry.k8s.io, mcr.microsoft.com, public.ecr.aws, nvcr.io,
              bento.corp.example]
```

Kubernetes nodes pull through the node's own DNS and trust store, not the
cluster's, so the address the names resolve to must be reachable from the
nodes on port 443: a LoadBalancer IP, or the ingress controller's address.

| Key | Description | Default |
| :--- | :--- | :--- |
| `tls.enabled`, `tls.secretName` | HTTPS in Bento with this Secret's `tls.crt` and `tls.key`. | `false` |
| `service.type` | `ClusterIP`, `NodePort` or `LoadBalancer`. | `ClusterIP` |
| `service.port`, `service.httpsPort` | Service ports of HTTP and, with `tls.enabled`, HTTPS. | `80`, `443` |
| `service.nodePorts.http`, `.https` | Node ports, picked by Kubernetes when unset. | unset |
| `service.annotations`, `loadBalancerIP`, `loadBalancerSourceRanges`, `loadBalancerClass`, `externalTrafficPolicy` | Passed to the Service. | unset |
| `ingress.enabled`, `className`, `annotations` | The Ingress, to the Service's `http` port. | `false` |
| `ingress.hosts` | Rules, each a `host` with `paths` (`path`, `pathType`); `paths` defaults to `/` with `Prefix`. | |
| `ingress.tls` | TLS section of the Ingress, passed through. | |

### Bento UI

With `ui.enabled`, the chart deploys Bento UI next to Bento. Its nginx
serves the page and forwards `GET` and `HEAD` below `/v2/` to Bento's
read-only registry API, so the UI needs no API key and can't change
anything. Give it a host name of its own, not one of the registry names:

```yaml
ui:
  enabled: true
  ingress:
    enabled: true
    className: nginx
    hosts:
      - host: images.corp.example
    tls:
      - secretName: images-tls
        hosts: [images.corp.example]
```

| Key | Description | Default |
| :--- | :--- | :--- |
| `ui.enabled` | Deploy the UI. | `false` |
| `ui.image.*` | See [Images](#images). | |
| `ui.replicas` | | `1` |
| `ui.bentoUrl` | Bento's address as the UI's pods see it, without a path. It must be Bento's own name, not a registry name, so the UI sees the repositories of every registry. nginx resolves it once, when it starts. | `http://<fullname>.<namespace>.svc:<service.port>` |
| `ui.service.*`, `ui.ingress.*` | As for Bento, without HTTPS. | `ClusterIP`, port `80` |
| `ui.podSecurityContext`, `ui.securityContext`, `ui.resources`, `ui.nodeSelector`, `ui.tolerations`, `ui.affinity`, `ui.topologySpreadConstraints`, `ui.priorityClassName`, `ui.podAnnotations`, `ui.podLabels`, `ui.env`, `ui.podDisruptionBudget`, `ui.livenessProbe`, `ui.readinessProbe`, `ui.startupProbe` | The UI's own [pod settings](#pod-settings), which don't fall back to Bento's. | as for Bento |

The UI's image runs nginx as user 101. Its entrypoint writes nginx's
configuration to `/etc/nginx/conf.d` when it starts; that and `/tmp` are
`emptyDir` volumes, so its root filesystem is read-only too. If Bento
redirects blob downloads to S3 (`Bento:Blobs:RedirectMinBytes`), keep the
threshold above the size of image configurations (a few kB), which the UI
reads.

### Pod settings

| Key | Sets | Default |
| :--- | :--- | :--- |
| `podSecurityContext`, `securityContext` | Pod and container `securityContext`. The defaults pass the `restricted` Pod Security Standard: non-root (the image's user 1654), no privilege escalation, no capabilities, a read-only root filesystem and the `RuntimeDefault` seccomp profile. Helm merges what you set into them; set a key to `null` to remove it. | see `values.yaml` |
| `tmp.sizeLimit`, `tmp.medium` | The `emptyDir` at `/tmp`. Layers of old `docker save` archives (`<id>/layer.tar`) are spooled there while they are hashed, one at a time per upload: give it room for the largest such layer. | no limit, node disk |
| `resources` | Container `resources`. Memory grows with the catalog: about 600 MB for 50,000 repositories, 2 million tags and 5 million manifests, plus the manifest and blob caches (256 MB each), plus uploads × `Ingest:PartParallelism` × part size (32 MiB per upload by default). | unset |
| `nodeSelector`, `tolerations`, `affinity`, `topologySpreadConstraints`, `priorityClassName` | Scheduling. | unset |
| `podAnnotations`, `podLabels` | Added to the pods. | unset |
| `hostAliases` | `/etc/hosts` entries, e.g. for an S3 endpoint the cluster's DNS doesn't know. | unset |
| `env` | Extra environment variables, each with a `name` and a `value` or `valueFrom`. They win over the chart's own. | unset |
| `envFrom`, `extraVolumes`, `extraVolumeMounts` | Passed to the pod. | unset |
| `serviceAccount.create`, `.name`, `.annotations` | The pods' ServiceAccount (Bento's and the UI's). | the namespace's `default` |
| `automountServiceAccountToken` | Neither uses the Kubernetes API. | `false` |
| `terminationGracePeriodSeconds` | Uploads still streaming in when a pod stops are cut off; the blobs complete by then stay stored, so a retry writes only the rest (it still sends every byte). Raise it to let long uploads finish. | `30` |
| `podDisruptionBudget` | Creates a PodDisruptionBudget with this spec: `minAvailable` or `maxUnavailable`, optionally `unhealthyPodEvictionPolicy`. Prefer `maxUnavailable: 1`; `minAvailable` equal to the replica count blocks every node drain. | unset |

### Probes

Bento answers `GET /health/ready` with 200 once its catalog is loaded (about
10 seconds for 50,000 repositories), from memory; that is the readiness
probe. Its `/health` also reads the last garbage collection report from S3,
which can take as long as the S3 client's timeout when the store doesn't
answer, so the startup and liveness probes only check that port 8080 accepts
connections, and an S3 outage doesn't restart the pods. The UI is probed the
same way, ready when nginx serves `/`.

| Probe | Bento | UI | `periodSeconds` | `timeoutSeconds` | `failureThreshold` |
| :--- | :--- | :--- | :--- | :--- | :--- |
| startup | TCP `http` | TCP `http` | 5 | 5 | 60: five minutes to start |
| liveness | TCP `http` | TCP `http` | 10 | 5 | 3 |
| readiness | `GET /health/ready` | `GET /` | 10 | 5 | 3 |

`probes.startup`, `probes.liveness` and `probes.readiness` change the timing
of both (any probe field except the handler) and are merged with the
defaults. `probes.enabled: false` sets none. A top-level `livenessProbe`,
`readinessProbe` or `startupProbe` (or the same under `ui`) replaces the
chart's probe of that kind; `{}` drops it.

## Testing

`helm test <release>` runs a pod that asks Bento's Service for
`/health/ready` and fails unless Bento answers 200, i.e. it is reachable and
has loaded its catalog from the bucket. With the UI, a second pod fetches
the UI's page and `/v2/` through the UI, which checks that the UI's nginx
reaches Bento. Each pod uses the image it tests (Bento's has bash, the UI's
busybox), so they need no further image in an offline network.

## Several replicas

Any number of replicas can share the bucket behind the Service, as long as
the store honours conditional writes: MinIO, RustFS and AWS S3 do. Check
yours as described under
[Operations](https://github.com/linus-berg/bento#operations) and look for
`conflicts` in `/health`; if it doesn't, set
`storage.conditionalWrites: false` and run one replica (the install notes
warn otherwise). Uploads through one replica show up on the others within
`Bento:Sync:PollIntervalSeconds` (5 seconds).
