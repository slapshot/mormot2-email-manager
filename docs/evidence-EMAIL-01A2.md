# EMAIL-01A2 qualification — PASS (2026-12-08)

Tested source 1f6771ede313c224ed9acb71c24c37cb80cfa082; FPC 3.2.5, mORMot2 18b2c4628cd520324a22d1b39a57f7cdd1c9d0ff, SMTP gitlink 3885b7762d47dac31295d4c5970d045732ca3371, Linux x86-64, SQLite 3.54.1. Private archive SHA-256 6196d21095dbc1b8454b0d5eaedafb013131d34599a3e77d8fb4ab76ff3deeda. EXIT=0.

119/119 native assertions, 795.92 ms. Validation 23, retry 17, durable transitions 28, rollback/reopen 9, immutable claim 18, wake/drain/stop 7, finish fault/recovery 6, endpoint classification 11. Native build 332,897 lines in 6.3 s, 51 upstream warnings and no warnings in component or test units. Four HeapTrc reports zero unfreed blocks. Core PPU closure unchanged (five component, three mORMot core units). Static preflight and renderer passed, gate log ANSI-free.

Scope: worker tests use synthetic transport and real SQLite; endpoint tests do not contact a relay. End-to-end TLS, actual process death, extended stress, independent review, consumer and integration remain open at this checkpoint.
