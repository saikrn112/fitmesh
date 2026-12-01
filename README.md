# Parentscap

Parentscap is a proposed private family dashboard for step counts, sleep, and the freshness of wearable data. The first integration targets one consenting Fitbit user and the Google Health API; Samsung support is a later provider. This repository currently contains design documents only, not an application.

Start with [product and experience](docs/product-design.md), then review the [architecture](docs/architecture.md), [security and operations](docs/security-operations.md), and [implementation and review plan](docs/implementation-plan.md).

All implementation decisions are proposals for review. The first release is gated on a real-account Google Health API feasibility test, especially long-lived authorization and available data. Do not put actual health data, credentials, or tokens in the repository.
