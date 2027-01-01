# Life · OS 2.0 Personal Edition security and data boundaries

The personal edition has not undergone an independent security audit.

- **Local access.** The Mac agent connection is off by default. When enabled, [the server](App/AgentServer.swift) and [CLI transport](Sources/DaylineCore/LocalTransport.swift) use a Unix domain socket and check the operating-system user. The bridge does not listen on a network port. Any process running as that user can access all tasks and attachments through the bridge. There are no separate permissions per list or agent.
- **External tools.** An agent may send content to a model provider under its own settings. Review the tool before enabling access. Disabling the connection cannot recall data already read.
- **Storage.** Preview uses a local store. Cloud-enabled builds sync to the current Apple Account’s private CloudKit database. Share extensions exchange selected images through the App Group. Widget snapshots include list and task titles, identifiers and scheduling information.
- **Recovery.** Recently deleted tasks can be restored in Settings for 30 days. Event history and exported backups can still contain deleted content. A complete backup includes original images. Treat the entire file as private.

## Reporting a security issue

Use GitHub private vulnerability reporting if available. Otherwise, request a private contact channel in an issue without publishing sensitive details. Never attach task data, private images, provisioning profiles, keys or full environment dumps. See [Privacy](docs/privacy.md#english) and [Support](docs/support.md#english).
