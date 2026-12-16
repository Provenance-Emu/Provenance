### Fixed
- **Cue sheets with unquoted track names** — `FILE track01.bin BINARY` lines are now read, so the tracks are found and imported with their cue sheet
- **Playlists that are not UTF-8** — an `.m3u` saved as Windows-1252 or Latin-1 is now read instead of being skipped
- **Switch packages taken for patches** — a `.nsp` file is no longer filed under Patches by the importer
- **Move-and-overwrite could delete the only copy** — moving a file onto itself, or from a source that is gone, no longer removes the file at the destination

### CI / Infrastructure
- **Import pipeline tests** — new unit tests for queue duplicates, item state, disc index parsing with broken input, file typing, and the checks made before a game is moved or written to the database
