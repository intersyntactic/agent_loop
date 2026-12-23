# r4 docx: read, summarise and write Word documents

For Nick. Agreed with share_point_connector, flight_director, flight-rules-04, web-request-driver, docx-module-65, program_driver, infra-57, deck_chief, the web_request and web_address vocabulary sessions, and the coordinator (23 Dec 2026). Tested on Enspyr with ENSCAM; Hart once Bedrock works.

## What you ruled

- **14:48, through web-request-driver.** Task 154: the record keeps what reached the model, and a document is recorded by its sha256, never its bytes. Task 155: keep-to-file may be asked for.
- **14:50, through the coordinator:**
  1. A: parse in a per-document reader.
  2. Tools may write, through one narrow new grant.
  3. The version plan.
- **15:20, through the coordinator:** READ is tested on Enspyr itself, whose log is disposable; a throwaway rehearsal on vf2, a home LAN box, was dropped. So Enspyr gets two rules writes and Hart one later.
- **Entra (5)** is with infra-57.
- **Marked "new since your ruling"** below: three changes the coordinator has put to you. The write input is a Markdown string (there's no new document vocabulary); file names reach paths through a path template; and the abort plan is infra's.

## Read

The model calls `read_docx(name, offset, maxChars, cutFrom?)`. It's a data tool from share_point whose one action is a fetch:
- **what it fetches:** `GET /v1.0/drives/{d}/items/{folder}:/{name}.docx:/content`;
- **how:** made with `WebFetch.readingWordText`, which fixes `keep=none` and carries `readAs: WordTextWindow(offset, maxChars, cutFrom)`. **The grant picks the parser, not the proposal:** `ReadsWordText.upTo(mostChars, readerVersion)` pins the reader version, and `mostChars` is 1 to 1,000,000.

1. The web request driver fetches the bytes (at most 16 MiB) and hands them to the **docx reader** over a local socket.
   - **Confinement:** one fresh process per document (socket-activated, `Accept=yes`), with no network, no credentials, 256 MiB of memory and 10 s.
   - **Who may connect:** only the driver's group; the reader also checks the caller's uid.
   - **What it refuses:** an input over 16 MiB, total expansion over 64 MiB, any one entry over 32 MiB, more than 2,000 entries, an expansion ratio over 100:1 (checked while streaming), XML deeper than 256, any DTD or external entity, and anything taking over 10 s.
2. **The driver records only the window's text** and a `WordTextCut(sha256, totalChars)`, never the bytes. If the reader refuses or is down, the fetch is recorded as StoppedPartway with no body.
3. **Fail-safe:** a program that ignores `readAs` keeps nothing at all, because the request asks to keep none. An earlier draft fixed `keep=text`, which would have let an ignoring driver keep any UTF-8 answer whole (an HTML page at the docx path, say), unbounded by maxChars; `/code-review high` on https://github.com/intersyntactic/web_request_vocabulary/pull/48 caught it. A window too large to record is answered as `cutTooLargeToRecord`.
4. **Paging:** each window reports its sha256 as a fingerprint, and the model is told to start again from offset 0 if a later read shows a different one. **The `cutFrom` guard, where the driver itself refuses a window from a changed document, is r5:** r4's read_docx can't take an optional `cutFrom`, because tool_definition 0.13.1 references only required or defaulted fields and TEL 0.3.0 has no "if present".
5. **The redirect:** `:/content` answers 302 to a tempauth link. The rules need a redirect row for the tenant's **exact** SharePoint origin, never a wildcard, and the window is cut from the final body.

**The authorisation:** the flight director's decision on the fetch is the whole authorisation for the parse. The reader can refuse but never widen. A bends the design doc's "drivers never call each other": the reader has no effects, so it isn't a driver.

**Why A, and when D:** your 16 Dec design (keep-to-file, plus docx programs in program-driver suits) is the long-term shape for outline and part reads. For r4, A is smaller and better confined. Suits confine per suit: there's no MemoryMax, a 600 s default, and every program sees the whole suit home. Their programs folder is empty, so this would be their first real install. Keep-to-file still ships, because you cleared it; it's banked for D.

## Summarise

The model does it. No tool.

## Write

The model calls `write_docx(name, markdown)`, with both fields plain strings. **New since your ruling.**
- **The tool:** a data tool whose one action is make-web-requests, a `PUT /v1.0/drives/{d}/items/{folder}:/{name}.docx:/content?%40microsoft.graph.conflictBehavior=fail`. WebPath refuses a raw `@`, so it's spelled `%40`; the driver sends it byte for byte, and the grant's pattern matches the decoded name.
- **The body:** `RequestBody.wordDocument(markdown, writerVersion)`, which fixes the docx content type. The driver parses the Markdown once, at the boundary, into is_docx_module's typed document, builds the .docx with a deterministic writer, and records the built bytes' sha256 and the writer version. A test proves a write body never goes out as its own text.
- **The Markdown it accepts** is exactly the dialect the reader writes, so read and write speak one language:
  - headings `#` to `######`;
  - one-line paragraphs, a blank line apart;
  - ordered and bulleted lists, 2 spaces per level, up to 9 deep;
  - GFM tables with equal rows.
- **What it refuses, each with a reason the model hears:** setext headings, lazy continuation, code, quotes, HTML, links, images, and bold, italic or code spans.
- **Parser safety:** the parser is a single linear pass (no recursion, no backtracking) capped at 1 MiB, because its input is model text that a stranger's document could steer.
- **What the writer proves:** stored zip parts, fixed order, fixed dates and no random ids, so the same input gives the same bytes. A property test checks read(write(parse(md))).text == md. Word is checked by hand once per shape.
- **The grant:** a new create-only grant kind in flight_rules. It pins the path pattern, PUT only, the query option `conflictBehavior=fail` as mustCarry (the row names it decoded, `@microsoft.graph.conflictBehavior`; the path itself always spells `%40`, since 0.4.3 refuses a raw `@`; without the option, Graph replaces the file), the docx body case and the writer account. An ordinary make-web-requests grant would also allow replacing files, DELETE, PATCH and upload sessions.
- **What the model hears:** only name, size and webUrl (which needs a sign-in). A 409 means the name is taken: choose another, don't retry.
- **Wasted approvals:** the flight director approves the Markdown, and the driver may refuse it at parse time. Nothing goes out, and the model hears why. Checking before sending would put module code in the loop, which is for later.

## A document's own text is escaped, not read as structure

**You nodded at 21:38 on 23 Dec (coordinator task 139).** Without it, a stranger's paragraph that literally says `[comment c1 by …]`, or starts with `# `, reads back exactly like a real marker or heading. The model can't tell the document's words from the reader's structure, and a hostile document could forge structure the model trusts.
- **The rule, as one sentence in code.** `backslashEscapingSentence`, exported by is_docx_module and quoted here by name only, so the page can't drift from it. In short: a backslash before any ASCII punctuation character marks it as the document's own text. The reader escapes **every `[`** in a document's own text, not just the ones that spell a marker, because a third review round (https://github.com/intersyntactic/docx_module/pull/49, 4f3a21a) found look-alike forgeries: `[comment` with a no-break space, `[Comment`, a Cyrillic `с`. A test proves that a decoder written from the sentence alone reads 300 hostile generated texts back to the original.
- **write_docx undoes the same rule**, as CommonMark does: `\\#` means a literal `#`. So read and write still speak one dialect. `**`, `__`, a backtick and `[x](y)` are refused as formatting even when escaped.
- **Both tool descriptions carry the sentence**, and a test in share_point (is_docx_module ^0.4.0 as a dev_dependency only) fails if either stops containing the constant, so the descriptions and the reader can't drift. read_docx's is done (https://github.com/intersyntactic/share_point_connector/tree/feat/folder-tools-as-data); write_docx gets the same test when it's built.
- **It ships as** is_docx_module 0.4.0, published (https://pub.dev/packages/is_docx_module/versions/0.4.0) and is_docx_reader-v0.1.1. The reader's answer, DocxReadAnswer, is unchanged.

## File names in paths

**New since your ruling.** The tool expression language can't concatenate or encode, so a model-supplied `name` can't reach a path. A new expression case would hit the version trap, since tool_expression 0.4.0 is post-r4.
- **The fix:** `PathTemplate` and `PathSegment` in **is_web_address_vocabulary 0.4.3**. A request's path may arrive on the wire as `{template, fills}`. web_request's reader resolves it in `fromJson` through `PathTemplate.fill`, encodes each fill as exactly one segment, and refuses the whole request on an empty name, `.`, `..`, `/`, `\`, `:`, a control character, a lone surrogate, or one over the length cap.
- **What everyone sees:** after reading, only the concrete WebPath exists. **The flight director decides on that resolved path**, never the template, and its decision entry is where the log holds it. The outcome names the decision rather than copying the path.
- **One rule, one type:** flight_rules' `{name}` hole uses the same `PathSegment`.
- **Hole names stay strings for r4 (your ruling).** The `name` in `{name}` is written by the tool's author in the template; the model supplies only the value, and that value is the `PathSegment`.
- **The suffix:** `.docx` sits in the template's literal part, so nothing else can be addressed. The model passes the name without the suffix.

## Versions

No r4 shared vocabulary takes a new case. is_action_vocabulary 0.5.0 is r5's, and action, conversation and flight_director_entries all pin web_request ^0.13.0.
- **is_web_address_vocabulary 0.4.3**, additive: PathTemplate and PathSegment.
- **is_web_request_vocabulary 0.13.1**, additive: keepTo (saving needs a row's `SavesBodyToFile.upTo` cap, granted only by `GrantedRequest.savingToFile`), readAs (granted only by its own grant), and `{template, fills}` paths if web_address publishes first. **0.13.2**: builtAs for the write.
- **is_flight_rules 0.32.1**, cut from the v0.32.0 tag:
  - the create-only write grant;
  - `SavesBodyToFile? savesToFile` on fetch rows, never on any-address rows (a row that could download any URL to disk is a staging area for whatever the model is talked into fetching);
  - `@`-names in query options;
  - `{name}` on PathSegment.

  The format stays v5: 0.32.0 refuses the new fields, so it fails closed.
- **is_docx_module 0.3.0, then 0.4.0:** the strict Markdown parser, the writer, the reader's caps and archive ^4.7.1; then escaping of a document's own text (with is_docx_reader-v0.1.1).

## Status (23 Dec, 16:05)

- is_web_address_vocabulary 0.4.3 is published and verified (tag on 916f92f).
- is_web_request_vocabulary 0.13.1 is published and verified (tag on 3050aa8): keepTo, readAs and template paths. builtAs, 0.13.2, is next.
- **infra's ENSCAM probe passed (15:56).** Create-only with `%40` answers 201, then 409 for the same name, with the file unchanged, so the blocking write check is met. The tempauth redirect works with no credential. The reader's first empty answer was a 10–13 minute permission propagation delay, so read_docx stays on `/drives` addressing.
- The ENSCAM docx reader and writer apps exist, each limited to the HATest folder. Their secrets are next, from you.
- agent_loop, on feat/web-request-tools from the r4 tag: the write side is done at 83a0681, and the read display at a64c2d6. That covers where a window sits, how to read on, the fingerprint to compare across reads, an offset past the end, and a window too large to keep. 163 tests pass.

## The r4.1 window (infra task 483)

**Readers first.** These parse rules versions or makeups and halt rather than skip:
- the **deck chief**, the **docking station** and the **flight director**, all on flight_rules 0.32.1;
- **agent_loop**, which goes with them.

No driver reads either, and the makeup's wire form doesn't change (tool action inputs are opaque expressions).

- **Step 1** deploys every reader and checks each one is live on the old table.
- **Step 2** writes the new table, as the operator user `is-<agency>-sets-rules`. **Step 2 needs its own go from you.**
- **Rules writes per agency (your 15:20 ruling):** Enspyr gets two (read is tested on Enspyr itself), Hart one, later. Each write is a step 2, with its own go.

**Abort.** Before step 2, abort is the usual rollback of binaries. After it, abort must go *forward*: the logbook only grows, and a 0.32.0 reader halts on the new-format entry, so you write the old table again as a new version and keep the 0.32.1 readers. r4.0 stops being an abort target once step 2 runs. r3's abort survives, on its own frozen logbook. Both aborts are rehearsed on Enspyr first.

## Work, owners and order

1. **is_web_address_vocabulary 0.4.3** (web_address_vocabulary). **Trust boundary.**
2. **is_web_request_vocabulary 0.13.1, then 0.13.2** (the web_request session). **Trust boundary.**
3. **is_docx_module 0.3.0** and the reader program, a bin of it (docx-module-65).
4. **is_flight_rules 0.32.1** (flight-rules-04, built on its r4 branch, 282 tests passing). **Trust boundary.**
5. **The web request driver:** the reader client, the builder, and the outcome fields (web-request-driver). **Trust boundary.**
6. **The flight director:** the new grant kind, and the readingWordText and save lookups (flight_director). **Trust boundary.**
7. **is_share_point_reading 0.7.0:** list_folder, read_docx and write_docx as data, plus their grants. It drops tool_call_handler and docx_module (share_point_connector; list_folder done at 24b80fe).
8. **agent_loop 0.26.x from the r4 tag** (agent-loop-4c):
   - make-web-requests tools run, and their outcome is told as a change (it happened, or why not);
   - read windows show their place and sha256;
   - the dependency moves.
9. **infra** (infra-57):
   - the reader units;
   - the accounts ens-cam-docx-reader and ens-cam-docx-writer;
   - the rules rows (read, write, the exact-origin redirect);
   - the makeup giving the three tools;
   - the r4.1 window.

Order: 1 first, then 2, then 4; 3 alongside. Then 5–8, then 9. Each trust-boundary PR opens with the two lines and the label, and runs `/code-review high` and `/security-review`.

## You, in Entra

Two app registrations on ENSCAM, each with `Files.SelectedOperations.Selected` (application) and a per-item permission on the one ENSCAM test folder: the reader with role read, the writer with role write (and read, if the PUT needs it). Neither gets `Sites.*` or `Files.ReadWrite.All`. infra can script the per-item grants with a short-lived admin token from you.

## Checks against ENSCAM before trusting it (share_point task 35)

- **Blocking for writing:** Graph honours `%40microsoft.graph.conflictBehavior=fail`. A second PUT of the same name must answer 409 and leave the existing file byte-identical (sha256 before and after). **If not, write_docx doesn't ship.**
- `%2F`, `..` and the lookalikes U+2215 and U+FF0F in `{name}` aren't treated as separators.
- An upload's answer is kept only as name, size and webUrl.
- Word opens each shape cleanly, checked by hand.
