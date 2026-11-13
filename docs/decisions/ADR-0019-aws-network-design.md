# ADR-0019. The AWS network: address ranges, zones, and the price of getting out

**Status:** Accepted
**Decided:** 2026-11-10, built as Terraform 2026-11-13
**Related:** ADR-0006 (Kubernetes distribution, "a quorum of one"), ADR-0007 (lab node network), ADR-0017 (Terraform), ADR-0018 (state in S3)

## In plain language

This is the network the real product would run in on AWS. It is written as Terraform,
checked against a real AWS account with `terraform plan`, and **never built**. Planning
creates nothing and costs nothing.

Each environment gets its own fenced-off network. Inside it there are three kinds of room:
a thin public layer that faces the internet, a large private layer where the application
runs, and a walled-off layer for the database. Production is spread across three separate
buildings so that losing one does not take the product down.

## The shape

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

| | Production | Staging | Development |
| --- | --- | --- | --- |
| Address range | `10.20.0.0/16` | `10.30.0.0/16` | `10.40.0.0/16` |
| Availability zones | 3 | 2 | 2 |
| NAT gateways | 3 | 1 | 1 |
| Subnets | 9 | 6 | 6 |
| Resources planned | 31 | 20 | 20 |
| NAT cost per month, approximate | 99 USD | 33 USD | 33 USD |

Region `us-west-2`, because Kavira's customers are in US Pacific and Central time.

One Terraform module, `terraform/aws/modules/networking`, with five settings. The three
environments are the same module with different settings, so they can differ in size but
not in structure.

## Why each number is what it is

### Address ranges

**A VPC's range is chosen once and cannot be changed.** Growing one means building a new
network and migrating into it.

**A /16 each**, which is the largest AWS allows. The first attempt at this decision used
whole private blocks, a /8 and a /12, which AWS rejects outright. The three well-known
private ranges are pools to carve from, not three networks to hand out.

**All three from `10.x`, none overlapping.** Two networks with the same addresses can never
be joined, and these three will one day need to reach shared services.

**Not `192.168.x.x`**, because every home router uses it. An engineer connecting to staging
over a VPN from home would have two things claiming the same address.

**Not `10.0` or `10.1`**, because every tutorial uses them, which makes them the ranges most
likely to collide with a partner or an acquisition.

**`10.20`, `10.30`, `10.40`** rather than closer together, for room to grow beside each one
and because the pattern is easy to recognise during an incident.

### Subnet sizes are deliberately unequal

**Private subnets are /20, about 4,000 addresses each.** On EKS the AWS network plugin gives
every pod a real address from the subnet. This is different from the lab, where Flannel
gives pods addresses from a pretend network that exists only inside the cluster. A node
running thirty pods uses thirty-one addresses. Running out is the mistake that cannot be
fixed without rebuilding, so this tier is generous.

**Public and database subnets are /24, 256 addresses each.** A load balancer and a NAT
gateway in one, a handful of database instances in the other.

Production uses about a fifth of its range. The rest is room for tiers nobody has thought
of yet.

### Zones

**Two is the floor everywhere**, because an RDS database refuses to be created unless its
subnets span at least two zones, even when the database itself runs in one.

**Production has three, for two reasons.**

Quorum. Anything that needs a majority to keep working survives losing one of three and
does not survive losing one of two. ADR-0006 called the lab's single control plane "a
quorum of one", and on 2026-09-15 that became a 35 second outage.

Compute. With two zones, each must be able to carry the whole load alone, so six servers
of demand needs twelve. With three, losing one leaves two to share it, so the same demand
needs nine. **Three zones is more resilient and needs a quarter less compute.**

### NAT gateways, which are where the money goes

Things in private subnets cannot be reached from the internet, and cannot reach out
either, because replies have no way to find a private address. A NAT gateway is the
front desk of a hotel: it sends requests out under its own public address, remembers who
asked, and passes the reply back. Nothing outside can start a conversation through it.

**A NAT gateway costs about 33 USD a month plus a charge per gigabyte.** The EKS control
plane is about 73. Three gateways cost more than Kubernetes.

**Subnets are free and NAT gateways are not**, so the number of zones and the number of
gateways are separate decisions.

**Production pays for one per zone.** With a single gateway, losing its zone leaves the
pods in the other two unable to pull an image, call Stripe or send mail.

**Staging and development share one**, accepting that risk, because their downtime costs
far less than 33 USD a month per extra gateway.

### The database tier has no way out at all

Public subnets route to the internet gateway. Private subnets route to a NAT gateway.
**Database subnets have no route to the outside world.** A database never needs to start a
conversation with the internet, and the tightest rule is the one that does not exist.

## Consequences

### Positive

**This is the first place the project expresses real high availability rather than
simulating it.** Three virtual machines on one laptop teach scheduling and failover. Three
zones are three separate buildings. The difference this project has had to describe in
caveats since September is now written down as code.

**Environments cannot drift apart in structure**, because there is only one definition of
the structure.

**Impossible settings are refused early.** Three NAT gateways across two zones fails in
about a second with a plain sentence, before AWS is contacted.

### Negative

**None of this has ever been built.** A plan proves the configuration is valid and that AWS
would accept it. It does not prove traffic flows. That is a real limit and it is stated
here rather than implied away.

**Checks on the plan can pass while the plan is wrong.** The staging environment first
planned the expected 20 resources while still carrying development's address range. The
count was right and the content was not. No rule can know that a valid range belongs to
another environment, so reading the plan against the table above is part of the procedure.

**165 USD a month would go on NAT gateways before any data moves.** VPC endpoints, which let
some traffic bypass NAT entirely, are not designed yet and are the obvious next saving.

**No state storage is configured for these environments**, deliberately, because nothing
is applied. If they were ever built, each would need its own key in the state bucket.

## How this differs from the lab

| Lab | AWS design |
| --- | --- |
| One host-only network, `192.168.56.0/24` | A /16 per environment, split into nine or six subnets |
| Two virtual machines on one laptop | Two or three zones in separate buildings |
| Pods on a Flannel overlay, addresses invisible outside the cluster | Pods hold real VPC addresses |
| MetalLB hands out `192.168.56.21` | A load balancer in the public subnets |
| Nodes reach the internet through VirtualBox NAT, free | NAT gateways, about 33 USD a month each |
| ufw on each node | Route tables per tier, security groups to come |

## Revisit when

**The EKS layer is written**, which will need subnet tags for the load balancer controller
and will test whether /20 private subnets are the right size.

**VPC endpoints are designed**, because they change the NAT cost calculation more than the
gateway count does.

**Any environment is ever applied**, at which point state storage and a cost review come
first.
