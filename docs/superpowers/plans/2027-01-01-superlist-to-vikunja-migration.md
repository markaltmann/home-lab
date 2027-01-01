# Superlist → Vikunja Migration Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Move every Superlist list, task, note, label, subtask relation, due date, completion state, assignee, and comment into Vikunja at `todo.altmann.it` with zero task loss and a verifiable, reversible cutover.

**Architecture:** Read-only export of the complete Superlist state through the Superlist MCP tools into an on-server JSON snapshot, then an API-only Python importer against Vikunja v2 using a short-lived dedicated API token. Import state (source UUID → Vikunja IDs) is stored beside the snapshot so the import is resumable and can be rolled back without touching the database directly. Superlist stays untouched until Vikunja verification passes and a grace period ends.

**Tech Stack:** OpenCode Superlist MCP tools, Python 3 stdlib (`urllib`, `json`), Vikunja v2 REST API at `https://todo.altmann.it/api/v2`, existing Vikunja PostgreSQL 18 (read-only checks only), Podman host.

**Spec:** No separate spec; the inventory and mapping rules below are the approved scope baseline (recon 2027-01-01).

## Baseline inventory (2027-01-01, read-only)

- 9 Superlist lists (no sublists) + Inbox.
- 163 list tasks + 6 Inbox tasks = **169 tasks**, no UUID overlap between Inbox and lists:
  - 85 completed, 84 open.
  - 76 tasks have notes (68,127 chars total, largest 14,031).
  - 23 tasks contain task-link checkboxes: 105 task links (the only subtask mechanism).
  - 11 tasks have 14 messages/comments; 0 messages with attachments.
  - 12 tasks assigned to `mark@altmann.it`; 157 unassigned; no other assignee.
  - 5 labels exist (`cloud`, `finance`, `shoes`, `template`, `work`); only 2 tasks are labeled.
  - All tasks have priority `none`; no repetition rules found; 20 due dates; 4 reminders.
  - 2 lists contain section headings (3 and 4 headings) and list-level prose; all other list bodies are task-reference lines only.
- Existing Vikunja state:
  - Projects: Inbox (id 1, 1 task), HomeLab (id 2, empty), Cyber Learning (id 3, empty), Partnerschaft (id 4, empty).
  - 1 user: `markaltmann` (id 1). No labels.
- Superlist MCP can read tasks/messages but cannot download file attachments (none were found in messages; check UI attachments manually before cutover).

## Global Constraints

- Superlist is source of truth until cutover is verified: never edit or delete Superlist data during export/migration.
- API only for Vikunja writes: no direct SQL inserts/updates into `vikunja` tables. Read-only `psql` checks are allowed.
- Never commit task content, snapshots, tokens, or state files to the git repo. Store migration files under `/root/superlist-migration/` (mode `700`; files `600`).
- Use a dedicated Vikunja API token (`superlist-migration`, full permissions, short expiry); revoke it after acceptance. Do not reuse the OpenCode MCP token.
- Preserve all existing Vikunja projects/tasks and labels. Existing projects:
  - Superlist Inbox → existing Vikunja project **Inbox (id 1)**.
  - Superlist list **Cyber Learning** → existing Vikunja project **Cyber Learning (id 3)**.
  - Every other Superlist list → a **new** Vikunja project (1:1 title, same order as snapshot).
  - Existing HomeLab (id 2) and Partnerschaft (id 4) stay untouched.
- Superlist list emoji goes at the start of the new Vikunja project description; project title stays the plain Superlist title.
- Preserve: title (exact text), open/completed flag (85 done), 20 due dates, 4 reminders, assignee (`mark@altmann.it` → `markaltmann`), labels, notes as Markdown, list prose as project description, 105 subtask relations, 14 comments.
- Vikunja API limitations to accept and record in the migration report:
  - `created`, `done_at`, comment `created`/`updated` are server-set; original Superlist timestamps remain only in the snapshot.
  - Comments are posted by the token owner (`markaltmann`); if a source comment author is not Mark, prefix the comment body with `[Original author: <name>, <date>]` and list it in the report.
- Status/priority mapping: Superlist `completed` → Vikunja `done: true`; priority `none/low/medium/high` → Vikunja `0/1/2/3` (all are `none` today). Reminders `YYYY-MM-DD HH:MM:SS` (Europe/Berlin) → UTC RFC3339 in Vikunja `reminders: [{"reminder": "<UTC>"}]` (due example: `2025-06-15 20:00:00` Berlin = `2025-06-15T18:00:00Z`).
- Markdown: send task/project descriptions and comments with `?format=markdown` (or `X-Vikunja-Format: markdown`); verify rendered HTML in Vikunja after import.
- Idempotency: every created object is recorded in `state.json` immediately; re-running skips completed mappings and never duplicates tasks/comments/relations.
- Abort before writing if the snapshot checksum changes during import, or if an API write fails unexpectedly; resume from `state.json` after fixing the cause.

## Review Focus

1. **Existing-project safety:** Importing into Inbox (id 1) and Cyber Learning (id 3) must never modify/delete the existing Inbox task or project views/settings.
2. **Duplicate content:** Superlist Inbox contains a task similar to the existing Vikunja Inbox task (soccer/Moritz); the dry-run must list it and require an explicit keep-both/skip decision before import.
3. **Formatting/loss:** Markdown notes (68k chars, including long implementation notes with links/code) must keep structure; internal `superlist:task/<uuid>` links must become subtask relations or resolved links, never dead links.
4. **Subtasks:** 105 relation links must attach the right tasks (including already-completed children) without self-links, duplicates, or cross-project surprises.
5. **Idempotency/resume:** Interrupting after half the tasks and re-running must not duplicate tasks, labels, relations, or comments.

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
    "inbox": {"tasks": ["same task shape"]}
  }
  ```

- [ ] **Step 1: Create the migration directory and take a pre-migration Vikunja DB dump**

Run:
```bash
install -d -m 700 /root/superlist-migration
podman exec vikunja-db pg_dump -U vikunja -d vikunja -Fc > /root/superlist-migration/vikunja-pre-migration.dump
chmod 600 /root/superlist-migration/vikunja-pre-migration.dump
test -s /root/superlist-migration/vikunja-pre-migration.dump && echo dump-ok
```
Expected: `dump-ok` and non-empty dump.

- [ ] **Step 2: Export every list, Inbox task, task detail, and message via Superlist MCP**

Use `get_lists` → for each list `get_list` (assert `tasks_truncated: false`, `contents_truncated: false`, `sublists: []`) → `inbox` → for every task UUID `get_task` and `get_messages` → `get_labels`. Build the snapshot JSON exactly as above and write it mode 600.
Ensure no task content/token is printed to chat/logs.

- [ ] **Step 3: Validate snapshot against the baseline**

Run a Python check over the snapshot asserting:
- 9 lists, 0 sublists, 6 Inbox tasks, 169 unique task UUIDs, 0 UUID overlap between Inbox and lists.
- 85 completed, 84 open.
- 76 non-empty task notes; notes total 68,127 chars.
- 23 tasks with task links; 105 `superlist:task/<uuid>` references, all targets present in the 169 UUID set.
- 14 messages on 11 tasks; zero `has_attachment: true`.
- 5 labels; 12 `mark@altmann.it` assignments; all priorities `none`; zero repetition rules; 20 due dates; 4 reminders; 7 section headings total.
- Write `sha256sum /root/superlist-migration/snapshot-2027-01-01.json` to `README.txt`.

Expected: all assertions pass; if any differs, stop and report the delta instead of importing.

- [ ] **Step 4: Record snapshot checksum and stop for mapping review**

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
  - Label plan: create missing labels `cloud`, `finance`, `shoes`, `template`, `work` plus section labels parsed from headings (trim trailing colon/whitespace): `Geburtstagsgeschenke`, `Bücher`, `Template`, `Productivity`, `Fiction`, `Non-Fiction`, `AI`; assign each task the label of its heading section in `contents_markdown`.
  - Task plan: 169 create operations with `project_id`, title, markdown description (checkbox task-link lines removed; other prose preserved), due date normalized to RFC3339 UTC (`YYYY-MM-DD` → `YYYY-MM-DDT00:00:00Z`), 4 reminders converted to UTC RFC3339, done flag, priority int, assignee id 1 where `mark@altmann.it`.
  - Relation plan: for each of 105 checkbox links, `parent_task_source_uuid → child_task_source_uuid` (deduplicate; drop if child missing; report any non-checkbox inline `superlist:task/` link).
  - Comment plan: 14 comments in source order, with original author prefix only if author != Mark.
  - Duplicate warning block listing the similar existing Vikunja Inbox task and Superlist Inbox candidate.

- [ ] **Step 1: Implement `migrate.py` with `--dry-run` only first**

Parse snapshot, compute all plan sections, write the dry-run report with counts per list, per label, relations, comments, unmapped/dropped links, and the duplicate warning. Do not make HTTP requests in dry-run.

- [ ] **Step 2: Generate dry-run report and verify expected totals**

Run:
```bash
python3 /root/superlist-migration/migrate.py \
  --snapshot /root/superlist-migration/snapshot-2027-01-01.json \
  --state /root/superlist-migration/state.json \
  --report /root/superlist-migration/dry-run-report.md \
  --dry-run
grep -E 'tasks_create=169|relations=105|comments=14|labels_to_create=|projects_new=8' /root/superlist-migration/dry-run-report.md
```
Expected: `tasks_create=169`, `relations=105`, `comments=14`, `projects_new=8`; no missing link targets; duplicate warning present.

- [ ] **Step 3: Review dry-run with the human partner**

Present the dry-run report summary (project mapping, section-label mapping, duplicate handling, missing-link list). Get explicit approval for:
- Keep both vs skip the similar Inbox task.
- Section headings → labels as mapped above.
Then continue. If user changes a mapping, update `migrate.py` and re-run dry-run.

---

### Task 3: Create dedicated migration token and implement the idempotent API importer

**Files:**
- Modify: `/root/superlist-migration/migrate.py`
- Create: `/root/superlist-migration/token` (mode 600, no newline)
- Create: `/root/superlist-migration/state.json` (mode 600)

**Interfaces:**
- `apply` order: project mapping (create new projects sequentially in snapshot order with `POST /api/v2/projects?format=markdown`, body `{"title": ..., "description": ...}`, store IDs) → labels (`POST /api/v2/labels`, reuse existing by title) → tasks (`POST /api/v2/projects/{project_id}/tasks?format=markdown`, body includes `title`, `description`, `done`, `due_date`, `priority`; store source UUID → task id; then for the 4 tasks with reminders `PUT /api/v2/tasks/{task}?format=markdown` body `{"reminders": [{"reminder": "<UTC RFC3339>"}]}`) → task labels (`PUT /api/v2/tasks/{task}/labels/bulk` or `POST /api/v2/tasks/{task}/labels`) → assignees (`POST /api/v2/tasks/{task}/assignees`) → relations (`POST /api/v2/tasks/{parent_id}/relations`, body `{"other_task_id": child_id, "relation_kind": "subtask"}`) → comments (`POST /api/v2/tasks/{task}/comments?format=markdown`, body `{"comment": "<markdown>"}`).
- State file shape: `{"snapshot_sha256": "...", "projects": {"<list_uuid>": project_id}, "labels": {"<title>": label_id}, "tasks": {"<source_uuid>": task_id}, "relations_done": ["<parent>|<child>"], "comments_done": ["<message_uuid>"], "skipped_tasks": []}`.
- Every state change is flushed to disk immediately after each successful API call; HTTP errors include method, path, status and response body snippet (redact token).

- [ ] **Step 1: Create token in Vikunja UI and verify auth**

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

- [ ] **Step 2: Implement `--apply` with resume and one-relation smoke test**

Before full run, create one subtask relation on a disposable test task? Do not create throwaway data: instead run apply on **one list first** (e.g. smallest list, 4 tasks) via `--only-list <uuid>`, then verify relation direction in Vikunja UI/API (`GET /api/v2/tasks/{parent}?expand=related_tasks` has child under `subtask`) and delete nothing. Record this in report. If relation direction is inverted, switch to `relation_kind: "parenttask"` before proceeding.

- [ ] **Step 3: Run the full import**

Run:
```bash
python3 /root/superlist-migration/migrate.py \
  --snapshot /root/superlist-migration/snapshot-2027-01-01.json \
  --state /root/superlist-migration/state.json \
  --report /root/superlist-migration/import-report.md \
  --apply --token-file /root/superlist-migration/token
```
Expected: exit 0; report lists all 8 new projects, 169 tasks created (or skipped per approved duplicate), 105 relations, 14 comments, 0 failures.

- [ ] **Step 4: Test resume/idempotency**

Re-run the exact `--apply` command once. Expected: no new objects; report says `created=0`, all `skipped_existing`; counts unchanged in Vikunja.

---

### Task 4: Verify migration completeness and fidelity

**Files:**
- Create: `/root/superlist-migration/verification-report.md` (mode 600)

**Interfaces:**
- Verification queries use the migration token (read API) and read-only `psql`; compare against snapshot/state.

- [ ] **Step 1: Automated count checks**

Assert via API/psql:
- Projects: 8 new projects + existing 4 = 12 total; existing projects 1/2/3/4 keep their original IDs/titles; Inbox existing task still exists.
- Tasks: Vikunja task count = existing 1 + 169 - skipped duplicates; per-project counts equal snapshot+existing; completed count matches 85 (+ existing task open).
- Labels: 12 labels (5 source + 7 section); task-label links match plan (2 source labels + section labels).
- Relations: 105 `subtask` relations; no self-relations, no missing tasks.
- Comments: 14 comments on 11 tasks; body text matches snapshot after markdown conversion; no attachment messages lost (none existed).
- Assignees: 12 tasks assigned to user 1.
- Notes: total description length within 5% of snapshot notes length; no `superlist:` links left in descriptions (except reported unresolved ones).
- Due dates/reminders: all 20 Superlist due dates and 4 reminders match in Vikunja (date part; timed values preserve UTC; Berlin reminder times convert correctly).
- Expected: all assertions pass.

- [ ] **Step 2: UI spot checks**

In https://todo.altmann.it (browser + Android app):
1. Open one new project with notes, one with section labels (Reading List / Elise), and existing Cyber Learning.
2. Open a long task (e.g. the largest note), verify Markdown headings, lists, links, code formatting render; check subtask checklist shows subtasks and completed child is done.
3. Verify one task with comment shows 14-comment totals on the 11 tasks (spot-check 2), labels visible, due date shows correct local date, completed tasks are in Done and open tasks open.
4. Verify existing Inbox task still intact and the duplicate decision matches approval.
5. Search for a few unique task titles and confirm they are found.

- [ ] **Step 3: Report verification results**

Summarize counts, any deltas, and the accepted API limitations (original timestamps not preserved) in `verification-report.md`; share summary with user. Stop and fix with resume script if any mismatch.

---

### Task 5: Cutover, archive, and cleanup

**Files:**
- Modify: `/root/superlist-migration/README.txt` (final checksum list, decisions, token revocation timestamp)
- Create: `/root/superlist-migration/archive/` copy of snapshot + state + reports (mode 700)

- [ ] **Step 1: Freeze Superlist writes and re-check for delta**

Ask user to stop editing Superlist during cutover. Re-run a fresh read-only export check (UUID/title/status/updated_at compare); if changed since snapshot, export delta and either re-run import for new/changed items or document manual handling.

- [ ] **Step 2: Archive migration artifacts**

Copy snapshot, state, reports, README into `/root/superlist-migration/archive/` with `sha256sum` list; keep pre-migration Vikunja dump. Do not delete Superlist.

- [ ] **Step 3: Revoke the migration token**

Delete token `superlist-migration` in Vikunja Settings → API Tokens; verify a request with the old token returns 401. Remove `/root/superlist-migration/token`. Leave the OpenCode MCP token untouched.

- [ ] **Step 4: Grace period and final confirmation**

Leave Superlist read-only/untouched (no sync) for the agreed grace period (default 30 days). Tell the user any new Superlist edits after cutover must be migrated manually or the import re-run. After the grace period and explicit user confirmation, optionally export/delete Superlist lists; until then, Superlist snapshot remains the rollback record.

- [ ] **Step 5: Rollback procedure (documented, execute only if verification fails)**

If acceptance fails before other users start editing Vikunja: use `state.json` to delete only imported tasks/comments/relations/new projects via API (never touch pre-existing project IDs 1–4 or existing task in Inbox), or restore `/root/superlist-migration/vikunja-pre-migration.dump` into `vikunja-db` if API cleanup is insufficient (stop `vikunja` first, restore with `pg_restore`, restart, health-check `/health`). Document which path was taken.
