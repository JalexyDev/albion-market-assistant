# Project instructions

Read [Project.md](Project.md) before changing this repository. It describes current responsibilities, lifecycle, contracts, configuration, source locations, and verification. Look up the owning module in the source map and inspect its implementation before changing a contract.

Update Project.md in English in the same change when API contracts, ownership, storage, configuration, dependencies, or observable rules change. Use the implementation plan for open decisions and the runbook for operational procedures. Keep measured evidence in the benchmark notes or check reports.

Run checks relevant to the change. Use disposable data for tests, keep live SQLite databases, copied game data, tokens and PNGs outside version control, and use SQLite online backup for a running database. Coordinate API and Flutter model changes in the same change. Never configure a live scheduled task or change the server's network exposure without explicit authorization.
