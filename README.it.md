# mORMot2 Email Manager

Componente indipendente per la consegna durevole di email in Object Pascal e mORMot2. **EMAIL-01A1: gate core e SQLite PASS; qualificazione completa del componente ancora aperta.**

Il core riceve messaggi già renderizzati, delega trasporto e credenziali tramite contratti e processa claim durevoli. L'adapter SQLite opzionale preserva claim/finish/recovery e schema. Core indipendente da renderer, tenant, GUI e SMTP. Pool event-driven e adapter SMTP opzionali: gate nativo A2 PASS. Inizializzare il submodule prima del gate.

[Architettura](docs/architecture.md) · [Test](docs/testing.md) · [Licenza](LICENSE.md) · [README EN](README.md). Avviare il gate come documentato nel README inglese. Nessuna qualifica di produzione.

[Evidenze EMAIL-01A1](docs/evidence-EMAIL-01A1.md).

[A2 qualification evidence](docs/evidence-EMAIL-01A2.md). EMAIL-01B adds real loopback TLS, process death and stress; qualification pending.

[EMAIL-01B runtime PASS](docs/evidence-EMAIL-01B.md). Consumer indipendente candidato: `bash scripts/consumer-gate.sh`.

[EMAIL-01C independent consumer PASS](docs/evidence-EMAIL-01C.md). Product integration and independent review pending.
