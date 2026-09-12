# ADR-0008. Disable Windows virtualisation-based security to run VirtualBox on raw VT-x

**Status:** Accepted, with a stated security cost
**Decided:** 2026-08-31, after two unexplained guest hangs
**Recorded:** 2026-09-07, retroactively
**Referenced by:** `docs/runbooks/node-build.md`
**Related:** ADR-0005 (virtualisation platform)

## In plain language

This records turning off a Windows security feature, and accepting what that costs.

Virtual machines kept freezing with no explanation, and nothing inside them showed any
fault. The cause was underneath them: Windows was using the processor's virtualisation
hardware for its own protection feature, which left VirtualBox running in a slower
fallback mode that was unstable on this machine.

Turning that protection off fixed it. The cost is real. The feature exists to stop a
malicious driver tampering with the Windows kernel, and it is now gone. Turning it off
also removes several other Windows capabilities that depend on the same machinery.

That trade is accepted for this laptop only, because it holds nothing belonging to
anyone else. The record says plainly that it should be turned back on if that ever
changes.

## Context

Two guest hangs occurred during the first node builds, both with no useful evidence
inside the guest. The first was traced to the host sleeping while a VM ran: `VBox.log`
showed `offVirtualSync` at roughly 11,750 seconds and the timer subsystem reporting it
had given up. That one was fixed with `powercfg` sleep timeouts on both AC and battery.

The second hang had no such explanation. `journalctl -b -1` on the guest showed a
clean run up to the moment it stopped, with no kernel panic, no OOM, no filesystem
error. Nothing inside the guest had failed. The guest had simply stopped being
scheduled.

The cause was the layer underneath. Windows 11 ships with **virtualisation-based
security** enabled: Memory Integrity, also called HVCI, which is part of VBS. VBS runs
Windows itself inside a Hyper-V hypervisor. When that hypervisor owns the CPU's
virtualisation extensions, VirtualBox cannot use them directly. It falls back to
**NEM**, the Native Execution Manager, which runs guests through the Windows
Hypervisor Platform API instead of raw VT-x.

NEM works. It is also markedly slower, and on this hardware it produced guest hangs
that were unreproducible and left no evidence in the guest, which is the worst
possible failure mode: it looks like a Linux problem, and Linux is not the problem.

## Decision

Give VirtualBox direct access to the CPU's virtualisation extensions, by turning off
the Windows features that claim them.

1. Disable **Memory Integrity** in Windows Security, under Device Security, Core
   Isolation.
2. Set `bcdedit /set hypervisorlaunchtype off` and reboot.
3. Verify by inspecting the guest's `VBox.log` for the line
   `HM: HMR3Init: VT-x w/ nested paging and unrestricted guest execution hw support`.
   The presence of `HM:` rather than `NEM:` is the proof.

BitLocker protection was suspended before the `bcdedit` change, because modifying boot
configuration can trigger a recovery prompt, and re-enabled afterwards. The recovery
key was retrieved with `manage-bde -protectors -get C:` first, because it had not been
escrowed anywhere.

## Consequences

**Positive.** Guests run on raw VT-x with nested paging and unrestricted guest
execution. The unexplained hangs stopped. Guest performance improved substantially.
Diagnosis of future guest problems is no longer confounded by a hypervisor layer that
leaves no trace in the guest.

**Negative, and this is a genuine security reduction, not a formality.** Memory
Integrity uses hardware virtualisation to isolate a portion of the Windows kernel, so
that a malicious or vulnerable kernel-mode driver cannot modify code the kernel is
about to execute. Turning it off removes a real mitigation against a real class of
attack. On a machine used for anything sensitive, this trade would need a different
answer.

**Negative, in capability.** With `hypervisorlaunchtype` off, everything that depends
on the Windows hypervisor is unavailable: WSL2, Docker Desktop's default backend,
Windows Sandbox, and Windows Subsystem for Android. This is why kubectl runs natively
on Windows rather than inside WSL2, and it also removes WSL2 as a lab option
retroactively.

**Negative, in operational risk.** Boot configuration changes on a BitLocker-protected
volume can trigger a recovery prompt at the next boot. That was handled by suspending
protection first, but the fact that the recovery key was not escrowed anywhere before
this work began was itself a finding, and a bad one.

**Neutral.** The change is fully reversible with
`bcdedit /set hypervisorlaunchtype auto` and re-enabling Memory Integrity, at the cost
of a reboot.

## Alternatives considered

| Option | Why rejected |
| --- | --- |
| Accept NEM and live with it | The honest first choice, and it was tried. Rejected because it produced guest hangs with no evidence in the guest, which makes every subsequent Linux problem harder to diagnose. A lab whose failures cannot be attributed is not a teaching tool |
| Use Hyper-V directly instead of VirtualBox | Would sit on the same hypervisor rather than fighting it. Not available: Windows 11 Home does not ship Hyper-V Manager. See ADR-0005 |
| Move the lab into WSL2 with kind or k3d | Works with VBS enabled and keeps the security posture. Rejected in ADR-0005 on the grounds that containers sharing one kernel are not nodes |
| Buy or repurpose a second machine for the lab | Removes the conflict entirely and is the correct long-term answer. Rejected on cost, for now |

## Security position, stated plainly

This machine is a personal development laptop. It does not hold customer data,
production credentials, or anything belonging to an employer. BitLocker remains on and
was verified as `Protection Status: Protection On` after the work. Windows Defender
remains active. The residual risk is a kernel-mode driver exploit that HVCI would
otherwise have contained.

That risk is accepted **for this machine and this use only**. It is not a
recommendation, and it would be the wrong call on a work machine, a shared machine, or
any machine handling data belonging to someone else.

## How this changes on AWS

It does not exist on AWS. EC2 guests run on the Nitro hypervisor and the host's
security posture is Amazon's responsibility. The transferable content is not the
setting, it is the pattern: **an unexplained failure with no evidence at the layer you
are looking at usually means the problem is one layer down.** The guest had no
evidence because the guest was not at fault.

## Revisit when

1. The laptop is used for work that involves someone else's data or credentials.
   Re-enable immediately.
2. A dedicated lab machine is acquired, at which point this trade disappears.
3. Windows is upgraded to Pro and Hyper-V becomes an option, which changes the whole
   comparison.
4. VirtualBox ships a NEM implementation stable enough that the trade is unnecessary.
