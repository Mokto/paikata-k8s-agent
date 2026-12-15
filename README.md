# Paikata Kubernetes agent

A Helm chart that installs the [Paikata](https://paikata.com) agent in a Kubernetes cluster. Every six hours, it reviews workload settings and RBAC with the open-source [Paikata scanner](https://github.com/Mokto/paikata) and sends only the findings to Paikata. Paikata never connects to your cluster: the agent needs outbound HTTPS and no inbound access.

## Install

Connect a cluster in Paikata under **Integrations → Cloud → Kubernetes** to get an agent token, then run the command shown there. With Helm:

```sh
helm upgrade --install paikata-agent oci://ghcr.io/mokto/charts/paikata-agent -n paikata --create-namespace --set token=<token>
```

Without Helm, apply the released manifest and store the token:

```sh
kubectl apply -f https://github.com/Mokto/paikata-k8s-agent/releases/latest/download/agent.yaml && kubectl create secret generic paikata-agent -n paikata --from-literal=header='Authorization: Bearer <token>' --dry-run=client -o yaml | kubectl apply -f -
```

Both run a first review right away. The first run pulls the scanner image, about 600 MB.

To keep the token out of Helm values, create the Secret yourself with the key `header` set to `Authorization: Bearer <token>`, and install with `--set existingSecret=<name>`.

## What it can access

The chart creates:

- a ServiceAccount bound to a ClusterRole with only `get` and `list` on namespaces, nodes, workloads, services, service accounts, ConfigMaps, quotas, network policies, ingresses and RBAC objects. It cannot read Secrets or change anything.
- a CronJob and a one-off Job. Each run reviews the cluster with a one-hour ServiceAccount token, then a second container, without cluster access, uploads the findings. Both run as non-root with a read-only root filesystem and no capabilities, and meet the restricted Pod Security Standard.

The findings contain resource kinds, namespaces and names, rule identifiers, severities and remediation advice. Manifests and ConfigMap contents stay in the cluster.

## Values

| Value | Default | |
| --- | --- | --- |
| `token` | | Agent token from Paikata |
| `existingSecret` | | Secret with the key `header`; replaces `token` |
| `endpoint` | `https://paikata.com` | Paikata address |
| `schedule` | `17 */6 * * *` | Review schedule |
| `createNamespace` | `false` | Render the release namespace with restricted Pod Security enforced |
| `image.repository`, `image.tag` | pinned scanner release | Scanner image |
| `resources.review`, `resources.upload` | | Container resources |

## Upgrade and remove

```sh
helm upgrade paikata-agent oci://ghcr.io/mokto/charts/paikata-agent -n paikata --reuse-values
helm uninstall paikata-agent -n paikata
```

Without Helm, apply the latest `agent.yaml` again, or remove the agent with `kubectl delete namespace paikata; kubectl delete clusterrole,clusterrolebinding paikata-agent`. Disconnecting the cluster in Paikata revokes its token but leaves the agent installed.

## Releases

Renovate bumps the pinned scanner image and the chart's patch version, and merges the update once CI passes. CI installs the chart in a kind cluster with `test/e2e.sh` and requires a complete report with findings. Each merge to `main` with a new chart version publishes the chart to `oci://ghcr.io/mokto/charts/paikata-agent` and attaches the rendered `agent.yaml` to a GitHub release. Installed agents update only when you upgrade them.

To run the check yourself, point `kubectl` at a disposable cluster and run `test/e2e.sh`.
