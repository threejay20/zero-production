# Requirements, Phase 0

Every requirement has an ID. Architecture Decision Records must cite the requirement IDs they satisfy. If a component in this platform cannot be traced to a requirement, it does not get built. That rule is what stops a portfolio project from turning into a technology zoo.

Notation: **MUST** is non-negotiable, **SHOULD** is expected unless there is a written reason, **MAY** is optional.

---

## 1. Business requirements (BR)

| ID | Requirement | Driver |
| --- | --- | --- |
| BR-1 | Ship to production at least weekly by M6, and daily by M12, without downtime | Priya cannot sell a roadmap she cannot ship |
| BR-2 | A production deploy MUST be revertible in under 10 minutes by any engineer, not only by me | Bus factor of one is the company's largest operational risk today |
| BR-3 | Reach SOC 2 Type I readiness by M9 and Type II by M15 | Board commitment, gates mid-market revenue |
| BR-4 | Support EU and UK customers by M15 without re-architecting | Sales already has three UK leads |
| BR-5 | Keep infrastructure spend inside the approved budget, reported monthly with per-environment attribution | 18 month runway |
| BR-6 | Onboard a second platform engineer in under two weeks when we hire one | Everything must be documented and reproducible, not in my head |
| BR-7 | Answer a customer security questionnaire in under 3 business days | Currently takes two weeks and blocks deals |

## 2. Technical requirements (TR)

| ID | Requirement |
| --- | --- |
| TR-1 | All infrastructure MUST be defined as code and reproducible from an empty account or an empty laptop |
| TR-2 | Three isolated environments MUST exist: dev, staging, production, with separate credentials and separate data |
| TR-3 | Application workloads MUST run on Kubernetes; the same manifests and charts MUST deploy to every environment with only values differing |
| TR-4 | Container images MUST be built once and promoted by immutable digest through environments. Never rebuilt per environment |
| TR-5 | Production state changes MUST arrive through Git. Manual `kubectl apply` to production MUST be an auditable exception, not the norm |
| TR-6 | The platform MUST expose metrics, logs and traces correlated by a request ID |
| TR-7 | The relational database MUST be a managed service in AWS and MUST NOT run in the same failure domain as the application in production |
| TR-8 | DNS, TLS certificates and their renewal MUST be automated with zero human steps |
| TR-9 | Every deployable artifact MUST carry provenance: git SHA, build time, builder identity |
| TR-10 | Infrastructure state MUST be stored remotely with locking, versioning and encryption |

## 3. Non-functional requirements (NFR)

| ID | Requirement | Measured how |
| --- | --- | --- |
| NFR-1 | Clock-in / clock-out API p95 under 300 ms, p99 under 800 ms, measured at the load balancer | Prometheus histogram, `histogram_quantile` on the ingress |
| NFR-2 | Schedule view p95 under 1.0 s including database time | Server-side timing, corroborated by RUM |
| NFR-3 | Payroll export for 500 employees completes in under 90 s | Job duration metric |
| NFR-4 | The platform MUST absorb a 12x traffic spike within 90 seconds without shedding requests | Load test at every release candidate |
| NFR-5 | PWA first contentful paint under 2.0 s on a simulated 4G connection | Lighthouse in CI |
| NFR-6 | A deploy MUST cause zero failed requests | Synthetic probe running through the deploy |
| NFR-7 | Time to first alert on a Tier 1 outage MUST be under 60 s, and the alert MUST reach a human, not a dashboard | Deliberate fault injection, quarterly |

## 4. Availability requirements (AR)

Service tiers, because "the whole product must be up" is not an engineering requirement, it is a wish.

| ID | Service | Tier | Target now | Target M18 | Monthly error budget at target now |
| --- | --- | --- | --- | --- | --- |
| AR-1 | Clock in / clock out API | 1 | 99.9 % | 99.95 % | 43 m 12 s |
| AR-2 | Manager scheduling app | 2 | 99.5 % | 99.9 % | 3 h 36 m |
| AR-3 | Reporting and payroll export | 3 | 99.0 % | 99.5 % | 7 h 18 m |
| AR-4 | Marketing site and docs | 4 | best effort | 99.0 % | not tracked |

| ID | Requirement |
| --- | --- |
| AR-5 | Availability MUST be measured from the customer's side, by synthetic probes from outside our network, not by pod readiness |
| AR-6 | The error budget MUST govern release behaviour: budget exhausted means feature releases pause and reliability work takes the sprint |
| AR-7 | Tier 1 MUST degrade gracefully. If scheduling is down, clock-in still works, buffering to a queue if necessary |
| AR-8 | Planned maintenance MUST NOT be scheduled inside any tenant's shift-boundary window |

**Reality check for the homelab:** none of AR-1 through AR-4 can be truthfully met on one laptop. We implement the *mechanisms* (probes, error budgets, graceful degradation, burn-rate alerts) and we measure them, but the numbers we produce describe a single-host system, not a highly available one.

## 5. Scalability requirements (SR)

| ID | Requirement |
| --- | --- |
| SR-1 | Stateless services MUST scale horizontally on CPU and on a request-rate custom metric, not on CPU alone. Clock-in bursts are I/O bound, so CPU lags the spike |
| SR-2 | Scale-out MUST complete inside 90 s from spike detection to serving traffic (NFR-4). This constrains image size, startup time and probe configuration |
| SR-3 | The system SHOULD pre-scale on a schedule ahead of known shift boundaries, because reactive autoscaling always arrives late to a 6 minute spike |
| SR-4 | The database MUST support read replicas by M12 and connection pooling from day one |
| SR-5 | No component may require a full redeploy to add capacity |
| SR-6 | Capacity headroom MUST be at least 30 % at forecast peak, reviewed monthly |

## 6. Security requirements (SEC)

| ID | Requirement |
| --- | --- |
| SEC-1 | No long-lived cloud credentials anywhere. CI authenticates to AWS by OIDC federation. Workloads use IAM Roles for Service Accounts |
| SEC-2 | No secret in Git, ever. Enforced by a pre-commit hook and a CI secret scan that fails the build |
| SEC-3 | Secrets live in a dedicated secret store, are versioned, rotatable, and every read is audited |
| SEC-4 | TLS 1.2 minimum in transit everywhere, including between internal services by M12. Encryption at rest on every volume, database and bucket |
| SEC-5 | Least privilege for humans and machines. No shared accounts. MFA mandatory. Access reviewed quarterly |
| SEC-6 | Production database access by a human MUST be time-bound, justified, and logged. Standing production access is prohibited |
| SEC-7 | Network default-deny inside the cluster. A pod may only talk to what it has been explicitly allowed to talk to |
| SEC-8 | Containers MUST run as non-root, with a read-only root filesystem and all capabilities dropped, unless an exception is recorded |
| SEC-9 | Images MUST be scanned at build and continuously in the registry. Vulnerability SLA: critical 7 days, high 30 days, medium 90 days |
| SEC-10 | IaC MUST be statically scanned on every pull request |
| SEC-11 | Kubernetes API audit logging MUST be on and shipped off-cluster |
| SEC-12 | The blast radius of any single compromised credential MUST be documented before that credential is created |

## 7. Disaster recovery requirements (DR)

RPO is how much data we can afford to lose. RTO is how long we can afford to be down. They are business decisions, not technical ones, and I will make Dana and Marcus sign them.

| ID | Data class | RPO | RTO | Why |
| --- | --- | --- | --- | --- |
| DR-1 | Time punches | 5 min | 1 h | Lost punches become payroll disputes and legal exposure |
| DR-2 | Schedules and tenant configuration | 1 h | 4 h | Painful but reconstructible from a manager's memory |
| DR-3 | Clock-in photos in object storage | 24 h | 24 h | Evidentiary, rarely read |
| DR-4 | Reporting and analytics data | 24 h | 48 h | Fully derivable from source data |
| DR-5 | Infrastructure state and configuration | 0 | 2 h | It is all in Git; the risk is state files, not code |

| ID | Requirement |
| --- | --- |
| DR-6 | Backups MUST be stored in a different failure domain from the primary, and MUST be immutable for their retention period |
| DR-7 | A restore MUST be tested at least quarterly, timed, and documented. **An untested backup is not a backup, it is a hope** |
| DR-8 | Full loss of the primary AWS region MUST be recoverable within 8 h by M18. Pilot light, not warm standby, because of BR-5 |
| DR-9 | Every runbook MUST be executable by someone who is not me, at 03:00, without asking me anything |

## 8. Compliance requirements (COMP)

| ID | Requirement |
| --- | --- |
| COMP-1 | SOC 2 Type I readiness by M9, Type II by M15. Controls implemented as automation and evidence, not as a spreadsheet |
| COMP-2 | Evidence MUST be produced automatically: access reviews, change management, vulnerability management, backup tests |
| COMP-3 | GDPR by M15: lawful basis, data subject access and erasure, a processor register, EU data residency assessed |
| COMP-4 | Stay out of PCI DSS scope. Any design that lets card data enter our systems is rejected on arrival |
| COMP-5 | No HIPAA in v1. We decline clinic prospects until there is a deliberate decision to enter that market |
| COMP-6 | Data retention: time punches 7 years (US wage and hour law), application logs 30 days hot and 1 year cold, audit logs 1 year minimum |

## 9. Developer requirements (DEV)

The platform's users are the eight engineers. If they route around it, it failed.

| ID | Requirement |
| --- | --- |
| DEV-1 | A new engineer MUST get a running local environment in under 30 minutes with one documented command |
| DEV-2 | Pull request feedback (lint, tests, security scan, build) MUST complete in under 10 minutes |
| DEV-3 | Every pull request MUST get an isolated preview environment by M9 |
| DEV-4 | Developers MUST be able to read their own service's logs, metrics and traces without asking me and without production write access |
| DEV-5 | Deploying to dev MUST require no approval. Staging is automatic on merge. Production requires one human approval |
| DEV-6 | The platform MUST be self-service. My ticket queue is a design smell |

## 10. Operations requirements (OPS)

| ID | Requirement |
| --- | --- |
| OPS-1 | Every alert MUST be actionable and MUST link to a runbook. An alert with no runbook gets deleted |
| OPS-2 | Alert on symptoms customers feel, not on causes. High CPU is not an alert; failing clock-ins is |
| OPS-3 | Every Sev1 and Sev2 gets a blameless postmortem within 5 business days, with tracked action items |
| OPS-4 | An on-call rotation starts at M12, when there are enough engineers to make it humane. Before then, escalation is documented and it is me |
| OPS-5 | All changes MUST be attributable: who, what, when, why, and how to undo it |
| OPS-6 | Toil MUST be measured. Any manual task done more than twice a month is a candidate for automation, with the decision recorded |

---

## What I am explicitly NOT responsible for

Scope discipline is a senior skill. Saying yes to all of this is how one person fails at all of it.

* Application feature code, database schema design, and query optimisation. I advise, I do not own.
* Product analytics and the business intelligence stack.
* Corporate IT: laptops, Google Workspace, the VPN for the office.
* Frontend performance beyond providing the measurement.
* Being the permanent human runbook. Anything I do twice gets automated or documented.

## What I own on day one, in priority order

1. Stop the bleeding. The company is one disk-full away from losing customer data with no tested restore.
2. Make deploys boring.
3. Make the system observable, so incidents are diagnosed instead of guessed at.
4. Build the platform properly, as code, in environments.
5. Prove it can be recovered.
