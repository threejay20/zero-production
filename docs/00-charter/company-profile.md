# Kavira Technologies, company profile

## The product: ShiftPilot

Workforce scheduling and time tracking for multi-location retail, hospitality and food-service businesses with 10 to 500 hourly employees.

Three surfaces:

* **Employee PWA.** Clock in, clock out, see my shifts, request swaps, submit availability. Used on cheap Android phones over spotty mobile data, often in a stockroom with one bar of signal.
* **Manager web app.** Build next week's schedule, approve swaps and time off, watch live labour cost against budget, fix bad punches.
* **Payroll export.** At the end of a pay period, produce a validated file for Gusto, ADP or QuickBooks.

Why this product was chosen for this project: it produces genuinely hard infrastructure problems rather than invented ones.

| Product characteristic | Infrastructure problem it creates |
| --- | --- |
| Everyone clocks in at the same minute | Extreme spiky traffic, autoscaling, capacity planning, thundering herd |
| A missed clock-in is a payroll dispute | A real, defensible availability target instead of an arbitrary number of nines |
| Photo and geofence on clock-in | Object storage, presigned uploads, storage cost curves |
| Payroll runs are long and must not double-pay | Queues, background workers, idempotency, exactly-once thinking |
| Many small tenants on shared infrastructure | Multi-tenancy, noisy neighbours, per-tenant isolation, blast radius |
| Wages, names, hours worked | PII, SOC 2, GDPR, audit trails, least privilege |
| Stores across many timezones | Correctness bugs that only appear at 02:00 on a DST boundary |

## Business model

* SaaS, **4.00 USD per active employee per month**, 10 employee minimum.
* Annual prepay at two months free. Roughly 40 percent of customers are annual.
* 14 day free trial, no card required.
* Payments through Stripe Checkout, hosted. **Card data never touches our systems.** This is a deliberate architectural decision to stay out of PCI DSS scope in v1.

## Funding and budget

* Closed a **6.0 M USD Seed** round in August 2026. Runway target 18 months.
* The lead investor has written **SOC 2 Type II by month 15** into the board deck, because it is the gate to mid-market deals.

Approved infrastructure budget:

| Period | Monthly cloud budget | Monthly tooling budget |
| --- | --- | --- |
| Today | 180 USD (one droplet) | 0 |
| Months 0 to 6 | 2,500 USD | 500 USD |
| Months 7 to 12 | 8,000 USD | 900 USD |
| Months 13 to 18 | 12,000 USD hard ceiling without a written business case | 1,500 USD |

Budget is a first-class design constraint in this project, not a footnote. A design that is technically excellent and costs 30,000 USD a month is a failed design.

## People, 19 today

| Function | Headcount | Notes |
| --- | --- | --- |
| CEO, Dana Whitfield | 1 | Ex-operator, ran 40 coffee shops. Not technical. Cares about churn and the SOC 2 gate. |
| CTO, Marcus Ilagan | 1 | Wrote the original prototype. Hired me. Knows the current setup is a liability. |
| VP Product, Priya Raman | 1 | Wants weekly releases. Currently gets one every three weeks because deploys are frightening. |
| Backend engineers | 3 | Python and FastAPI. Two are strong, one is junior. |
| Frontend engineers | 2 | React, TypeScript, PWA. |
| Mobile / PWA engineer | 1 | Offline-first clock-in is her problem. |
| Data engineer | 1 | Reporting and payroll export logic. |
| QA / full stack | 1 | Manual testing. No automated integration suite exists. |
| Design | 1 | |
| Support | 2 | They are the current monitoring system. Customers tell them when it is down. |
| Sales | 3 | |
| Finance / Ops | 1 | |
| **Me, Senior DevOps Engineer** | 1 | Employee #20. There is no platform team. There is me. |

## Customers today

* 22 paying accounts, all US, mostly Pacific and Central time.
* Roughly 3,400 active employees across those accounts.
* Largest account is a 180-employee restaurant group in Portland. Losing them is about 11 percent of revenue.
* Smallest is an 11-employee bakery.

## Traffic shape

This is the single most important operational fact about ShiftPilot.

```
requests/sec
   |
44 |            *                    *                    *
   |            *                    *                    *
   |            *                    *                    *
   |           ***                  ***                  ***
 4 |  _________***__________________***__________________***________
   +---------------------------------------------------------------
     00:00    06:45-07:15        14:45-15:15        22:45-23:15
```

* Baseline is roughly 4 requests per second.
* Shift boundaries produce an **11x spike lasting 6 to 10 minutes**, three times a day, per timezone.
* Monday 06:45 Pacific is the global peak of the week.
* Normal read to write ratio is about 8:1. During a clock-in burst it inverts to roughly 1:1, and every one of those writes is a durable financial record.
* Payroll export load is a different animal: low request rate, very long-running jobs, every second Sunday night.

## Growth projection

| Milestone | Active employees | Tenants | Peak req/s | New engineering pressure |
| --- | --- | --- | --- | --- |
| M0, today | 3.4 K | 22 | ~44 | Deploys are manual and scary. No monitoring at all. |
| M6 | 18 K | 120 | ~250 | Environments, CI/CD, real observability |
| M12 | 60 K | 400 | ~900 | Database scaling, caching, SOC 2 Type I, an on-call rotation |
| M18 | 150 K | 900 | ~2,500 | EU customers, data residency, multi-region questions, cost pressure |
| M24 | 300 K | 1,800 | ~5,000 | First enterprise deal: contractual 99.95 percent, SAML SSO, audit exports |

The company keeps moving during this project. New constraints will arrive without warning, the way they do in a real job.

## Where the infrastructure stands on my first day

This is what I was hired into.

* **One 8 GB DigitalOcean droplet** in NYC3, created by Marcus 14 months ago, named `ubuntu-s-4vcpu-8gb-nyc3-01`.
* Everything runs on it through `docker compose`: API, frontend, Postgres, Redis, and an nginx terminating TLS.
* **Deploy process:** SSH in as root, `git pull`, `docker compose up -d --build`. Takes 4 minutes. The site is down for about 40 seconds of it.
* **Backups:** a cron job runs `pg_dump` at 02:00 into `/root/backups`, on the same disk as the database. Nobody has ever tested a restore.
* **Secrets:** a `.env` file on the box. A copy lives in a shared 1Password note that six people can read. The Stripe live key is in both.
* **TLS:** certbot, renewed by hand. It has been renewed twice, both times after it had already expired.
* **DNS:** Namecheap, managed by whoever remembers the login.
* **Monitoring:** none. Support tickets are the alerting system.
* **Staging:** none. There is a `dev` branch that nobody deploys anywhere.
* **Access:** four people hold the root SSH key. One of them left the company in June.
* **Last incident:** 22 July, 4 hours 12 minutes of downtime during Monday morning clock-in. Root cause never determined. The disk had filled up. No postmortem was written.

Read that list again. It is not a joke setup, it is what an actual pre-Seed product genuinely looks like, and every single line of it is an assignment waiting to happen.
