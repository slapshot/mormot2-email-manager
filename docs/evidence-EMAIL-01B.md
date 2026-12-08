# EMAIL-01B — runtime qualification PASS (2026-12-08)

Tested source 7e5639b3b9f46742efcd61d48970192d6690c170; FPC 3.2.5 / mORMot2 18b2c4628cd520324a22d1b39a57f7cdd1c9d0ff / SQLite 3.54.1 / SMTP Native 3885b7762d47dac31295d4c5970d045732ca3371. Private archive SHA-256 4c3d98d50c3aa4d7da4eea25a4180b22b0f3c778170ca59ae1a2b827e37c5ba6. EXIT=0; raw logs not published.

119/119 native assertions, 813.81 ms. Ten loopback TLS scenarios: accepted, rejected, retry, uncertain and SIGKILL after 250 for both implicit and STARTTLS. Both recoveries made zero transport calls. Six WAL stress workloads, 512 unique accepted jobs each, journal and integrity oracle PASS. Elapsed ms: one worker 2485/2561, four 1889/2025, eight 2092/2041. Throughput by mean elapsed: 202.9, 261.6, 247.8 jobs/s respectively; synthetic transport, not production SMTP throughput. Twenty clean-process HeapTrc reports show zero unfreed blocks; two SIGKILL processes excluded. ANSI-free gate log. Runtime fixture build 247789 lines in 4.9 s. No operational database or external relay.

Scope limitations: synthetic codec, one relay fixture, not a general production or security certification. Independent review, Debian, independent consumer and product integration remain open.
