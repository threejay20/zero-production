# ADR-0031: The message broker

Date: 2027-01-02

Status: Accepted

## Context

ShiftPilot resizes uploaded photographs. That work takes seconds, does not belong in the
request that triggers it, and must survive the worker being unavailable at the moment the
upload happens. The application code written on 2026-12-31 already assumes a broker: it
declares durable queues, publishes persistent messages, waits for publisher confirms and
routes failures to a dead letter exchange.

RabbitMQ 4.4 is the only series with community support that does not expire within weeks.
Support for 4.4 runs to 31 July 2027, for 4.3 to 31 January 2027, and every earlier series
has already ended.

The decision that mattered was not which broker, but how to run it. On 2026-12-31 the
CloudNativePG operator was measured consuming roughly twice its declared request on this
cluster, because the custom resource definitions and the objects that go with them are held
by the single K3s process that also holds the API server, the scheduler, the controller
manager and etcd. That cost is invisible to `kubectl top`, which reports pods only.

zp-w-1 had 322 MiB left to reserve at the time of this decision, with object storage, an
API and a worker still to deploy.

## Decision

Run RabbitMQ 4.4.2 as a StatefulSet written in this repository, pinned by tag and digest,
with configuration and the enabled plugin list supplied as two individually mounted files
from a ConfigMap, credentials from a sealed secret, a headless service for identity, a
ClusterIP service for the application, and a PodMonitor for metrics.

A StatefulSet rather than a Deployment because the broker's stored messages and its own node
identity live on one volume that exactly one process may hold. A Deployment's rolling update
starts the replacement before terminating the original, which would put two brokers on the
same files.

One node. The image's declared user is empty, meaning root, which the namespace refuses, so
the manifest selects the user and group numbered 999 that the image's own build creates, and
hands the volume to that group.

## Alternatives rejected

| Option | Why not |
| --- | --- |
| RabbitMQ Cluster Operator | The official and usual answer, and it earns its keep managing clustering, rolling upgrades across members and plugin configuration. A single node has no cluster to form and no failover to perform, so none of that applies, and it would be the second operator on a cluster where the first one's real cost was measured two days earlier |
| A community Helm chart | Less to write, and a StatefulSet maintained by somebody else. Its defaults still have to be read to know what is running, which is most of the work, and the best known publisher has been changing the terms of its free catalogue |
| Redis or another lightweight queue | Cheaper in memory, and the application would have to give up publisher confirms, dead letter routing and durable acknowledged delivery, all of which the worker's failure handling already depends on |
| Amazon SQS directly from the lab | No AWS account is attached to this cluster, and it would make the lab unable to run offline |
| The management web interface | Costs memory, and every question it answers about queues, consumers and connections can be asked from inside the pod with `rabbitmq-diagnostics`. Only the metrics plugin is enabled, which pulls in a web dispatcher and a metrics agent as dependencies but exposes no management port |

## Consequences

**The broker costs 120 MiB.** Measured settled on 2027-01-02 and confirmed twice: `kubectl
top` reported 120Mi and the broker's own resident memory metric reported 122.7 MiB. The
original request of 256Mi was cut to 160Mi as a direct result, which returned 96 MiB of
reservable space to zp-w-1.

**Metrics arrive without further work.** Prometheus found the PodMonitor and is storing
`rabbitmq_build_info`, which reports RabbitMQ 4.4.2 on Erlang 29.2.1. This is the first
component to benefit from the selector widened on 2026-12-31.

**A human now handles a credential again.** The database's operator generates its own
password and writes it where only the cluster can read it; nobody ever sees it. RabbitMQ has
no such mechanism, so a password was generated on the workstation, sealed through a pipe
without ever reaching a file, and committed. That difference is part of what an operator buys
and was accepted knowingly.

**Those credentials take effect on first start only.** RabbitMQ reads them when it creates
its internal database and never again. Changing the sealed secret later will not change the
password.

**The container's root filesystem is writable.** The image's start-up script generates
configuration into `/etc/rabbitmq` on every boot, which is why the image leaves that
directory world-writable. A read-only root filesystem would prevent it. Gap 76.

**Classic durable queues, not quorum queues.** A quorum queue needs at least three members to
mean anything. With one node, durability comes from the disk alone.

**SIMULATED, NOT REAL.** One broker, one node, one laptop. If this pod is lost, every message
not yet consumed waits on that one disk until it returns. There is no second broker, no
mirrored queue and no failover, and none of those can be claimed.

## How this maps to the production architecture

Amazon MQ runs RabbitMQ itself, across availability zones, with the broker process, its
patching and its failover managed by AWS. The StatefulSet, the volume, the probes and the
plugin list all disappear; what remains is a broker endpoint and a credential in Secrets
Manager. Amazon SQS is the cheaper and more common choice, and would instead remove the
broker concept entirely at the cost of rewriting the application's queue declarations, dead
letter routing and acknowledgement handling.

The single most important difference is not managed software. It is that a production broker
has members in more than one availability zone, which is the thing this lab cannot have at
all because there is one physical machine.

## Revisit when

A second worker node exists, at which point a second broker member becomes a question worth
asking and quorum queues become meaningful.

The queue depth during a load test shows the single node as a bottleneck.

The decision between Amazon MQ and SQS is made for the production design, which is still
open and is recorded as such.
