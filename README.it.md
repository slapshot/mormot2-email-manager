# mORMot2 Email Manager

Componente indipendente per la consegna durevole di email in Object Pascal e mORMot2. **Candidato EMAIL-01A1, non ancora qualificato.**

Il core riceve messaggi già renderizzati, delega trasporto e credenziali tramite contratti e processa claim durevoli. L'adapter SQLite opzionale preserva claim/finish/recovery e schema. Nessun renderer, tenant, GUI, dipendenza SMTP o pool worker nel primo candidato.

[Architettura](docs/architecture.md) · [Test](docs/testing.md) · [Licenza](LICENSE.md) · [README EN](README.md). Avviare il gate come documentato nel README inglese. Nessuna qualifica di produzione.
