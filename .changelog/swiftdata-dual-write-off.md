### Fixed
- **Background exits after imports** — Importing a game no longer also writes to an unused second library database in the shared app container, where a write caught as the app was suspended could get it closed in the background
