# Superlist → Vikunja Migration Implementation Plan

> **Status (2027-01-01):** Executed and accepted. Open-only import completed (12 projects, 125 open tasks, 7 labels, 27 subtask relations, 5 comments); verification passed 84/0 checks, fresh Superlist delta check showed 0 changes, migration token id 2 was revoked and local token files deleted. Artifacts and reports are archived under `/root/superlist-migration/archive/` with `SHA256SUMS`; the pre-migration Vikunja dump is retained for rollback. Superlist remains read-only during the 30-day grace period (until 2027-01-31).

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Move every **open** Superlist list, top-level task, and open subtask (including notes, labels, subtask relations, due dates, reminders, assignee, and comments) into Vikunja at `todo.altmann.it`; keep completed tasks in Superlist only; overwrite the existing Vikunja `Fussballspiel mit Moritz ausmachen` task with the Superlist open football task.

**Architecture:** Read-only export of the complete Superlist state through the Superlist MCP tools into an on-server JSON snapshot (top-level tasks plus linked subtasks), then an API-only Python importer against Vikunja v2 using a short-lived dedicated API token. Import state (source UUID → Vikunja IDs) is stored beside the snapshot so the import is resumable and can be rolled back without touching the database directly. Superlist stays untouched until Vikunja verification passes and a grace period ends.

**Tech Stack:** OpenCode Superlist MCP tools, Python 3 stdlib (`urllib`, `json`), Vikunja v2 REST API at `https://todo.altmann.it/api/v2`, existing Vikunja PostgreSQL 18 (read-only checks only), Podman host.

**Spec:** No separate spec; the inventory and mapping rules below are the approved scope baseline (recon 2027-01-01; user changes: open tasks only, overwrite Fussballspiel task).

## Baseline inventory (2027-01-01, read-only)

- 9 Superlist lists (no sublists) + Inbox.
- 169 top-level tasks (163 list + 6 Inbox) plus 106 linked subtasks discovered via task links = **275 distinct tasks**:
  - **125 open** (84 top-level + 41 subtasks) → migrated.
  - **150 completed** (85 top-level + 65 subtasks) → stay in Superlist only.
  - Open by destination project: Inbox 9 (6 top + 3 subtasks; one top task overwrites existing Vikunja task id 1), Cyber Learning 20 (8+12), IT Stuff 27 (10+17), Urlaub 18 (15+3), Elise 17 (13+4), Kinderausflug Ideen 8, Wohnung 4 (2+2), Shopping 2, Dates mit Puneh 3, Reading List 17.
  - 36 open tasks have non-empty notes (25,135 chars total); all notes are preserved for open tasks only.
  - 106 unique task-link relations (`parent → child`, no self-links or duplicate parents): 27 open→open, 12 open→closed (dropped; child not migrated), 14 closed→open (open child migrates standalone in its project), 53 closed→closed (not migrated). All 41 open subtasks map unambiguously to one top-level list/project via their parent chain.
  - 15 messages total on 12 tasks; **5 messages on 3 open tasks** → migrated (all authored by `mark@altmann.it`); 0 messages with attachments.
  - 2 open tasks assigned to `mark@altmann.it`; 123 unassigned; no other assignee.
  - 7 labels exist/are used by open tasks or sections: source labels `cloud` (4 open tasks), `shoes` (1), `template` (1); active section labels `Geburtstagsgeschenke` (9), `Productivity` (6), `Fiction` (5), `Non-Fiction` (6). Section heading `Template:` maps to existing source label `template`; sections `Bücher` and `AI` have zero open tasks and are not created.
  - All open tasks have priority `none`; no repetition rules; 3 open due dates; 1 open reminder.
  - 2 lists contain section headings (Elise: 3, Reading List: 4) and list-level prose; all other list bodies are task-reference lines only. Total headings 7, active sections with open tasks 5.
- Existing Vikunja state:
  - Projects: Inbox (id 1, 1 task `Fussballspiel mit Moritz ausmachen`), HomeLab (id 2, empty), Cyber Learning (id 3, empty), Partnerschaft (id 4, empty).
  - 1 user: `markaltmann` (id 1). No labels.
- Superlist MCP can read tasks/messages but cannot download file attachments (none were found in messages; check UI attachments manually before cutover).

## Global Constraints

- Superlist is source of truth until cutover is verified: never edit or delete Superlist data during export/migration.
- **Open tasks only:** migrate only tasks with `status != "completed"` (125 tasks: 84 top-level + 41 subtasks). Completed tasks (150) are exported for reference but not created in Vikunja. If an open task links to a completed child, its dead link/relation is dropped and reported.
- API only for Vikunja writes: no direct SQL inserts/updates into `vikunja` tables. Read-only `psql` checks are allowed.
- Never commit task content, snapshots, tokens, or state files to the git repo. Store migration files under `/root/superlist-migration/` (mode `700`; files `600`).
- Use a dedicated Vikunja API token (`superlist-migration`, full permissions, short expiry); revoke it after acceptance. Do not reuse the OpenCode MCP token.
- Preserve all existing Vikunja projects/tasks and labels except the explicit Fussballspiel overwrite:
  - Superlist Inbox → existing Vikunja project **Inbox (id 1)**.
  - Superlist list **Cyber Learning** → existing Vikunja project **Cyber Learning (id 3)**.
  - Every other Superlist list → a **new** Vikunja project (1:1 title, same order as snapshot): IT Stuff, Urlaub, Elise, Kinderausflug Ideen, Wohnung, Shopping, Dates mit Puneh, Reading List (8 new projects).
  - Existing HomeLab (id 2) and Partnerschaft (id 4) stay untouched.
- **Fussballspiel overwrite:** Superlist open Inbox task `b26b5191-d4a8-4787-abd6-08ada68963c8` (`Fußball Spiel mit Moritz organisieren 😁`, note `01.03.2025 wieder VfB Bayern.`) is mapped to existing Vikunja task **id 1** in project 1 and **updated in place** (title `Fußball Spiel mit Moritz organisieren 😁`, markdown description `01.03.2025 wieder VfB Bayern.`, done=false, source due/assignee/labels/reminders applied). Do not create a second football task. Record `overwritten_tasks` and verify id 1 content afterwards.
- Superlist list emoji goes at the start of the new Vikunja project description; project title stays the plain Superlist title. List description contains list-level prose/headings with task-reference lines removed.
- Preserve for open tasks: title (exact text), open state (`done: false`), 3 due dates, 1 reminder, assignee (`mark@altmann.it` → `markaltmann`), labels, notes as Markdown, 27 open→open subtask relations, 5 comments. Subtasks become normal tasks in the same project as their top-level ancestor, linked with `subtask` relation when the parent is open.
- Vikunja API limitations to accept and record in the migration report:
  - `created`, `done_at`, comment `created`/`updated` are server-set; original Superlist timestamps remain only in the snapshot.
  - Comments are posted by the token owner (`markaltmann`); all 5 migrated comments are authored by Mark, so no original-author prefix is needed.
- Status/priority mapping: all migrated tasks are open (`done: false`); priority `none/low/medium/high` → Vikunja `0/1/2/3` (all are `none` today). Reminders `YYYY-MM-DD HH:MM:SS` (Europe/Berlin) → UTC RFC3339 in Vikunja `reminders: [{"reminder": "<UTC>"}]` (due example: `2025-06-15 20:00:00` Berlin = `2025-06-15T18:00:00Z`).
- Markdown: send task/project descriptions and comments with `?format=markdown` (or `X-Vikunja-Format: markdown`); verify rendered HTML in Vikunja after import.
- Idempotency: every created/updated object is recorded in `state.json` immediately; re-running skips completed mappings and never duplicates tasks/comments/relations. Existing task id 1 may be updated again by `--apply` only through its mapped source UUID.
- Abort before writing if the snapshot checksum changes during import, or if an API write fails unexpectedly; resume from `state.json` after fixing the cause.

## Review Focus

1. **Existing-project safety:** Importing into Inbox (id 1) and Cyber Learning (id 3) must never modify/delete existing project views/settings or existing task id 1 except the approved Fussballspiel title/description/field overwrite; the other Inbox tasks are appended.
2. **Open-only scope:** Exactly 125 open source tasks are imported (124 created + 1 existing task overwritten); no completed task is created; no completed child becomes a relation; the 14 open subtasks with completed parents are standalone tasks in their list's project.
3. **Formatting/loss:** Open-task Markdown notes (25,135 chars, including long implementation notes with links/code) must keep structure; internal `superlist:task/<uuid>` checkbox lines must become open→open subtask relations or be dropped/reported, never dead links.
4. **Subtasks:** 27 open→open relations attach correctly; 12 open→closed links are dropped and reported; no self-links, duplicates, or cross-project surprises; subtasks belong to the same project as their top-level ancestor.
5. **Idempotency/resume:** Interrupting after half the tasks and re-running must not duplicate tasks, labels, relations, comments, or re-overwrite id 1 unexpectedly.

---

### Task 1: Export and validate the complete Superlist snapshot

**Files:**
- Create: `/root/superlist-migration/snapshot-2027-01-01.json` (mode 600; parent dir mode 700)
- Create: `/root/superlist-migration/README.txt` (file provenance and sha256)

**Interfaces:**
- Produces snapshot JSON shape:
  ```json
  {
    "exported_at": "ISO8601",
    "source": "superlist-mcp",
    "labels": ["..."],
    "lists": [{
      "uuid": "...", "title": "...", "emoji": "...", "created_at": "...", "updated_at": "...",
      "contents_markdown": "...", "sublists": [],
      "tasks": [{
        "uuid": "...", "title": "...", "status": "completed|uncompleted",
        "priority": "none", "labels": [], "due_date": null,
        "created_at": "...", "updated_at": "...", "completed_at": null,
        "repetition": null, "assignee": null, "reminder": null,
        "contents_markdown": "...",
        "messages": [{"uuid": "...", "text": "...", "created_at": "...", "edited_at": null, "author": {...}, "has_attachment": false}]
      }]
    }],
    "inbox": {"tasks": ["same task shape"]},
    "subtasks": ["same task shape for every recursively linked task UUID not in lists/inbox"]
  }
  ```

- [x] **Step 1: Create the migration directory and take a pre-migration Vikunja DB dump**

Run:
```bash
install -d -m 700 /root/superlist-migration
podman exec vikunja-db pg_dump -U vikunja -d vikunja -Fc > /root/superlist-migration/vikunja-pre-migration.dump
chmod 600 /root/superlist-migration/vikunja-pre-migration.dump
test -s /root/superlist-migration/vikunja-pre-migration.dump && echo dump-ok
```
Expected: `dump-ok` and non-empty dump.

- [x] **Step 2: Export every list, Inbox task, task detail, message, and linked subtask via Superlist MCP**

Use `get_lists` → for each list `get_list` (assert `tasks_truncated: false`, `contents_truncated: false`, `sublists: []`) → `inbox` → for every top-level task UUID `get_task` and `get_messages` → recursively extract `(superlist:task/<uuid>)` links from notes and fetch every missing target with `get_task`/`get_messages` into `subtasks` → `get_labels`. Build the snapshot JSON exactly as above and write it mode 600.
Ensure no task content/token is printed to chat/logs.

- [x] **Step 3: Validate snapshot against the baseline**

Run a Python check over the snapshot asserting:
- 9 lists, 0 sublists, 6 Inbox top-level tasks, 169 top-level + 106 subtasks = 275 unique task UUIDs, 0 UUID overlap.
- 125 open (84 top-level + 41 subtasks), 150 completed (85 top + 65 subtasks).
- 106 links (`parent → child`), all targets present in the 275 UUID set; 27 open→open, 12 open→closed, 14 closed→open, 53 closed→closed; no self-links/duplicate edges; every open subtask maps unambiguously to one top-level list via its parent chain.
- 36 open tasks with non-empty notes; 25,135 chars total (completed-task notes exported but out of import scope).
- 15 messages total; 5 messages on 3 open tasks, all authored by `mark@altmann.it`; zero `has_attachment: true`.
- 7 labels usable by open tasks/sections; open label usage `cloud` 4, `shoes` 1, `template` 1; 2 `mark@altmann.it` assignments; all priorities `none`; zero repetition rules; 3 open due dates; 1 open reminder; 7 section headings total (5 active sections with open tasks).
- Fussballspiel source task `b26b5191-d4a8-4787-abd6-08ada68963c8` is open in Inbox with title `Fußball Spiel mit Moritz organisieren 😁` and note `01.03.2025 wieder VfB Bayern.`.
- Write `sha256sum /root/superlist-migration/snapshot-2027-01-01.json` to `README.txt`.

Expected: all assertions pass; if any differs, stop and report the delta instead of importing.

- [x] **Step 4: Record snapshot checksum and proceed to dry-run**

Expected: snapshot validated; no writes to Superlist or Vikunja yet.

---

### Task 2: Build the transform + dry-run report (no writes)

**Files:**
- Create: `/root/superlist-migration/migrate.py`
- Create: `/root/superlist-migration/dry-run-report.md` (mode 600)

**Interfaces:**
- CLI:
  - `python3 /root/superlist-migration/migrate.py --snapshot <path> --state <path> --report <path> --dry-run`
  - `python3 /root/superlist-migration/migrate.py --snapshot <path> --state <path> --report <path> --apply --token-file <path> [--only-list <list_uuid>]`
- Consumes Task 1 snapshot JSON; produces:
  - Project plan: Inbox → 1, Cyber Learning → 3, 8 new projects (title, emoji-in-description, prose-only description with task-reference lines removed).
  - Label plan: 7 labels total — reuse/create `cloud`, `shoes`, `template`; create `Geburtstagsgeschenke`, `Productivity`, `Fiction`, `Non-Fiction`. Section heading `Template:` maps case-insensitively to `template`; sections `Bücher` and `AI` with zero open tasks are skipped. Assign each open top-level task the label of its heading section in `contents_markdown`; open subtasks keep only their own source labels.
  - Task plan: **125 open source tasks**:
    - 124 create operations with `project_id`, title, markdown description (checkbox task-link lines removed; other prose preserved), due date normalized to RFC3339 UTC (`YYYY-MM-DD` → `YYYY-MM-DDT00:00:00Z`), 1 reminder converted to UTC RFC3339, done=false, priority 0, assignee id 1 where `mark@altmann.it`.
    - 1 overwrite operation: source `b26b5191-d4a8-4787-abd6-08ada68963c8` → existing Vikunja task id 1 in project Inbox: update title/description to source values and apply source fields (`done=false`, no due/labels/reminder/assignee). Exclude from create list; record under `overwritten_tasks`.
    - Open subtasks (41) included as tasks in the project of their top-level ancestor, with titles/notes from their own task records.
  - Relation plan: 27 open→open `parent → child` subtask relations (deduplicate; drop+report 12 open→closed links; report 14 open subtasks whose parent is completed as standalone; drop closed→closed links from import).
  - Comment plan: 5 comments on 3 open tasks in source order, all authored by Mark (no original-author prefix).
  - Overwrite/dedup report block showing existing Vikunja task id 1 and source football task with the exact replacement title/description; no duplicate warning remains.

- [x] **Step 1: Implement `migrate.py` with `--dry-run` only first**

Parse snapshot, traverse list headings and parent links, compute all plan sections, write the dry-run report with counts per project, per label, overwrite entry, open/closed relations and dropped links, and standalone open subtasks. Do not make HTTP requests in dry-run.

- [x] **Step 2: Generate dry-run report and verify expected totals**

Run:
```bash
python3 /root/superlist-migration/migrate.py \
  --snapshot /root/superlist-migration/snapshot-2027-01-01.json \
  --state /root/superlist-migration/state.json \
  --report /root/superlist-migration/dry-run-report.md \
  --dry-run
grep -E 'tasks_create=124|tasks_overwrite=1|relations=27|comments=5|labels_to_create=7|projects_new=8' /root/superlist-migration/dry-run-report.md
```
Expected: `tasks_create=124`, `tasks_overwrite=1`, `relations=27`, `comments=5`, `labels_to_create=7`, `projects_new=8`; `open_tasks_total=125`; no missing link targets; no completed task in create plan; overwrite block present.

- [x] **Step 3: Confirm approved mapping**

The human partner approved open-tasks-only, Fussballspiel overwrite, Inbox/Cyber Learning existing-project mapping, section-label mapping, and standalone handling of open subtasks under completed parents on 2027-01-01. Present the dry-run summary for the record; proceed without waiting unless the report differs from those rules.

---

### Task 3: Create dedicated migration token and implement the idempotent API importer

**Files:**
- Modify: `/root/superlist-migration/migrate.py`
- Create: `/root/superlist-migration/token` (mode 600, no newline)
- Create: `/root/superlist-migration/state.json` (mode 600)

**Interfaces:**
- `apply` order: project mapping (create new projects sequentially in snapshot order with `POST /api/v2/projects?format=markdown`, body `{"title": ..., "description": ...}`, store IDs) → labels (`POST /api/v2/labels`, reuse existing by title; map `Template:` section to `template`) → tasks (`POST /api/v2/projects/{project_id}/tasks?format=markdown`, body includes `title`, `description`, `done`, `due_date`, `priority`; store source UUID → task id; then for the 1 task with reminder `PUT /api/v2/tasks/{task}?format=markdown` body `{"reminders": [{"reminder": "<UTC RFC3339>"}]}`) → overwrite existing task id 1 via `PUT /api/v2/tasks/1?format=markdown` with source title/description/fields (record `overwritten_tasks` and include source UUID in task mapping) → task labels (`PUT /api/v2/tasks/{task}/labels/bulk` or `POST /api/v2/tasks/{task}/labels`) → assignees (`POST /api/v2/tasks/{task}/assignees`) → relations (`POST /api/v2/tasks/{parent_id}/relations`, body `{"other_task_id": child_id, "relation_kind": "subtask"}`) → comments (`POST /api/v2/tasks/{task}/comments?format=markdown`, body `{"comment": "<markdown>"}`).
- State file shape: `{"snapshot_sha256": "...", "projects": {"<list_uuid>": project_id}, "labels": {"<title>": label_id}, "tasks": {"<source_uuid>": task_id}, "overwritten_tasks": {"<source_uuid>": 1}, "relations_done": ["<parent>|<child>"], "comments_done": ["<message_uuid>"], "skipped_tasks": ["<completed source UUIDs>"]}`.
- Every state change is flushed to disk immediately after each successful API call; HTTP errors include method, path, status and response body snippet (redact token).

- [x] **Step 1: Create token in Vikunja UI and verify auth**

Human creates API token `superlist-migration` with full permissions, expiry 7 days, copies it to `/root/superlist-migration/token` (mode 600). Agent verifies without printing:
```bash
python3 - <<'PY'
import urllib.request
tok=open('/root/superlist-migration/token').read().strip()
req=urllib.request.Request('https://todo.altmann.it/api/v2/projects?per_page=1', headers={'Authorization':'Bearer '+tok})
with urllib.request.urlopen(req, timeout=30) as r: print('auth-ok', r.status)
PY
```
Expected: `auth-ok 200`.

- [x] **Step 2: Implement `--apply` with resume and one-relation smoke test**

Before full run, run apply on **one list first** via `--only-list <uuid>` (prefer a list with an open parent and open child, e.g. Cyber Learning) and verify relation direction in Vikunja API (`GET /api/v2/tasks/{parent}?expand=related_tasks` has child under `subtask`). Record this in report. If relation direction is inverted, switch to `relation_kind: "parenttask"` before proceeding. Do not create throwaway data.

- [x] **Step 3: Run the full import**

Run:
```bash
python3 /root/superlist-migration/migrate.py \
  --snapshot /root/superlist-migration/snapshot-2027-01-01.json \
  --state /root/superlist-migration/state.json \
  --report /root/superlist-migration/import-report.md \
  --apply --token-file /root/superlist-migration/token
```
Expected: exit 0; report lists 8 new projects, 124 tasks created + 1 existing task overwritten (125 open source tasks total), 27 relations, 5 comments, 0 failures; no completed tasks imported.

- [x] **Step 4: Test resume/idempotency**

Re-run the exact `--apply` command once. Expected: no new objects; report says `created=0`, `overwritten_unchanged=1`, all `skipped_existing`; counts unchanged in Vikunja.

---

### Task 4: Verify migration completeness and fidelity

**Files:**
- Create: `/root/superlist-migration/verification-report.md` (mode 600)

**Interfaces:**
- Verification queries use the migration token (read API) and read-only `psql`; compare against snapshot/state.

- [x] **Step 1: Automated count checks**

Assert via API/psql:
- Projects: 8 new projects + existing 4 = 12 total; existing projects 1/2/3/4 keep their original IDs/titles; HomeLab and Partnerschaft untouched/empty; existing Inbox project id 1 has 9 open tasks (1 overwritten football + 5 new Inbox top tasks + 3 Inbox subtasks).
- Tasks: final total = 125; exactly 124 created + 1 existing overwritten; no completed source task present; per-project counts: Inbox 9, Cyber Learning 20, IT Stuff 27, Urlaub 18, Elise 17, Kinderausflug Ideen 8, Wohnung 4, Shopping 2, Dates mit Puneh 3, Reading List 17; all `done=false`.
- Fussballspiel: task id 1 title `Fußball Spiel mit Moritz organisieren 😁`, description renders `01.03.2025 wieder VfB Bayern.`; exactly one football task in Inbox; no duplicate created.
- Labels: 7 labels (`cloud`, `shoes`, `template`, `Geburtstagsgeschenke`, `Productivity`, `Fiction`, `Non-Fiction`); task-label links match plan (source labels: cloud 4, shoes 1, template 1; section labels: Geburtstagsgeschenke 9, Productivity 6, Fiction 5, Non-Fiction 6, with `Kinderarzt` carrying `template` once, not twice).
- Relations: 27 `subtask` relations (open→open); no self-relations, no missing tasks, no relation to completed tasks; 14 open subtasks under completed parents exist standalone; 12 open→closed links dropped and reported.
- Comments: 5 comments on 3 open tasks; body text matches snapshot after markdown conversion; no attachment messages lost (none existed); 0 comments on non-imported tasks.
- Assignees: 2 tasks assigned to user 1 (`mark@altmann.it`).
- Notes: total description length within 5% of 25,135 open-task note chars; no `superlist:` links left in descriptions (except reported unresolved/removed links); subtask own notes preserved.
- Due dates/reminders: all 3 open due dates and 1 open reminder match in Vikunja (date part; timed values preserve UTC; Berlin reminder time converts correctly).
- Expected: all assertions pass.

- [x] **Step 2: UI spot checks**

In https://todo.altmann.it (browser + Android app):
1. Open existing Inbox and confirm overwritten football task title/note; open a new project with notes, one with section labels (Reading List / Elise), and existing Cyber Learning with subtasks.
2. Open a long task (e.g. the largest open note), verify Markdown headings, lists, links, code formatting render; check subtask relation shows the right open subtasks and no completed child.
3. Verify 5 comments on 3 tasks render; labels visible; due date/reminder shows correct local date; open tasks are open; no completed Superlist tasks were imported.
4. Verify existing HomeLab/Partnerschaft untouched and existing Inbox project settings/views intact.
5. Search for a few unique open task titles and the overwritten football task and confirm they are found.

- [x] **Step 3: Report verification results**

Summarize counts, any deltas, the accepted API limitations (original timestamps not preserved), and the open-only scope/dropped completed links in `verification-report.md`; share summary with user. Stop and fix with resume script if any mismatch.

---

### Task 5: Cutover, archive, and cleanup

**Files:**
- Modify: `/root/superlist-migration/README.txt` (final checksum list, decisions, token revocation timestamp)
- Create: `/root/superlist-migration/archive/` copy of snapshot + state + reports (mode 700)

- [x] **Step 1: Freeze Superlist writes and re-check for delta**

Ask user to stop editing Superlist during cutover. Re-run a fresh read-only export check (UUID/title/status/updated_at compare); if changed since snapshot, export delta and either re-run import for new/changed open items or document manual handling.

- [x] **Step 2: Archive migration artifacts**

Copy snapshot, state, reports, README into `/root/superlist-migration/archive/` with `sha256sum` list; keep pre-migration Vikunja dump. Do not delete Superlist.

- [x] **Step 3: Revoke the migration token**

Delete token `superlist-migration` in Vikunja Settings → API Tokens; verify a request with the old token returns 401. Remove `/root/superlist-migration/token`. Leave the OpenCode MCP token untouched.

- [ ] **Step 4: Grace period and final confirmation** (in progress; Superlist read-only until 2027-01-31)

Leave Superlist read-only/untouched (no sync) for the agreed grace period (default 30 days). Completed tasks remain only in Superlist and are not migrated unless the user later requests a historical import. Tell the user any new Superlist edits after cutover must be migrated manually or the import re-run. After the grace period and explicit user confirmation, optionally export/delete Superlist lists; until then, Superlist snapshot remains the rollback record.

- [ ] **Step 5: Rollback procedure (documented, execute only if verification fails)** (not executed; verification passed)

If acceptance fails before other users start editing Vikunja: use `state.json` to delete only imported tasks/comments/relations/new projects via API (never touch pre-existing project IDs 1–4; restore task id 1 title/description to `Fussballspiel mit Moritz ausmachen` / empty description), or restore `/root/superlist-migration/vikunja-pre-migration.dump` into `vikunja-db` if API cleanup is insufficient (stop `vikunja` first, restore with `pg_restore`, restart, health-check `/health`). Document which path was taken.
