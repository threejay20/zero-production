# Runbook: install K3s on the lab nodes

**Status: RECONSTRUCTED, NOT YET TESTED END TO END.**
Written after `zp-dev` was built by hand. The commands are what was actually run; the sequence
has not been executed against fresh nodes. Phase 3 replaces this with automation.

## Prerequisites

Both nodes built per `node-build.md`, reachable over the host-only network, clocks in sync.

```
zp-cp-1   192.168.56.11   2048 MB   control plane + etcd
zp-w-1    192.168.56.12   1536 MB   worker, label workload=general
```

## 1. Firewall, on BOTH nodes, before installing

K3s will not form a cluster through a default-deny firewall, and the failure looks like a
Kubernetes problem rather than a networking one.

```bash
sudo ufw allow from 192.168.56.0/24 to any port 6443  proto tcp comment 'k3s apiserver'
sudo ufw allow from 192.168.56.0/24 to any port 10250 proto tcp comment 'kubelet'
sudo ufw allow from 192.168.56.0/24 to any port 8472  proto udp comment 'flannel vxlan'
sudo ufw allow from 192.168.56.0/24 to any port 2379:2380 proto tcp comment 'etcd'
sudo ufw allow from 192.168.56.0/24 to any port 7946  proto tcp comment 'metallb memberlist'
sudo ufw allow from 192.168.56.0/24 to any port 7946  proto udp comment 'metallb memberlist'
sudo ufw allow from 192.168.56.0/24 to any port 9100  proto tcp comment 'node-exporter metrics'
sudo ufw allow from 10.42.0.0/16 comment 'pod network'
sudo ufw allow from 10.43.0.0/16 comment 'service network'
sudo ufw status numbered
```

| Port | Who talks | What breaks without it |
| --- | --- | --- |
| 6443/tcp | kubectl and agents to apiserver | Nothing can reach the cluster |
| 10250/tcp | apiserver to kubelet | `kubectl logs`, `exec` and `top` all fail |
| 8472/udp | node to node | The VXLAN overlay. Pods on different nodes cannot see each other |
| 2379-2380/tcp | etcd clients and peers | etcd |
| 7946/tcp and 7946/udp | MetalLB speaker to speaker | Added 2026-09-10. The speakers cannot agree which one answers for a load balancer address, so the address is announced by nobody or by both |
| 9100/tcp | Prometheus to node-exporter | Added 2026-09-15. Machine metrics for that node are silently missing. Nothing errors |
| 10.42/10.43 | pods to host services | Pods cannot reach the API or host-network services |

Confirm `DEFAULT_FORWARD_POLICY="ACCEPT"` is already set from `node-build.md` step 9.

**The pattern worth remembering.** Both of the last two rules were added after something
was already broken, and both were found the hard way. Anything that runs with
`hostNetwork: true` bypasses the pod network completely and listens directly on the
machine, which means the machine's firewall applies to it. The default-deny firewall
then blocks it, and **the symptom is never an error message** — it is a leader that never
gets elected, or a number that is quietly zero. Check `hostNetwork` on every new
component and open its ports on **both** nodes, not only the one that failed. zp-w-1
appeared to work for node-exporter purely because Prometheus happened to be scheduled
on the same machine.

```bash
kubectl get pods -A -o custom-columns='NS:.metadata.namespace,POD:.metadata.name,HOST:.spec.hostNetwork' | grep true
```

## 2. Server, on zp-cp-1

```bash
curl -sfL https://get.k3s.io | INSTALL_K3S_EXEC="server \
  --cluster-init \
  --node-ip=192.168.56.11 \
  --advertise-address=192.168.56.11 \
  --tls-san=192.168.56.11 \
  --flannel-iface=enp0s8 \
  --disable=traefik \
  --disable=servicelb" sh -
```

| Flag | Why |
| --- | --- |
| `--cluster-init` | Embedded **etcd** rather than K3s' default SQLite. Costs roughly 200 MB more RAM. Worth it because etcd is what every production cluster runs, and a restore procedure written against SQLite would not apply to any cluster this company will run |
| `--node-ip=192.168.56.11` | **The multi-NIC trap.** Left alone, K3s picks the IP on the interface holding the default route — `enp0s3` at `10.0.2.15`, which is identical on every node. All nodes would register under one address |
| `--advertise-address` | What the apiserver tells in-cluster clients to come back to. Visible afterwards in the `kubernetes` Service's EndpointSlice |
| `--tls-san=192.168.56.11` | Adds that IP to the API server certificate so kubectl does not reject it for a name mismatch |
| `--flannel-iface=enp0s8` | **The second half of the same trap.** `--node-ip` fixes registration; this fixes the data path. Without it flannel builds VXLAN tunnels over the NAT interface and cross-node pod traffic dies silently |
| `--disable=traefik` | K3s ships Traefik as its ingress. We install ingress-nginx deliberately instead |
| `--disable=servicelb` | Removes K3s' built-in load balancer so `type: LoadBalancer` sits `<pending>`, which is the honest bare-metal behaviour and the reason MetalLB exists |

**One multi-homed host, two separate settings, both defaulting wrong.** Node identity and data
path are different concerns and Kubernetes configures them separately.

Verify before adding any agent:

```bash
sudo systemctl status k3s --no-pager | head -12
sudo k3s kubectl get nodes -o wide
```

The `INTERNAL-IP` column must read `192.168.56.11`. If it reads `10.0.2.15`, stop and fix
`--node-ip` before an agent joins.

## 3. kubeconfig

`/etc/rancher/k3s/k3s.yaml` is a **cluster-admin credential**. K3s writes it `0600 root:root`.
Do not `chmod 644` it, which many guides suggest and which hands full cluster control to every
account on the box. Copy it instead.

On the node, for local use:

```bash
mkdir -p ~/.kube
sudo cp /etc/rancher/k3s/k3s.yaml ~/.kube/config
sudo chown "$USER:$USER" ~/.kube/config
chmod 600 ~/.kube/config
sed -i 's|127.0.0.1|192.168.56.11|' ~/.kube/config
echo 'export KUBECONFIG=$HOME/.kube/config' >> ~/.bashrc
```

The export is needed because K3s' `kubectl` is the `k3s` binary under another name, and it
**injects** `KUBECONFIG=/etc/rancher/k3s/k3s.yaml`. The environment variable beats `~/.kube/config`
in kubectl's resolution order, so the copy is ignored without it.

**Preferred: run kubectl from the workstation, not the node.** A cluster is administered through
its API; SSH to a node is for node-level work only. On EKS you cannot SSH to the control plane at
all, so this is the habit worth building.

```powershell
winget install -e --id Kubernetes.kubectl
mkdir -Force "$env:USERPROFILE\.kube" | Out-Null
scp zp-cp-1:.kube/config "$env:USERPROFILE\.kube\config"
kubectl get nodes -o wide
```

`scp`, not `ssh ... | Out-File` — the pipe rewrites every line ending to CRLF.

## 4. Agent, on zp-w-1

Get the join token from the server:

```bash
sudo cat /var/lib/rancher/k3s/server/node-token
```

**That token is a credential.** Anyone holding it can join a node, and a node in a cluster can
read secrets and run privileged workloads. Never paste it into a chat, a ticket or a screenshot.

On the worker:

```bash
curl -sfL https://get.k3s.io | \
  K3S_URL=https://192.168.56.11:6443 \
  K3S_TOKEN='<the token>' \
  INSTALL_K3S_EXEC="agent \
    --node-ip=192.168.56.12 \
    --flannel-iface=enp0s8 \
    --node-label=workload=general" sh -
```

Same two flags for the same two reasons.

If the join fails, the token lives in `/etc/systemd/system/k3s-agent.service.env`. Correct it
there and restart; a reinstall is not needed:

```bash
sudo systemctl stop k3s-agent
sudo tee /etc/systemd/system/k3s-agent.service.env >/dev/null <<'EOF'
K3S_TOKEN='<the token>'
K3S_URL='https://192.168.56.11:6443'
EOF
sudo systemctl daemon-reload
sudo systemctl restart --no-block k3s-agent
sudo journalctl -u k3s-agent -n 20 --no-pager
```

`--no-block` matters. `k3s-agent.service` is `Type=notify`, so `systemctl restart` blocks until
the service reports ready — and an agent with a bad token never does, so the terminal hangs.

## 5. Verify

```powershell
kubectl get nodes -o wide
kubectl get pods -A -o wide
```

Both nodes `Ready`, `INTERNAL-IP` of `.11` and `.12`. In `kube-system` expect `coredns`,
`local-path-provisioner` and `metrics-server`, and **no `traefik`, no `svclb`** — proof the two
disables took.

Then prove pod-to-pod traffic actually crosses nodes:

```powershell
kubectl create deployment web --image=nginx:alpine --replicas=2
kubectl rollout status deployment/web --timeout=120s
kubectl get pods -o wide
```

With one pod on each node, from one pod fetch the other's IP:

```powershell
$A = kubectl get pod -l app=web -o jsonpath="{.items[0].metadata.name}"
$B = kubectl get pod -l app=web -o jsonpath="{.items[1].status.podIP}"
kubectl exec $A -- wget -qO- --timeout=5 "http://$B" | Select-Object -First 3
```

Confirm on the agent's journal that the tunnel is built over the right interface:

```bash
sudo journalctl -u k3s-agent | grep "Received Subnet Event"
```

`PublicIP:` must be `192.168.56.11`, not `10.0.2.15`.

## Measured resource cost

```
zp-cp-1   2048 MB allocated   ~800 MB used (server + etcd)   ~1.1 GB available
zp-w-1    1536 MB allocated   ~357 MB used (agent)           ~1.1 GB available
```

Cluster workload capacity is roughly 2.2 GB.

## Network layout

| Network | CIDR | Notes |
| --- | --- | --- |
| Node (host-only) | 192.168.56.0/24 | Static. `.11`, `.12`, host at `.1` |
| Pod | 10.42.0.0/16 | Flannel allocates a **/24 per node**: 254 pods per node, 256 nodes max. Fixed at install |
| Service | 10.43.0.0/16 | Virtual. These addresses exist on no interface and in no route |
| CoreDNS | 10.43.0.10 | |

The pod-per-node ceiling is a capacity decision made at install time and changing it means
rebuilding the cluster. AWS solves the same problem the opposite way: the VPC CNI gives every pod
a real VPC IP, so density is capped by ENI limits per instance type and a busy cluster can
exhaust the subnet instead.

## Notes on what this cluster does differently

**Blocked traffic shows as "connection refused", not a timeout.** K3s bundles kube-router's
network policy controller, which REJECTs rather than DROPs. On Calico or Cilium the same
NetworkPolicy would time out. Do not use refused-versus-timeout alone to rule out a firewall
here — bisect the path instead and test the pod IP directly.

**NetworkPolicy works without Cilium.** Upstream flannel cannot enforce it; K3s' bundled
kube-router can. Cilium remains arguable on eBPF, L7 policy and Hubble grounds, not on "we have
no NetworkPolicy".

## Uninstall

```bash
/usr/local/bin/k3s-uninstall.sh          # server
/usr/local/bin/k3s-agent-uninstall.sh    # agent
```

Cleaner than restoring a snapshot when the goal is to reinstall with different flags.
