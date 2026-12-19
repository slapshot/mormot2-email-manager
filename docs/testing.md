# Qualification

A1 candidate: native validation/retry regressions and SQLite durable transitions, stale finish, rollback, reopen/recovery. Separate compiled core-only probe audits dependency closure. Native delivery processor fixture uses injected ports and verifies unchanged intent, accepted and uncertain outcomes. Dynamic SQLite version and source ID checked. HeapTrc for both programs. Renderer self-test verifies exit propagation and plain logs. No real relay. Later gates: worker lifecycle, production-compatible payload/profile adapter, concurrency and crash oracle, consumer, application integration and Debian. No PASS until evidence is reviewed.

A1 local gate PASS at the tested commit: [aggregate evidence](evidence-EMAIL-01A1.md). Subsequent milestones remain open.

[A2 qualification evidence](evidence-EMAIL-01A2.md). EMAIL-01B adds real loopback TLS, process death and stress; qualification pending.

## EMAIL-NATIVE-TEST-01 candidate (2026-12-19)

The operative qualification gates are now Python-free. Original Python scripts remain untouched as comparison oracles until the new gates are qualified locally. Production source, persisted schema, component pins and consumer target pin are unchanged.

- The original native unit/port suite must still report exactly 119 assertions.
- The standalone native oracle runner expects **237 assertions**, zero failed assertions and zero failed cases: console renderer (15), six independent stress runs (72), ten loopback TLS/recovery cases (144), and MIME oracle mutation regression (6).
- The independent consumer runner expects **37 assertions**, covering both raw HTML/implicit TLS and escaped Mustache/STARTTLS (31), plus the MIME oracle mutation regression (6).
- The peer uses a loopback-only ephemeral listener, FPC sockets and OpenSSL server primitives, not the SMTP client/compose units. The fixture CA is generated with the openssl executable. The parser is deliberately scoped to the single text/html MIME entity emitted by these fixtures, unfolds headers and independently decodes canonical Base64 using FPC; it is not a general MIME implementation.
- SQLite verification uses read-only independent SQL against the completed DB, with exact cardinalities, stable IDs, durable outcomes, timestamps, deadlines, FK and integrity checks. Recovery kills only the synthetic child, after the observed acceptance marker; a timeout is never accepted as SIGKILL. Each clean process has its own HeapTrc, including the runner.
- Shell static preflight preserves source namespace and dependency checks and validates the original suite result; syntax checks include consumer scripts. Renderer remains after tee and pipefail is retained.

Run on the pinned Linux toolchain:
```sh
bash scripts/gate.sh
bash scripts/consumer-gate.sh
```

Local qualification is pending. The remote authoring environment had no FPC; only shell syntax, source boundary scan and positive/negative summary parsing were executed there. Do not treat expected assertion counts or earlier December evidence as a PASS for this revision.
