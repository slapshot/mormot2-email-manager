# mORMot2 Email Manager

Independent durable email delivery component for Object Pascal and mORMot2. **EMAIL-01A1 core and SQLite gate PASS; full component qualification pending.**

The delivery core receives pre-rendered messages, delegates transport and credentials through ports, and processes durable claims. The optional SQLite adapter preserves fenced claim/finish/recovery and schema constraints. No renderer, tenant, GUI, SMTP dependency or worker pool in this initial candidate.

See [architecture and contracts](docs/architecture.md), [testing](docs/testing.md), [Italian README](README.it.md) and [license](LICENSE.md).

    export MORMOT_DIR=/path/to/official/pinned/mORMot2
    export FPC_BIN=/usr/local/bin/fpc
    bash scripts/gate.sh

Linux x86-64, FPC 3.2.5, mORMot2 18b2c4628cd520324a22d1b39a57f7cdd1c9d0ff, dynamic SQLite 3.54.1 for the qualification target. No network or operational database. Evidence build/evidence/EMAIL-01A1.tar.xz. No production-readiness claim.

[EMAIL-01A1 evidence](docs/evidence-EMAIL-01A1.md).
