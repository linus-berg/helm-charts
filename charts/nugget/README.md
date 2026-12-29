# Nugget Helm chart

Deploys [Nugget](https://github.com/linus-berg/nugget) on Kubernetes: an
offline NuGet server for air-gapped networks, backed only by S3. It
implements the NuGet V3 protocol the way `api.nuget.org` does, so once your
DNS points `api.nuget.org` at it, `dotnet restore`, Visual Studio, Rider,
`dotnet tool install` and NuGetAudit work with the stock NuGet
configuration.

The chart does **not** deploy the S3 compatible store (MinIO, Ceph, RustFS,
...) Nugget keeps everything in; it must be reachable from the cluster.
Nothing else is needed: no database, no volumes.

## Installing

```bash
helm repo add backpack https://linus-berg.github.io/helm-charts/
helm repo update
helm show values backpack/nugget   # every key with its default
```

[`values.yaml`](values.yaml) holds the defaults and
[`values.example.yaml`](values.example.yaml) a complete example. Start from
the example:

```bash
helm pull backpack/nugget --untar
cp nugget/values.example.yaml my-values.yaml
# edit my-values.yaml
helm install nugget backpack/nugget -n mirrors --create-namespace -f my-values.yaml
helm test nugget -n mirrors
```

**Without internet access**, install from the chart package and an image
you copied into the network; [docs/offline.md](../../docs/offline.md) walks
through it.

The values are checked against [`values.schema.json`](values.schema.json),
which needs no network access: unknown keys (a typo such as `storge`), wrong
types and invalid URLs fail the install with a message pointing at the key.

Resources are named after the release, `<release>-nugget`, or just the
release name when it contains `nugget` (as with `helm install nugget`), so
several releases can share a namespace.

## What gets deployed

| Resource | Kind | Notes |
| :--- | :--- | :--- |
| `<fullname>` | Deployment | The image `ghcr.io/linus-berg/nugget/api`, tag the chart's `appVersion`. |
| `<fullname>` | Service | Port `http` (80 → 8080), and `https` (443 → 8443) with `tls.enabled`. |
| `<fullname>` | Ingress | Only with `ingress.enabled`. |
| `<fullname>` | Secret | The API keys and S3 credentials, unless `existingSecret` is set. |
| `<fullname>-ca` | ConfigMap | Only with `ca.certificates`. |
| `<fullname>` | ServiceAccount | Only with `serviceAccount.create`. |
| `<fullname>` | PodDisruptionBudget | Only with `podDisruptionBudget`. |
| `<fullname>-test` | Pod | `helm test` only, see [Testing](#testing). |

Every resource has the `app.kubernetes.io/name`, `app.kubernetes.io/instance`,
`app.kubernetes.io/component` (`server`, or `test` for the test pod),
`app.kubernetes.io/version`, `app.kubernetes.io/managed-by` and
`helm.sh/chart` labels; the pods are selected by the first three.

The pods restart when the Secret or the CA ConfigMap the chart manages
changes. A Secret or ConfigMap you manage is not watched: restart the pods
yourself after changing it (`kubectl rollout restart deployment/<fullname>`).

## Configuration

`values.yaml` has the default of every key.

### Image

| Key | Description | Default |
| :--- | :--- | :--- |
| `image.registry`, `image.repository` | The image is `<registry>/<repository>`. | `ghcr.io`, `linus-berg/nugget/api` |
| `image.tag` | Image tag. | the chart's `appVersion` |
| `image.digest` | `sha256:...` pins the image; the tag is then only for show. | unset |
| `image.pullPolicy` | | `IfNotPresent` |
| `global.imageRegistry` | Replaces `image.registry`, e.g. an internal mirror. It may have a path: `bento.corp.example/ghcr.io` pulls `bento.corp.example/ghcr.io/linus-berg/nugget/api` from [Bento](../bento/README.md) under its own name. | unset |
| `global.imagePullSecrets`, `imagePullSecrets` | Secrets to pull the image with, names or `{name: ...}`. | unset |

### Nugget

| Key | Description | Default |
| :--- | :--- | :--- |
| `apiKeys` | API keys for uploads, unlisting, deletes, vulnerability files and rebuilds (`Nugget__ApiKeys__<n>`), sent as `X-NuGet-ApiKey`. Without any, uploads are disabled. Stored in the chart's Secret. | unset |
| `publicBaseUrl` | Base URL of the URLs in responses (`Nugget__PublicBaseUrl`), e.g. `https://api.nuget.org`. Unset, each response uses the scheme and host of its request. | unset |
| `settings` | Any further settings of Nugget's [configuration](https://github.com/linus-berg/nugget#configuration), written as in `appsettings.json`. | unset |
| `replicas` | Number of pods, see [Several replicas](#several-replicas). | `1` |

`settings` becomes environment variables the way .NET reads them, nested
keys joined with `__` and list entries numbered, and wins over the chart's
own keys:

```yaml
settings:
  Nugget:
    MaxPackageBytes: 4294967296      # Nugget__MaxPackageBytes
    MetadataCacheVersions: 500000
    Sync:
      PollIntervalSeconds: 10        # Nugget__Sync__PollIntervalSeconds
  Logging:
    LogLevel:
      Default: Warning
```

### Storage

| Key | Description | Default |
| :--- | :--- | :--- |
| `storage.endpoint` | S3 endpoint (`Storage__ServiceUrl`), e.g. `https://minio.corp.example:9000`. Unset means AWS S3, which an offline network can't reach. | unset |
| `storage.bucket`, `storage.prefix`, `storage.region` | Where everything lives. The bucket is created at startup unless `createBucket` is false. | `nuget`, none, `us-east-1` |
| `storage.accessKey`, `storage.secretKey` | Static credentials, stored in the chart's Secret. Unset: the AWS default credential chain (e.g. IRSA through `serviceAccount.annotations`). | unset |
| `storage.forcePathStyle` | `host/bucket/key` URLs, needed by MinIO and most stores that aren't AWS. | `true` |
| `storage.conditionalWrites` | `If-Match` / `If-None-Match` on writes, needed for more than one replica. | `true` |
| `storage.createBucket` | Create the bucket when it is missing. | `true` |
| `storage.useChunkEncoding` | `aws-chunked` uploads; set false for stores that reject them. | `true` |

### Credentials

The API keys and S3 credentials go into the Secret `<fullname>`, loaded into
the container with `envFrom`; each key in it is the environment variable it
sets. Helm also keeps the values, credentials included, in its release
Secret (`sh.helm.release.v1.<release>.v<revision>`), so anyone who can read
Secrets in the namespace can read them there too.

To keep them out of the values, create the Secret yourself with the same
keys and name it in `existingSecret`. The chart then creates none and
ignores `apiKeys`, `storage.accessKey` and `storage.secretKey`:

```bash
kubectl create secret generic nugget-credentials -n mirrors \
  --from-literal=Nugget__ApiKeys__0="$(openssl rand -hex 24)" \
  --from-literal=Nugget__ApiKeys__1="$(openssl rand -hex 24)" \
  --from-literal=Storage__AccessKey=nugget \
  --from-literal=Storage__SecretKey=...
```

```yaml
existingSecret: nugget-credentials
```

Every key of that Secret becomes an environment variable, so it can hold
any number of API keys (`Nugget__ApiKeys__<n>`).

### Trusting an internal CA

Nugget checks the S3 endpoint's certificate against the image's CA bundle.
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

The ConfigMap is mounted at `/etc/nugget/ca` and added to `SSL_CERT_DIR`
(`/etc/ssl/certs:/etc/nugget/ca`), so these CAs are trusted **in addition**
to the image's.

### Exposing Nugget

Clients use `https://api.nuget.org/v3/index.json`, so whatever answers
there needs a certificate for `api.nuget.org` from a CA the clients trust,
and your DNS must resolve the name to it. Only `api.nuget.org` is needed:
search and everything else come from the same host. Add `www.nuget.org` to
both if scripts download through `https://www.nuget.org/api/v2/package/...`.
See
[Pointing api.nuget.org at Nugget](https://github.com/linus-berg/nugget#pointing-apinugetorg-at-nugget)
for the clients' side. There are two ways:

**TLS at an Ingress** (or another proxy). Nugget sees the original `Host`
and `X-Forwarded-Proto`, so the URLs in its responses carry the name and
scheme each client used:

```yaml
ingress:
  enabled: true
  className: nginx
  annotations:
    nginx.ingress.kubernetes.io/proxy-body-size: "0"   # packages up to 2 GiB
  hosts:
    - host: api.nuget.org
    - host: nuget.corp.example
  tls:
    - secretName: nugget-tls
      hosts: [api.nuget.org, nuget.corp.example]
```

**TLS in Nugget itself**, on a LoadBalancer or NodePort Service, with a
`kubernetes.io/tls` Secret (from cert-manager or
`kubectl create secret tls nugget-tls --cert=nugget.crt --key=nugget.key`).
Nugget then serves HTTPS on container port 8443 next to HTTP on 8080. After
renewing the certificate, restart the pods.

```yaml
tls:
  enabled: true
  secretName: nugget-tls
service:
  type: LoadBalancer
  httpsPort: 443
```

| Key | Description | Default |
| :--- | :--- | :--- |
| `tls.enabled`, `tls.secretName` | HTTPS in Nugget with this Secret's `tls.crt` and `tls.key`. | `false` |
| `service.type` | `ClusterIP`, `NodePort` or `LoadBalancer`. | `ClusterIP` |
| `service.port`, `service.httpsPort` | Service ports of HTTP and, with `tls.enabled`, HTTPS. | `80`, `443` |
| `service.nodePorts.http`, `.https` | Node ports, picked by Kubernetes when unset. | unset |
| `service.annotations`, `loadBalancerIP`, `loadBalancerSourceRanges`, `loadBalancerClass`, `externalTrafficPolicy` | Passed to the Service. | unset |
| `ingress.enabled`, `className`, `annotations` | The Ingress, to the Service's `http` port. | `false` |
| `ingress.hosts` | Rules, each a `host` with `paths` (`path`, `pathType`); `paths` defaults to `/` with `Prefix`. | |
| `ingress.tls` | TLS section of the Ingress, passed through. | |

### Pod settings

| Key | Sets | Default |
| :--- | :--- | :--- |
| `podSecurityContext`, `securityContext` | Pod and container `securityContext`. The defaults pass the `restricted` Pod Security Standard: non-root (the image's user 1654), no privilege escalation, no capabilities, a read-only root filesystem and the `RuntimeDefault` seccomp profile. Helm merges what you set into them; set a key to `null` to remove it. | see `values.yaml` |
| `tmp.sizeLimit`, `tmp.medium` | The `emptyDir` at `/tmp`, so the root filesystem can be read-only. | no limit, node disk |
| `resources` | Container `resources`. Memory grows with the catalog: a few hundred MB for 200,000 package IDs with 2 million versions, plus the metadata cache (`MetadataCacheVersions`). | unset |
| `nodeSelector`, `tolerations`, `affinity`, `topologySpreadConstraints`, `priorityClassName` | Scheduling. | unset |
| `podAnnotations`, `podLabels` | Added to the pods. | unset |
| `hostAliases` | `/etc/hosts` entries, e.g. for an S3 endpoint the cluster's DNS doesn't know. | unset |
| `env` | Extra environment variables, each with a `name` and a `value` or `valueFrom`. They win over the chart's own. | unset |
| `envFrom`, `extraVolumes`, `extraVolumeMounts` | Passed to the pod. | unset |
| `serviceAccount.create`, `.name`, `.annotations` | The pods' ServiceAccount. | the namespace's `default` |
| `automountServiceAccountToken` | Nugget doesn't use the Kubernetes API. | `false` |
| `terminationGracePeriodSeconds` | | `30` |
| `podDisruptionBudget` | Creates a PodDisruptionBudget with this spec: `minAvailable` or `maxUnavailable`, optionally `unhealthyPodEvictionPolicy`. Prefer `maxUnavailable: 1`; `minAvailable` equal to the replica count blocks every node drain. | unset |

### Probes

Nugget answers `GET /health` (it is running) and `GET /health/ready` (its
catalog is loaded, a few seconds for 200,000 package IDs), both on port 8080
and from memory, so an S3 outage doesn't restart the pods. Restores already
work while the catalog loads; search answers 503 until then.

| Probe | Path | `periodSeconds` | `timeoutSeconds` | `failureThreshold` |
| :--- | :--- | :--- | :--- | :--- |
| startup | `/health` | 5 | 5 | 60: five minutes to start |
| liveness | `/health` | 10 | 5 | 3 |
| readiness | `/health/ready` | 10 | 5 | 3 |

`probes.startup`, `probes.liveness` and `probes.readiness` change the timing
(any probe field except the handler) and are merged with the defaults.
`probes.enabled: false` sets none. A top-level `livenessProbe`,
`readinessProbe` or `startupProbe` replaces the chart's probe of that kind;
`{}` drops it.

## Testing

`helm test <release>` runs a pod that asks the Service for `/health/ready`
and fails unless Nugget answers 200, i.e. it is reachable and has loaded its
catalog from the bucket. The pod uses Nugget's own image (bash, no curl), so
it needs no further image in an offline network.

## Several replicas

Any number of replicas can share the bucket behind the Service, as long as
the store honours conditional writes: MinIO, RustFS and AWS S3 do. Check
yours as described under
[Operations](https://github.com/linus-berg/nugget#operations); if it
doesn't, set `storage.conditionalWrites: false` and run one replica (the
install notes warn otherwise). Uploads through one replica show up on the
others within `Nugget:Sync:PollIntervalSeconds` (5 seconds).
