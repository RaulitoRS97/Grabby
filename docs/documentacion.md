# Rules of Grabby's documentation system

> These are the complete rules of the documentation system. `CLAUDE.md` only imports them.
> Follow them in every session. Language of the internal documentation: **English**.
> Code and code comments: **English**.

## Guiding philosophy

Document the **WHY** and the **TRADE-OFFS**, not the what. What the code already says is not
duplicated in prose. What a future reader could not infer from the code —a decision, a
trade-off, a bug that motivated something, a discarded alternative— **is** recorded.

Split:
- **Current state** (what exists, where) → `docs/estructura.md`; how to work here → `CLAUDE.md`.
- **Why / trade-off / discarded alternative** → an ADR in `docs/adr/`.
- **Security defenses and calibrated values** → `docs/invariantes.md`.

## Structure

- `CLAUDE.md` (root) — central operational document, **LEAN** (target < 200 lines; beyond that the
  agent's adherence degrades). Only the core + links to the rest, **without `@`**: an import is loaded whole in every
  session, so it is only for what is always needed (this file).
- `docs/documentacion.md` — this file.
- `docs/estructura.md` — the file tree.
- `docs/pruebas.md` — the test index.
- `docs/adr/` — one file per decision (`NNNN-slug.md`) + a `README.md` index.
- `docs/invariantes.md` — two tables (security invariants + effective constants).

## ADRs (Architecture Decision Records)

Simplified Nygard format:

```
# NNNN — Title
Status: Accepted (date)   [or "Superseded by NNNN" / "Deprecated"]
## Context       — what problem motivated it
## Decision      — what was done
## Consequences  — what it implies, what trade-offs, what was discarded (and why)
## Tests         — (optional) what guards it
## Code          — (optional) where it materializes (file, not line)
```

Hard rules:
- Create one **only** if the decision has a why that is not derivable from the code. If it only
  describes what the code does, it belongs in the central document or a changelog: **it is not an ADR**.
- Don't bloat: ~1 page (≤ ~80 lines). No ADR per commit nor per cosmetic polish.
- Refinements of an existing ADR → amendment/Note **within** that ADR, not a new one.
- ADRs are **never** deleted or renumbered. If something becomes obsolete, change its Status and create
  the ADR that supersedes it, citing it.
- **Discarded** decisions are documented too, with their reason.
- The folder's `README.md` carries the format, the criterion for "when to add one", and the list, with
  no gaps in the numbering.

## Invariants + effective constants (`docs/invariantes.md`)

Two tables, source of truth:

- **Table 1 — Security/robustness invariants**, labeled "do not remove without discussion": what each
  one guarantees, in which file it lives, and the ADR that backs it.
- **Table 2 — Effective constants**: calibrated values the project assumes, with their why/
  trade-off, their value, and their `file:line` reference.

## Calibrated-constant pattern

When a numeric value encloses a decision, **do not** leave it as an inline literal: promote it to a
named constant and add:
1. a **docstring** explaining the why and the trade-off of raising/lowering it.
2. a **row** in Table 2.
3. **three guardian tests** in `GrabbyTests`:
   - *canonical value* (pin the value),
   - *boundary* (behavior right at the edge),
   - *dynamic binding* (that the code **reads** the constant, not an identical re-embedded literal).

Apply the full pattern at least to `maxConcurrentDownloads` and `outputFilenameMaxTitleBytes`
(they have a clear boundary). For the rest: at minimum a named constant + docstring + a row in the table.

## Tests as documentation (by sabotage)

Each guardian test documents an intent and is validated **by sabotage**: reverting the fix must make
EXACTLY that test fail. A test that does not fail under sabotage protects nothing. In the test index
(`docs/pruebas.md`), narrate, for each guardian: what it pins and what sabotage makes it fail.

## Documentation flow (before the commit, not after)

After implementing and reviewing each phase, **before** committing:
1. `git status` / `git diff` to see the changes.
2. Map each change to its doc:
   - new/deleted file → the file tree in `docs/estructura.md`
   - new/changed guardian test → its entry in `docs/pruebas.md`
   - dependency/binary change → the stack section
   - new flag/command/script → commands
   - new defense/validation/cap → Table 1 of invariants
   - decision with a why not derivable from the code → a new ADR (or an amendment to an existing one)
   - pure refactor with no contract change → no doc
3. If the change shifted lines, **resync** the `file:line` references in Table 2 and audit the table
   against the code. If several cascade, edit them from the highest to the lowest line number.
4. Targeted edits; **never** rewrite a whole doc file.
5. Summarize in 3–5 lines which docs you touched.

### Drift detection (Table 2)

Distinguish:
- **violation** — the value changed in the code but not in the table (or vice versa) → a decision is
  needed. Covered by `ConstantsDriftTests`, which pins Table 2's values from the constants.
- **table drift** — the value is correct but the cited line shifted → resync (step 3 above).
