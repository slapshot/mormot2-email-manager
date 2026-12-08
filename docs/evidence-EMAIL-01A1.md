# EMAIL-01A1 — standalone core and SQLite qualification

PASS, 2026-12-08. Tested commit 3f161e0574e40205ecad3bb9afeabc0acb03e1b4; mORMot2 18b2c4628cd520324a22d1b39a57f7cdd1c9d0ff, FPC 3.2.5, Linux x86-64, dynamic SQLite 3.54.1. Private archive SHA-256 f5cb0f7743252ef308f08ad390ced785dde9640cf87fe8d89c9452efbb7571c0. EXIT=0. Only aggregate evidence published.

- Core-only probe: 57,930 lines compiled in 1.1 s, CORE_SMOKE_OK. Exactly five component PPUs and mormot.core.base, mormot.core.os, mormot.core.unicode; no SQLite, network, ORM, SMTP, renderer or test framework closure.
- Native suite: 314,140 lines in 5.9 s. Profile validation 23, retry policy 17, durable transitions 28, reopen and finish rollback 9, immutable claim 18: 95/95 assertions in 67.16 ms.
- All four HeapTrc reports show zero unfreed blocks. Compiler warnings in upstream units (86 core build, 51 native build).
- SQLite version and source ID checks, static preflight and renderer self-test passed. Renderer preserves upstream exit 7; log contains no ANSI escapes.

Scope: A1 core and SQLite adapter only. No worker pool, real SMTP, production DB, independent review, multiprocess crash/stress qualification, Debian, consumer or product integration claimed. The runtime adapter, protected payload compatibility and product-specific template rendering remain subsequent work.
