# Update 8C — the owner's decision (one decision, two commands)

**The decision:** approve D6-SEC v4.2 (Candidate C1), exactly as packaged at the Update 8C commit
(`git log -1 -- docs/gates/P6-U8B/package-manifest.md`). Approving it authorizes these, run by you:
1. its installation;
2. the attended D-11 qualification, including the authorized policy-loss fault, which only the disposable D-11
   capsules are exposed to;
3. one deliberate reboot;
4. the post-reboot resume.

**Recommendation: approve.** The Planner recommended v4.2 in Update 8B, subject to the residuals below and the exact
reviewed package. Every engineering prerequisite is now in place:
- R1 (HIGH, the deployed Supervisor never attested) is fixed and independently reviewed (`review-findings.md`);
- the qualification is one lifecycle with one record;
- the evidence seals verify.

## 1. What changes on the host

The installation is the same as the Update 8B decision packet (`docs/gates/P6-U8B/decision-packet.md` §2), with two
differences in the package's content:
- the installed runtime release includes the S8 control-port allocation (a lock, records only, one holder per port);
- the attestation refuses translation rules on, or to, loopback (S5).

The rules file, the enforcement configuration's table and the LaunchDaemons are unchanged from the 8B candidate.

These are not changed:
- pf's main ruleset, options, enable state and lo0 filtering;
- Apple's and InternetSharing's anchors;
- the sudoers rule;
- your VMs, containers and Brigid capsules.

## 2. What you accept (the residuals)

From Update 8B, unchanged:
- **The control-port range.** uid 401 can reach `127.0.0.1:47400–47431`. Keep that range free of your own services.
  The runtime's checks make a collision fail closed, but nothing makes the range exclusive to the runtime.
- **The reply rule.** It passes ACK-bearing packets from the range. It never passes a connection's first SYN.
- **Trust on first use.** The guest's host key is trusted at first contact.
- **ICMP and host-mediated DNS** (D6-SEC-3 b, D6-SEC-4).
- **Policy-loss exposure.** About 30 s plus 15 s, measured, not prevented (V11, V11m).

New in this increment, stated precisely in `residuals.md`:
- **R7.** A boundary guest runs before, and between, admissions. Code that an earlier run left in a persistent
  capsule can use the uid-401 network at any time, including during a loss window. Admission bounds only new work.
  Prefer disposable capsules for unattended work.
- **R5.** The live (provider) role-run gate is the same admission function, but no model-free fixture can exercise it.
- **Unanswered attestations.** An unanswered attestation holds the Supervisor for up to about 15 s per check. This
  fails closed, but slowly.
- **The owner account is the trust root.** It holds the runner key, and so can answer for the helper. The boundary
  confines the capsule user, not your account.

## 3. The commands

```sh
scripts/capsule/d6-sec-qualify start      # stops Lockstep, builds, prepares, installs, D-11, two questions
#   reboot only when its NEXT line says so
scripts/capsule/d6-sec-qualify resume     # proves the reboot, post-reboot checks, the final verdict
```

`docs/gates/P6-U8C/operator-procedure.md` has the details, the sudo prompts you will see, and what to do if anything
stops.

## 4. If you decline

Nothing changes:
- the installed v4.1 policy stays fail-closed and attesting PASS;
- boundary capsules stay unusable;
- the Supervisor fix (R1) is inert until a version 2 capsule configuration exists.

Caesura stays blocked.
