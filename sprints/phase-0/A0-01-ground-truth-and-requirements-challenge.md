# A0-01. Ground truth and requirements challenge

**Phase:** 0, Requirements
**Assigned:** 2026-08-27
**Estimated effort:** 3 to 4 hours
**Blocks:** ADR-0005, ADR-0003, and all of Phase 2

---

## Situation

You started at Kavira Technologies eight days ago. Marcus, the CTO, gave you the SSH key to the production droplet, a Notion page with three broken links, and an open calendar.

You have spent the week reading code, listening to support calls and writing the charter that now sits in `docs/00-charter/`. Yesterday you sent Marcus and Dana a draft of the requirements. Marcus replied at 23:40 with four words: *"Some of this is wrong."* He did not say which parts.

Meanwhile, Priya has stopped you twice in the kitchen to ask when she can have a staging environment, and Dana has forwarded you a customer security questionnaire from a 240-employee prospect that Sales needs answered by Tuesday.

You also have a plan for the homelab that is going to become the company's dev and staging platform. That plan currently rests on a set of assumptions about your laptop that you have not actually checked.

## Business impact

Three things are true at once:

1. **The company is one bad day from a data-loss event.** The only database backup lives on the same disk as the database, and no one has ever restored it. If that disk fails on a Monday morning, Kavira loses customer time-punch data, which is wage records, which is a legal problem and not merely an outage.
2. **Every day without staging costs release velocity.** Priya's roadmap assumes weekly shipping. The team ships every three weeks because deploys are frightening.
3. **Requirements written on wrong assumptions become architecture written on wrong assumptions.** Anything wrong in the charter gets 30 sprints of compound interest.

## Objective

Two parts. Both matter. Do not skip Part B because Part A is more fun.

### Part A. Establish ground truth about the machine

I wrote a resource budget in `docs/01-architecture/architecture-and-budget.md` based on assumptions. A senior engineer validates assumptions before designing on top of them. Find out what is actually true.

Determine, and record with the command or method you used:

1. Exact Windows edition and build. Home, Pro, or something else.
2. Whether hardware virtualisation (VT-x) is enabled in firmware, not merely supported by the CPU.
3. Whether the Virtual Machine Platform and Windows Hypervisor Platform features are currently enabled.
4. Whether WSL2 is installed, which version, and which distributions exist.
5. Whether Hyper-V is present and usable, or absent because of the edition.
6. Total physical RAM, and RAM actually in use at a normal working idle: browser open, VS Code open, whatever you really keep running.
7. Logical processor count and core layout.
8. Free space on C:, and whether there is a second volume.
9. Whether any hypervisor or container runtime is already installed (VirtualBox, VMware, Docker Desktop, Podman).
10. Whether anything already listens on ports 80, 443, 6443, 8080 or 5432 on the host.

Then answer the question that matters: **how much RAM can this machine actually give a lab without becoming unpleasant to use?** Not the theoretical number. The number you would be willing to live with every day for six months.

### Part B. Challenge the charter

You are not a junior engineer receiving requirements. You are the person accountable for them. Marcus is right that some of it is wrong; my job was to write a first draft, yours is to find its faults.

Read `docs/00-charter/requirements.md` and `docs/00-charter/company-profile.md`, then produce:

1. **At least three requirements that are wrong, unmeasurable, contradictory or missing.** For each, say which it is, why, and what you would replace it with. Quote the requirement ID.
2. **Answers to these six questions.** Short, direct, and reasoned. "Best practice" is not an accepted answer to any of them.

   * **Q1.** AR-1 sets the clock-in API at 99.9 percent. That is 43 minutes and 12 seconds of downtime per month. Is that the right target for this business? Argue for a different number if you think there is one, and say what it would cost to hold it.
   * **Q2.** DEV-3 promises every pull request an isolated preview environment by M9. What does that actually require, and roughly what does it cost per month on AWS at M9 scale? Should it survive contact with BR-5?
   * **Q3.** Three environments cost roughly three times one environment. Dana will ask why. Answer her in four sentences, with no jargon, in a way that a person who ran 40 coffee shops will find persuasive.
   * **Q4.** You have exactly one week and one engineer, which is you. Of everything wrong in the "first day" list in the company profile, **what do you fix first, and what do you deliberately leave broken?** Rank your top three and justify the ordering. This is the whole assignment in one question.
   * **Q5.** SEC-6 forbids standing production database access for humans. The junior backend engineer will need to debug a production data issue within a month. What is your actual mechanism, and what does it cost you in incident response time at 03:00?
   * **Q6.** Name one requirement in the charter that you believe is over-engineered for a 19 person company at M0, and make the case for cutting or deferring it. Being able to say no is a senior skill and I want to see you use it.

3. **One thing you would tell Marcus this week that he does not want to hear.** One paragraph. Written as you would actually send it.

## Constraints

* Do not install anything. Not VMware, not WSL, not Docker. Part A is read-only reconnaissance.
* Do not write any Terraform, Kubernetes manifests, or Ansible.
* Do not change anything on the fictional production droplet.
* Work within the real budget: 2,500 USD per month cloud, 500 USD per month tooling, for months 0 to 6.
* Assume you cannot hire anyone for at least six months.

## Acceptance criteria

* [ ] All ten items in Part A answered with the command or method used, not just the value.
* [ ] A stated, defended figure for usable lab RAM on your actual machine.
* [ ] A clear statement of whether my recommended virtualisation stack survives contact with your machine, or what has to change.
* [ ] At least three specific requirement defects identified by ID, with proposed replacements.
* [ ] All six questions answered with reasoning, not assertions.
* [ ] Q4's ranking is defended on business impact and blast radius, not on what is most interesting to build.
* [ ] The message to Marcus is written in plain language a CTO would actually read.
* [ ] No answer relies on the phrase "best practice", "industry standard" or "it's more secure".

## Skills being tested

* Validating assumptions before designing on them, which is the single behaviour that most separates senior from mid-level.
* Requirements analysis, and the ability to tell a measurable requirement from a wish.
* Reasoning about availability targets in terms of business consequence and cost, not in terms of nines.
* Prioritisation under severe resource constraint.
* Blast-radius thinking.
* Saying no, with a reason.
* Communicating technical risk to a non-technical executive.
* Windows and Linux systems reconnaissance.

## Starting information

Everything you have is in this repository:

* `docs/00-charter/company-profile.md`
* `docs/00-charter/requirements.md`
* `docs/01-architecture/architecture-and-budget.md`
* `docs/01-architecture/technology-and-kubernetes.md`
* `docs/00-charter/roadmap-and-repo.md`

Plus what a real engineer would have in week one: the ability to run commands on your own laptop, and the knowledge that the last incident was 4 hours 12 minutes on 22 July with no postmortem.

You will not be given the answers. Post your work and I will review it, challenge the reasoning, and tell you where you are wrong and why. Where you are right, we write the ADR and move to Phase 1.
