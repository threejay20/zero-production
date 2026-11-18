# ADR-0008. Turning off a Windows security feature to make the lab stable

**Status:** Accepted, with a stated security cost
**Decided:** 2026-08-31, after two unexplained guest hangs
**Recorded:** 2026-09-07, retroactively
**Referenced by:** `docs/runbooks/node-build.md`
**Related:** ADR-0005 (virtualisation platform)

## Context

Virtual machines kept freezing with no explanation. The first hang was traced to the host
sleeping while a machine ran, fixed with `powercfg` timeouts on both AC and battery.

The second had no such explanation. `journalctl -b -1` on the guest showed a clean run up
to the moment it stopped: no kernel panic, no out-of-memory kill, no filesystem error.
**Nothing inside the guest had failed. The guest had simply stopped being scheduled.**

The cause was the layer underneath. Windows 11 ships with virtualisation-based security
enabled, which runs Windows itself inside a Hyper-V hypervisor. When that hypervisor owns
the processor's virtualisation hardware, VirtualBox cannot use it directly and falls back
to a slower mode called NEM. NEM works, and on this hardware it produced hangs that were
unreproducible and left no evidence in the guest, **which is the worst possible failure
mode: it looks like a Linux problem, and Linux is not the problem.**

## Decision

Give VirtualBox direct access to the processor's virtualisation hardware by turning off the
Windows features that claim it.

1. Disable Memory Integrity, under Windows Security, Device Security, Core Isolation.
2. Set `bcdedit /set hypervisorlaunchtype off` and reboot.
3. Verify in the guest's `VBox.log`: the line should begin `HM:` rather than `NEM:`, and
   read `VT-x w/ nested paging and unrestricted guest execution hw support`.

BitLocker protection was suspended before the `bcdedit` change, because modifying boot
configuration can trigger a recovery prompt, and re-enabled afterwards. The recovery key
was retrieved with `manage-bde -protectors -get C:` first, **because it had not been
escrowed anywhere**, which was itself a finding and a bad one.

## Alternatives rejected

| Option | Why not |
| --- | --- |
| Accept NEM and live with it | The honest first choice, and it was tried. Rejected because it produced hangs with no evidence in the guest, which makes every later Linux problem harder to diagnose. **An environment whose failures cannot be attributed is not usable for diagnosis** |
| Use Hyper-V instead of VirtualBox | Would sit on the same hypervisor rather than fighting it. Not available: Windows 11 Home does not ship it. See ADR-0005 |
| Move the lab into WSL2 with kind or k3d | Works with the security feature enabled and keeps the posture. Rejected in ADR-0005: containers sharing one kernel are not nodes |
| Buy or repurpose a second machine | Removes the conflict entirely and is the correct long-term answer. Rejected on cost, for now |

## Consequences

**The unexplained hangs stopped** and guest performance improved substantially. Diagnosis
of future guest problems is no longer confounded by a layer that leaves no trace.

**This is a genuine security reduction, not a formality.** Memory Integrity isolates part
of the Windows kernel so that a malicious or vulnerable driver cannot modify code the
kernel is about to execute. Turning it off removes a real mitigation against a real class
of attack.

**Several Windows capabilities go with it.** With the hypervisor off, WSL2, Docker
Desktop's default backend, Windows Sandbox and Windows Subsystem for Android are all
unavailable. This is why kubectl runs natively on Windows rather than inside WSL2, and it
removes WSL2 as a lab option retroactively.

**Fully reversible** with `bcdedit /set hypervisorlaunchtype auto` and re-enabling Memory
Integrity, at the cost of a reboot.

## Security position, stated plainly

This is a personal development laptop. It holds no customer data, production credentials,
or anything belonging to an employer. BitLocker remains on and was verified as protected
after the work, and Defender remains active. The residual risk is a kernel-mode driver
exploit that this feature would otherwise have contained.

**That risk is accepted for this machine and this use only.** It is not a recommendation,
and it would be the wrong call on a work machine, a shared machine, or any machine handling
data belonging to someone else.

## How this maps to the production architecture

It does not exist there. EC2 guests run on the Nitro hypervisor and the host's security
posture is Amazon's responsibility.

The pattern outlives the setting: **an unexplained failure with no evidence at the layer
you are looking at usually means the problem is one layer down.** The guest had no evidence
because the guest was not at fault.

## Revisit when

The laptop is used for work involving someone else's data or credentials. Re-enable
immediately.

A dedicated lab machine is acquired, at which point the trade disappears.

Windows is upgraded to Pro and Hyper-V becomes an option, which changes the whole
comparison.
