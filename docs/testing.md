# Qualification

A1 candidate: native validation/retry regressions and SQLite durable transitions, stale finish, rollback, reopen/recovery. Separate compiled core-only probe audits dependency closure. Native delivery processor fixture uses injected ports and verifies unchanged intent, accepted and uncertain outcomes. Dynamic SQLite version and source ID checked. HeapTrc for both programs. Renderer self-test verifies exit propagation and plain logs. No real relay. Later gates: worker lifecycle, production-compatible payload/profile adapter, concurrency and crash oracle, consumer, application integration and Debian. No PASS until evidence is reviewed.

A1 local gate PASS at the tested commit: [aggregate evidence](evidence-EMAIL-01A1.md). Subsequent milestones remain open.

[A2 qualification evidence](evidence-EMAIL-01A2.md). EMAIL-01B adds real loopback TLS, process death and stress; qualification pending.

## Native oracle migration (candidate)

The gate now runs the console renderer and six 512-item worker stress scenarios through an independent native `TSynTestsLogged` suite. It uses `TExternalProcess` without output callbacks, per-child HeapTrc evidence, explicit workload counts and read-only SQL. The static source scan and native summary validation use shell tools. The pre-existing Python TLS/crash and consumer oracles remain in the gate until their native replacements are qualified. The original Python stress path remains available for comparison. No qualification is claimed before compiling and running on the pinned toolchain.
