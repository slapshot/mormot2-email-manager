# Independent consumer — EMAIL-01C

The generator creates a separate Git repository under a new directory, with a pinned Email Manager gitlink and its nested SMTP dependency. No private product source. The program uses a raw HTML template for one brand and TSynMustache for another. Both are rendered before durable enqueue; the fixture codec persists the final HTML and does not render during delivery. An independent loopback TLS/MIME/SQLite oracle checks the accepted messages and stable identity. Fixture-only plaintext codec and credentials must never be used in production.

Run from this repository: bash scripts/consumer-gate.sh (MORMOT_DIR and FPC_BIN as in the main gate). Temporary consumer removed after evidence archive; no extra persistent worktree.
