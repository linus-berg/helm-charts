# Dashi Helm chart

Deploys [Dashi](https://github.com/linus-berg/dashi) on Kubernetes: a
developer portal for your package mirrors, internal services and tools. One
page tells developers which ecosystems and host names are served by internal
services (such as the [Bento](../bento/README.md),
[Noodle](../noodle/README.md) and [Nugget](../nugget/README.md) charts),
whether each is healthy right now, how to set up a machine for the internal
CA, and where the other tools are. Everything it shows comes from one YAML
file, and it never needs the internet: every script, font and icon is
served by Dashi itself.

Dashi has no state and needs nothing else: no database, no storage, no
login.

## Installing

```bash
helm repo add backpack https://linus-berg.github.io/helm-charts/
helm repo update
helm show values backpack/dashi   # every key with its default
```

[`values.yaml`](values.yaml) holds the defaults and
[`values.example.yaml`](values.example.yaml) a complete example, a portal
for the registries the other charts deploy. Start from the example:

```bash
helm pull backpack/dashi --untar
cp dashi/values.example.yaml my-values.yaml
# edit my-values.yaml
helm install dashi backpack/dashi -n portal --create-namespace -f my-values.yaml
helm test dashi -n portal
```

**Without internet access**, install from the chart package and an image
you copied into the network; [docs/offline.md](../../docs/offline.md) walks
through it.

The values are checked against [`values.schema.json`](values.schema.json),
which needs no network access: unknown keys, wrong types and file names that
can't be ConfigMap keys fail the install with a message pointing at the key.
The config itself is checked by Dashi, see [Testing](#testing).

Resources are named after the release, `<release>-dashi`, or just the
release name when it contains `dashi` (as with `helm install dashi`), so
several releases can share a namespace.

## What gets deployed

| Resource | Kind | Notes |
| :--- | :--- | :--- |
| `<fullname>` | Deployment | The image `ghcr.io/linus-berg/dashi/api`, tag the chart's `appVersion`. |
| `<fullname>` | Service | Port `http` (80 → 8080), and `https` (443 → 8443) with `tls.enabled`. |
| `<fullname>` | Ingress | Only with `ingress.enabled`. |
| `<fullname>` | ConfigMap | `dashi.yaml` and the files next to it, mounted at `/etc/dashi`. Not with `existingConfigMap`. |
| `<fullname>` | ServiceAccount | Only with `serviceAccount.create`. |
| `<fullname>` | PodDisruptionBudget | Only with `podDisruptionBudget`. |
| `<fullname>-test` | Pod | `helm test` only, see [Testing](#testing). |

Every resource has the `app.kubernetes.io/name`, `app.kubernetes.io/instance`,
`app.kubernetes.io/component` (`portal`, or `test` for the test pod),
`app.kubernetes.io/version`, `app.kubernetes.io/managed-by` and
`helm.sh/chart` labels; the pods are selected by the first three.

## Configuration

`values.yaml` has the default of every key.

### The portal

Dashi reads one directory, `/etc/dashi`: `dashi.yaml`, plus the CA
certificates and icon files it names. The chart builds it from three keys,
in one ConfigMap mounted as a whole:

```yaml
config:
  title: Developer services
  services:
    npm-registry:
      title: npm registry
      url: https://npm.corp.example
      icon: mirror.svg                  # a file below
  ecosystems:
    npm:
      title: npm
      service: npm-registry
      domains: [registry.npmjs.org, registry.yarnpkg.com]
  ca:
    - name: corp-root-ca
      file: corp-root-ca.crt            # a file below

files:
  corp-root-ca.crt: |
    -----BEGIN CERTIFICATE-----
    ...
  mirror.svg: |
    <svg xmlns="http://www.w3.org/2000/svg" ...>

binaryFiles:
  logo.png: iVBORw0KGgo...              # base64, e.g. --set-file or base64 -w0
```

| Key | Description | Default |
| :--- | :--- | :--- |
| `config` | `dashi.yaml`, see [Configuration file](https://github.com/linus-berg/dashi#configuration-file): as YAML, or as a string to keep its comments and the line numbers Dashi reports problems with. Nothing in it may be secret: `/api/catalog` serves all of it. Unset, a portal with just a title. | unset |
| `files` | Text files next to `dashi.yaml`, by file name: the CA certificates `ca[].file` names and the icon files `icon:` names. | unset |
| `binaryFiles` | The same for binary files (PNG icons, ...), base64 encoded. | unset |
| `existingConfigMap` | A ConfigMap you manage, mounted at `/etc/dashi` instead: a `dashi.yaml` key and the files it names, e.g. `kubectl create configmap dashi-config --from-file=/srv/dashi/`. `config`, `files` and `binaryFiles` are then ignored. | unset |
| `rolloutOnConfigChange` | Restart the pods whenever the chart's ConfigMap changes, see [Changing the config](#changing-the-config). | `false` |
| `settings` | Any further [server settings](https://github.com/linus-berg/dashi#server-settings), written as in `appsettings.json`. | unset |
| `replicas` | Number of pods. Nothing is shared between them. | `1` |

Everything lies flat in `/etc/dashi`: the icons directory (`DASHI_ICONS`)
is `/etc/dashi` too, and relative `file:` paths are relative to it. Only
image files are served below `/icons/`, so `dashi.yaml` and the
certificates are not.

**The CA certificates are also trusted by Dashi's own checks.**
`/etc/dashi` is added to `SSL_CERT_DIR` (`/etc/ssl/certs:/etc/dashi`), so a
service whose certificate comes from the CA the portal publishes shows up as
healthy, with nothing else to configure.

`settings` becomes environment variables the way .NET reads them, nested
keys joined with `__`, and wins over the chart's own:

```yaml
settings:
  Dashi:
    Probe:
      IntervalSeconds: 30               # Dashi__Probe__IntervalSeconds
      Domains: false                    # don't check every domain from the server
  Logging:
    Console:
      FormatterName: json
```

### Changing the config

`helm upgrade` with a changed config updates the ConfigMap, and Kubernetes
updates the mounted files within about a minute. Dashi notices that by
itself and reloads, without a restart. A config with problems is logged and
shown on the status page, and the last valid one stays live; see the
problems in `/api/status`. Note that a pod that starts with an invalid
config exits, so fix it before the pods are next restarted.

With `rolloutOnConfigChange: true` the pods restart on every change of the
chart's ConfigMap instead. An invalid config then shows up right away as new
pods that don't become ready, while the old ones keep serving.

Check a config before deploying it with the image itself (exit code 0:
valid, 1: problems, each printed with its line):

```bash
docker run --rm -v "$PWD/dashi-config:/etc/dashi:ro" ghcr.io/linus-berg/dashi/api:0.0.2 \
  --validate /etc/dashi/dashi.yaml --icons /etc/dashi
```

### Image

| Key | Description | Default |
| :--- | :--- | :--- |
| `image.registry`, `image.repository` | The image is `<registry>/<repository>`. | `ghcr.io`, `linus-berg/dashi/api` |
| `image.tag` | Image tag. | the chart's `appVersion` |
| `image.digest` | `sha256:...` pins the image; the tag is then only for show. | unset |
| `image.pullPolicy` | | `IfNotPresent` |
| `global.imageRegistry` | Replaces `image.registry`, e.g. an internal mirror. It may have a path: `bento.corp.example/ghcr.io` pulls `bento.corp.example/ghcr.io/linus-berg/dashi/api` from [Bento](../bento/README.md) under its own name. | unset |
| `global.imagePullSecrets`, `imagePullSecrets` | Secrets to pull the image with, names or `{name: ...}`. | unset |

### Exposing Dashi

Serve Dashi at the root of a host name of its own (`dashi.corp.example`);
it doesn't support a path prefix. Behind a proxy, don't let it replace
Dashi's `Content-Security-Policy`.

**TLS at an Ingress**, the usual setup:

```yaml
ingress:
  enabled: true
  className: nginx
  hosts:
    - host: dashi.corp.example
  tls:
    - secretName: dashi-tls
      hosts: [dashi.corp.example]
```

**TLS in Dashi itself**, with a `kubernetes.io/tls` Secret: Dashi then
serves HTTPS on container port 8443 next to HTTP on 8080. After renewing the
certificate, restart the pods.

| Key | Description | Default |
| :--- | :--- | :--- |
| `tls.enabled`, `tls.secretName` | HTTPS in Dashi with this Secret's `tls.crt` and `tls.key`, mounted at `/etc/dashi-tls`. | `false` |
| `service.type` | `ClusterIP`, `NodePort` or `LoadBalancer`. | `ClusterIP` |
| `service.port`, `service.httpsPort` | Service ports of HTTP and, with `tls.enabled`, HTTPS. | `80`, `443` |
| `service.nodePorts.http`, `.https` | Node ports, picked by Kubernetes when unset. | unset |
| `service.annotations`, `loadBalancerIP`, `loadBalancerSourceRanges`, `loadBalancerClass`, `externalTrafficPolicy` | Passed to the Service. | unset |
| `ingress.enabled`, `className`, `annotations` | The Ingress, to the Service's `http` port. | `false` |
| `ingress.hosts` | Rules, each a `host` with `paths` (`path`, `pathType`); `paths` defaults to `/` with `Prefix`. | |
| `ingress.tls` | TLS section of the Ingress, passed through. | |

Dashi checks services and domains from its own position in the network: the
pods need to resolve and reach the names in the config. Where the cluster's
DNS doesn't know a name, add it with `hostAliases`.

### Pod settings

| Key | Sets | Default |
| :--- | :--- | :--- |
| `podSecurityContext`, `securityContext` | Pod and container `securityContext`. The defaults pass the `restricted` Pod Security Standard: non-root (the image's user 1654), no privilege escalation, no capabilities, a read-only root filesystem and the `RuntimeDefault` seccomp profile. Helm merges what you set into them; set a key to `null` to remove it. | see `values.yaml` |
| `tmp.sizeLimit`, `tmp.medium` | The `emptyDir` at `/tmp`, so the root filesystem can be read-only. | no limit, node disk |
| `resources` | Container `resources`. | unset |
| `nodeSelector`, `tolerations`, `affinity`, `topologySpreadConstraints`, `priorityClassName` | Scheduling. | unset |
| `podAnnotations`, `podLabels` | Added to the pods. | unset |
| `hostAliases` | `/etc/hosts` entries, for names Dashi checks that the cluster's DNS doesn't know. | unset |
| `env` | Extra environment variables, each with a `name` and a `value` or `valueFrom`. They win over the chart's own. | unset |
| `envFrom`, `extraVolumes`, `extraVolumeMounts` | Passed to the pod. Mount extra volumes outside `/etc/dashi`, which is read-only. | unset |
| `serviceAccount.create`, `.name`, `.annotations` | The pods' ServiceAccount. | the namespace's `default` |
| `automountServiceAccountToken` | Dashi doesn't use the Kubernetes API. | `false` |
| `terminationGracePeriodSeconds` | | `30` |
| `podDisruptionBudget` | Creates a PodDisruptionBudget with this spec: `minAvailable` or `maxUnavailable`, optionally `unhealthyPodEvictionPolicy`. Prefer `maxUnavailable: 1`; `minAvailable` equal to the replica count blocks every node drain. | unset |

### Probes

Dashi answers `GET /health/live` (it is running) and `GET /health/ready` (a
valid config is loaded), both on port 8080.

| Probe | Path | `periodSeconds` | `timeoutSeconds` | `failureThreshold` |
| :--- | :--- | :--- | :--- | :--- |
| startup | `/health/live` | 5 | 5 | 60: five minutes to start |
| liveness | `/health/live` | 10 | 5 | 3 |
| readiness | `/health/ready` | 10 | 5 | 3 |

`probes.startup`, `probes.liveness` and `probes.readiness` change the timing
(any probe field except the handler) and are merged with the defaults.
`probes.enabled: false` sets none. A top-level `livenessProbe`,
`readinessProbe` or `startupProbe` replaces the chart's probe of that kind;
`{}` drops it.

## Testing

`helm test <release>` runs a pod that validates the deployed config with
Dashi's own `--validate`, from the same ConfigMap, and then asks the Service
for `/health/ready`. It fails on any problem in the config (each printed
with its line; `helm test <release> --logs` shows them), and unless Dashi
answers 200. The pod
uses Dashi's own image, so it needs no further image in an offline network.
