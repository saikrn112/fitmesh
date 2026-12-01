# FitMesh

Private fitness monitoring and management for a trusted circle of family or friends. Phase 1: one consenting participant (Mom), Fitbit Inspire 3, Android Health Connect collector, Firebase and a mobile-friendly dashboard for the operator. No participant FitMesh login, pairing code or dedicated backend server.

The same app should enroll a second phone (Dad) without code changes. Future releases add individual exercise plans, completion tracking and fitness analytics; independent family deployments are a portability goal, not MVP scope.

An early Android collector exists under `android/`; the dashboard is not built yet. Read [product](docs/product-design.md), [architecture](docs/architecture.md), [security](docs/security-operations.md) and [implementation](docs/implementation-plan.md). To build and test on a real phone, see the [physical-device dev loop](docs/dev-loop.md). Never commit actual health records or credentials.
