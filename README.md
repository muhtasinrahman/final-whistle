# Final Whistle Database System

A MySQL football match event database that records goals, substitutions, red cards and overturned goals, and reconstructs the score and players on the pitch at a requested point in a match.

## Files

- [Final_Whistle_Run_Once.sql](Final_Whistle_Run_Once.sql): complete schema, stored procedures, timeline view, synthetic demonstration data and index comparison.
- [Final_Whistle_Report_With_Screenshots.docx](Final_Whistle_Report_With_Screenshots.docx): database design and performance report, including the entity relationship diagram, supplied execution screenshots and group details.

## Database design

The `final_whistle` schema contains five tables:

| Table | Purpose |
| --- | --- |
| `teams` | Team identities and unique names |
| `players` | Player identities and names |
| `matches` | Home and away teams and kickoff time |
| `match_squad` | Players selected for a match, side, shirt number and starter status |
| `match_events` | Chronological goals, substitutions, red cards and goal reviews |

Foreign keys connect matches, squads and events. Checks validate event fields and distinct home and away teams. Event sequence numbers identify events within a match, and reviews reference the original goal rather than deleting it.

## View and procedures

- `v_match_timeline` displays event details with player names and team sides.
- `record_event` validates and appends an event in chronological order within a transaction.
- `record_goal` records a goal through `record_event`.
- `match_snapshot` returns the score and on-pitch players at the requested elapsed second and optional event-sequence cutoff.

## Run in MySQL Workbench

Requires **MySQL 8.0.18 or newer**, with privileges to create a schema, tables, views and routines.

1. Connect to your MySQL instance. The supplied script header refers to port 3307; use the port configured on your server.
2. Use an environment where `final_whistle` does not already contain these project tables. This is a one-time import and is not an upgrade script.
3. Open `Final_Whistle_Run_Once.sql` and execute the complete script, including the `DELIMITER` statements, demo calls and benchmark.
4. Inspect the result tabs described below. Run the commented intentional error query separately only after the full script completes.

The stored procedures own their transaction boundaries and should be called at the top level. The upload process does not execute SQL or modify a database server.

## Included demonstration

The script creates two synthetic teams, 24 players and one match. Five events demonstrate a substitution, a goal, its later overturn, a red card and an away goal.

The following are **expected results from the supplied script**, not newly captured execution evidence:

| Script label | Query or check | Expected result |
| --- | --- | --- |
| SS1 | Timeline for match 1 | Five events in sequence |
| SS2 | Snapshot at 4020 seconds | Home 1, away 0 |
| SS3 | Snapshot at 4140 seconds | Home 0, away 0 after the goal is overturned |
| SS4 | Attempt a goal by substituted player 1 at 5100 seconds | Rejected with `Player is not on the pitch` |
| SS5 | Benchmark excluding the composite index | Inspect the table-scan plan |
| SS6 | Benchmark with the composite index available | Inspect the index-range plan |

Run the intentional failure separately:

```sql
CALL final_whistle.record_goal(1, 5100, 1);
```

## Performance comparison

The script creates a temporary benchmark table with 100,000 rows across 1,000 synthetic matches. It compares a match-sequence query with and without the `(match_id, event_sequence)` index. Both versions select match 42 through sequence 70 and are expected to return 70 rows. `EXPLAIN ANALYZE` shows the actual plan and timing on the machine running the experiment; no timing is claimed here.

## Project materials

The course report contains database design, transaction and replay logic, performance analysis, an entity relationship diagram and the supplied MySQL execution evidence. Its cover clearly identifies this repository: https://github.com/muhtasinrahman/final-whistle.

**Group leader:** RAHMAN G M MUHTASIN  
**Member:** OUSSAMA BOUNA  
**Major:** CST  
**University:** Nanjing University of Information Science and Technology

The student IDs are included on the report cover. The submission date remains to be filled in.
