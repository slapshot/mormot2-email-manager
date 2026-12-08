# Architecture and contracts — EMAIL-01A1

Initial extraction, qualification pending. This is not a full email service yet.

- Application owns subject/body, branding, language, template selection, business event, authorization and atomic enqueue. Optional Mustache rendering is external. No mandatory template interface or dependency.
- Core: mormot.ext.email.core (profile/message validation and retry policy), delivery (one attempt and typed outcomes), outbox (ports and processor), identity and validation (bounded value helpers).
- Optional mormot.ext.email.outbox.sqlite: caller owns dedicated borrowed connection and schema migration. Append inside caller's transaction; claim and finish are fenced transactions. Terminal writer is a local transactional projection callback, never SMTP, network or external observers. Recovery marks interrupted attempts uncertain/intervention, never automatic replay. Store faults propagate; do not retry delivery because persistence failed.
- Core transport is injected; V1 profile is SMTP-shaped. Not a promise of arbitrary protocol compatibility. No SMTP adapter or worker pool in A1; these follow in subsequent increments.
- V1 message contains Recipient, Subject, Html. Subject 45 bytes, validation body 65536 bytes, opaque envelope 47..16430 bytes. Payload codec must enforce its own effective capacity before commit. No plain-text field or attachments yet. Persist protected final content and stable message ID, original UTC, recipient and profile revision. Never render again on retry.
- Preserve DDL and persisted enum ordinals; 5 attempts, 60/300/900/3600 s delays, retry only on proven not accepted. No exactly-once or mailbox-delivery promise. Accepted is relay acceptance.
- Ownership: processor owns delivery service and retains interfaces; shared ports must be thread-safe; processor per worker. SQLite adapter serializes its borrowed dedicated connection; caller releases adapter before closing DB.

```mermaid
classDiagram
  TMailDeliveryProcessor *-- TEmailDeliveryService
  TMailDeliveryProcessor --> IMailOutboxStore
  TMailDeliveryProcessor --> IMailQueueProfileReader
  TMailDeliveryProcessor --> IMailQueuePayloadCodec
  TMailDeliveryProcessor --> IMailQueueClock
  TEmailDeliveryService --> IEmailTransport
  TEmailDeliveryService --> IMailCredentialReader
  IMailOutboxStore <|.. TSqliteMailOutbox
```

See source for actual declarations. No application-specific administration or template factory in core.

A1 local gate PASS at the tested commit: [aggregate evidence](evidence-EMAIL-01A1.md). Subsequent milestones remain open.

[A2 qualification evidence](evidence-EMAIL-01A2.md). EMAIL-01B adds real loopback TLS, process death and stress; qualification pending.
