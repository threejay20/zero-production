# ADR-0019. The AWS network

**Status:** Accepted
**Decided:** 2026-11-10, built as Terraform 2026-11-13
**Related:** ADR-0006 (Kubernetes distribution, "a quorum of one"), ADR-0007 (lab node network), ADR-0017 (Terraform), ADR-0018 (state in S3)

## Context

The product needs a network on AWS before anything can run in one. Each environment gets
its own fenced-off network with three tiers: a thin public layer facing the internet, a
large private layer for the application, and a walled-off layer for the database.

Written as Terraform, checked against a real AWS account with `terraform plan`, and never
built. Planning creates nothing and costs nothing.

```mermaid
flowchart TB
    internet((Internet))
    igw[Internet gateway<br/>free front door]
    internet --> igw

    subgraph vpc["Production VPC 10.20.0.0/16"]
        subgraph a["Zone us-west-2a"]
            pubA["public 10.20.48.0/24<br/>load balancer, NAT gateway"]
            privA["private 10.20.0.0/20<br/>EKS nodes and pods"]
            dbA["database 10.20.64.0/24"]
        end
        subgraph b["Zone us-west-2b"]
            pubB["public 10.20.49.0/24<br/>load balancer, NAT gateway"]
            privB["private 10.20.16.0/20<br/>EKS nodes and pods"]
            dbB["database 10.20.65.0/24"]
        end
        subgraph c["Zone us-west-2c"]
            pubC["public 10.20.50.0/24<br/>load balancer, NAT gateway"]
            privC["private 10.20.32.0/20<br/>EKS nodes and pods"]
            dbC["database 10.20.66.0/24"]
        end
    end

    igw --> pubA & pubB & pubC
    privA -->|outbound only| pubA
    privB -->|outbound only| pubB
    privC -->|outbound only| pubC
    privA --> dbA
    privB --> dbB
    privC --> dbC
```

## Decision

One module, `terraform/aws/modules/networking`, with five settings. The three environments
are the same module with different settings, so they differ in size but not in structure.
Region `us-west-2`, because Kavira's customers are in US Pacific and Central time.

| | Production | Staging | Development |
| --- | --- | --- | --- |
| Address range | `10.20.0.0/16` | `10.30.0.0/16` | `10.40.0.0/16` |
| Availability zones | 3 | 2 | 2 |
| NAT gateways | 3 | 1 | 1 |
| Subnets | 9 | 6 | 6 |
| Resources planned | 31 | 20 | 20 |
| NAT cost per month | 99 USD | 33 USD | 33 USD |

**A VPC's range cannot be changed**, so growing one means building a new network and
migrating into it. Each gets a /16, the largest AWS allows.

**Subnet sizes are deliberately unequal.** Private subnets are /20, about 4,000 addresses,
because on EKS the AWS network plugin gives every pod a real address from the subnet. A
node running thirty pods uses thirty-one addresses. This differs from the lab, where
Flannel gives pods addresses from a network that exists only inside the cluster. Running
out cannot be fixed without rebuilding, so this tier is generous. Public and database
subnets are /24. Production uses about a fifth of its range.

**Two zones is the floor everywhere**, because RDS refuses to create a database unless its
subnets span at least two zones, even when the database itself runs in one.

**Production has three**, for quorum and for compute. Anything needing a majority survives
losing one of three and does not survive losing one of two; ADR-0006 called the lab's
single control plane "a quorum of one" and on 2026-09-15 that became a 35 second outage.
And with two zones each must carry the whole load alone, so six servers of demand needs
twelve, while three zones needs nine. **Three zones is more resilient and needs a quarter
less compute.**

**Subnets are free and NAT gateways are not**, so zone count and gateway count are separate
decisions. A gateway costs about 33 USD a month plus a charge per gigabyte, against about
73 for the EKS control plane. Three gateways cost more than Kubernetes.

**Database subnets have no route out at all.** A database never starts a conversation with
the internet, and the tightest rule is the one that does not exist.

## Alternatives rejected

| Option | Why not |
| --- | --- |
| Whole private blocks, a /8 and a /12 | AWS rejects them outright. The well-known private ranges are pools to carve from, not networks to hand out |
| `192.168.x.x` | Every home router uses it, so an engineer on a VPN would have two things claiming one address |
| `10.0` or `10.1` | Every tutorial uses them, which makes them the most likely to collide with a partner or an acquisition |
| One NAT gateway in production | Losing its zone leaves pods in the other two unable to pull an image, call Stripe or send mail |
| Three NAT gateways in staging and development | Their downtime costs far less than 33 USD a month per extra gateway |

## Consequences

**This is the first place the project expresses real high availability rather than
simulating it.** Three virtual machines on one laptop reproduce scheduling and failover.
Three zones are three separate buildings. The difference this project has described in
caveats since September is now written as code.

**Environments cannot drift apart in structure**, because there is only one definition of
the structure.

**Impossible settings are refused early.** Three NAT gateways across two zones fails in
about a second with a plain sentence, before AWS is contacted.

**None of this has ever been built.** A plan proves AWS would accept the configuration. It
does not prove traffic flows.

**Checks on a plan can pass while the plan is wrong.** Staging first planned the expected
20 resources while still carrying development's address range. The count was right and the
content was not. No rule can know that a valid range belongs to another environment, so
reading the plan against the table above is part of the procedure.

**165 USD a month would go on NAT gateways before any data moves.** VPC endpoints, which
let some traffic bypass NAT entirely, are not designed yet and are the obvious next saving.

**No state storage is configured for these environments**, deliberately, because nothing is
applied. Each would need its own key in the state bucket.

## How this differs from the lab

| Lab | AWS design |
| --- | --- |
| One host-only network, `192.168.56.0/24` | A /16 per environment, split into nine or six subnets |
| Two virtual machines on one laptop | Two or three zones in separate buildings |
| Pods on a Flannel overlay, invisible outside the cluster | Pods hold real VPC addresses |
| MetalLB hands out `192.168.56.21` | A load balancer in the public subnets |
| Nodes reach the internet through VirtualBox NAT, free | NAT gateways, about 33 USD a month each |
| ufw on each node | Route tables per tier, security groups per service |

## Revisit when

The load balancer is designed, which needs subnet tags and will test whether /20 private
subnets are the right size.

VPC endpoints are designed, because they change the NAT cost calculation more than the
gateway count does.

Any environment is ever applied, at which point state storage and a cost review come first.
