# mORMot2 Email Manager

Componente indipendente per la consegna durevole di email in Object Pascal e mORMot2. **EMAIL-01A1: gate core e SQLite PASS; qualificazione completa del componente ancora aperta.**

Il core riceve messaggi già renderizzati, delega trasporto e credenziali tramite contratti e processa claim durevoli. L'adapter SQLite opzionale preserva claim/finish/recovery e schema. Core indipendente da renderer, tenant, GUI e SMTP. Pool event-driven e adapter SMTP opzionali candidati A2. Inizializzare il submodule prima del gate.

[Architettura](docs/architecture.md) · [Test](docs/testing.md) · [Licenza](LICENSE.md) · [README EN](README.md). Avviare il gate come documentato nel README inglese. Nessuna qualifica di produzione.

[Evidenze EMAIL-01A1](docs/evidence-EMAIL-01A1.md).
