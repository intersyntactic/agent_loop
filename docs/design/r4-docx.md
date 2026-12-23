# r4 docx: read, summarise and write Word documents

For Nick. Agreed so far with share_point_connector, flight_director, flight-rules-04, web-request-driver, docx-module-65 and infra-57 (23 Dec 2026). Nothing is built. Tested on Enspyr with ENSCAM; Hart once Bedrock works.

## What you decided

**Ruled 14:50 on 23 Dec (via the coordinator): 1 is A, 2 is yes, 3 is yes. Entra (5) is with infra-57.**

## The decisions as put

1. **Where a stranger's .docx is parsed in r4.** The three options are below. I recommend A. A replaces, for r4, the read design you agreed with docx-module-65 on 16 Dec (its task 106). That design is D below, and it stays the way to go later.
2. **Tools may write.** A session-agreed rule from 24 Nov (not yours) says no tool may make web requests or write. This lifts it for one new, narrow grant: create a .docx in one folder, never overwrite.
3. **The version plan**: additive changes only, an r4.1 deploy window, and flight_rules renumbering its held releases.
4. ~~What the log keeps of a read~~: **ruled 14:48 on 23 Dec** (web-request-driver task 154): the record keeps what reached the model, and a document is recorded by its sha256, never its bytes. A and D both meet this; S doesn't.
5. **Entra**: two new app registrations on ENSCAM. Only you can do it.

## Read

The model calls `read_docx(name, offset, maxChars)`. It's a tool sent as data by share_point, with one action: a fetch.

| | A: reader service (recommended) | D: fetch-to-file plus programs (your 16 Dec design) | S: a program in a program-driver suit |
|---|---|---|---|
| How | The web driver fetches the bytes, hands them to a new docx reader over a local socket, and records only the returned text window | The fetch saves the bytes to a per-trajectory folder by sha256; docx_text, docx_outline and docx_part read the file | The fetch keeps the bytes in the logbook; a reader program runs in an existing suit |
| Where parsing runs | A fresh process per document: no network, no credentials, 256 MiB, 10 s | A program run by the program driver, as the trajectory's OS user | A suit |
| Bytes in the logbook | No | No | Yes, up to 16 MiB per read |
| Model calls per read | 1 | 2 (fetch, then read; the model sees a sha256 reference) | 2 |
| New parts | The reader program and a socket-activated unit (infra: about half a day) | A per-trajectory store, its owner and group, and deletion when the trajectory closes (deck_chief or the driver); a read-only bind of the store into suits; the driver's keep-to-file (about a day) | The suits' programs folder is empty by design, so this is the first real program install; suits have an open defect (infra task 471) |
| Confinement of the parse | Per document: its own process, 256 MiB, 10 s | Per suit, not per program: no network in contained mode, but no MemoryMax and a 600 s default, and every program in the suit sees the whole suit home | Same as D |
| Fits r4 | Yes | Additive. Keep-to-file was cleared at 14:48 on 23 Dec (task 155: `ProposedRequest.fetchingToFile`, `SuccessfulResponse.savedFile` in web_request 0.13.1), so what's left is the store's user and group (deck_chief, infra-57), the first program install, and MemoryMax on the suits | No: ruled out by task 154, since it copies whole documents into the log |

**Why A, and when D instead:** if you want one route for every document format and for outline and part reads, D is the long-term shape, and keep-to-file now exists for it. A is still the smallest change that keeps a stranger's zip away from both the keys and the log, with one model call per read and per-document confinement. D's parse is confined per suit, with no memory limit until infra adds one. The web driver holds every account's credentials, so parsing in it was ruled out by web-request-driver, share_point and the coordinator. A bends the design doc's "drivers never call each other". The reader isn't a driver, since it has no effects, and **the flight director's decision on the fetch is the whole authorisation for the parse**: the reader can refuse but never widen. It refuses an input over 16 MiB, total expansion over 64 MiB, any one entry over 32 MiB, more than 2,000 entries, an expansion ratio over 100:1 (checked while streaming), XML deeper than 256, any DTD or external entity, and anything taking over 10 s. The driver treats its answer as untrusted: a byte cap, a timeout, strict UTF-8, and a check of the reader's uid on connect. If the reader refuses or is down, the fetch is recorded as StoppedPartway with no body.

**Fail-safe pairing.** `WebFetch.readingWordText(...)` always sets `keep=text`, so a program that ignores the new `readAs` field keeps nothing: the zip isn't valid UTF-8 and is refused. The bytes are never kept by mistake.

**If D: the saved file is outside every file grant.** The store is per trajectory and readable only by that trajectory's docx programs, by sha256, and it lies under no root the file driver's ordinary read grants cover. Otherwise downloads become a way in that the file rules never see. The effective save cap is the smaller of the row's cap and the driver's 16 MiB; past it nothing is written.

**Paging.** Each window records the sha256 of the bytes it was cut from. The next call carries that sha256, and if the file changed, the read says so rather than returning text from a different document at a stale offset.

**Fetching.** The fetch is `:/content`, which answers 302 with a tempauth link on the tenant's SharePoint host. The rules need a redirect row for that tenant's **exact origin** (e.g. `https://<tenant>.sharepoint.com`, or `-my.` for OneDrive), never a wildcard, and the window is cut from the final body.

## Summarise

The model does it. No tool.

## Write

The model calls `write_docx(name, document)`. That's a data tool whose one action is make-web-requests: a PUT to `/drives/{d}/items/{folder}:/{name}.docx:/content?@microsoft.graph.conflictBehavior=fail`.

- **The writer**: is_docx_module 0.3.0 (docx-module-65), about 400–600 lines.
  - **Input**: a typed document: heading, paragraph, list item (ordered, depth), table. Markdown is parsed into it once, at the boundary. No bold or italic in r4, since the reader drops them, so they'd never read back.
  - **Deterministic**: stored, uncompressed zip parts, a fixed part order, fixed timestamps and dates, and no random ids. Same document plus same writer version gives the same bytes.
  - **Caps**: on input size, and on output (16 MiB).
  - **Text that looks like markup**: refused or escaped, so a paragraph reading "# x" or "[comment c1…]" can't read back as a heading or a marker.
  - **Tests**: a property test that read(write(doc)) equals render(doc), plus one hand check in Word per shape. CI has no Word.
- **Where it runs**: in the web driver. Its input is a document the flight director already allowed, so it carries no hostile input. `RequestBody.wordDocument(...)` fixes the docx content type and names the writer version. The driver records the built bytes' sha256 and the writer version in the outcome. A test proves a write body never goes out as its own text, the write-side fail-safe.
- **Who proposes and who decides**: agent_loop proposes the write from the tool call. The flight director decides it against **a new grant kind** in flight_rules: a path pattern with `{name}.docx`, PUT only, `@microsoft.graph.conflictBehavior=fail` as a **mustCarry** query option (without it, Graph's PUT replaces an existing file), the docx body case pinned, the writer account pinned. An ordinary make-web-requests grant would also allow replacing files, DELETE, PATCH and upload sessions. It checks only an address prefix.
- **What the model hears**: only the name, size and webUrl (which needs a sign-in). Never downloadUrl, ids, eTags or createdBy. A 409 means the name is taken: choose another, don't retry.
- **Pre-send check**: the flight director can't yet verify the driver's release (its task 115), so for r4 the check is recorded after sending. Checking the sha256 before sending needs agent_loop to run the writer, which puts module code in the loop. That's for later.

## Versions

None of r4's shared vocabularies can take a new case: is_action_vocabulary 0.5.0 is r5's, and action, conversation and flight_director_entries all pin web_request ^0.13.0.

- **is_web_request_vocabulary 0.13.1 and 0.13.2** are additive only: new optional fields (`keepTo`, then `builtAs`, and `readAs` if you pick A), named factories and standalone classes, with no new enum value or sealed case. Nothing that pins ^0.13.0 has to move. (0.14.0 is held by draft https://github.com/intersyntactic/web_request_vocabulary/pull/45.)
- **is_flight_rules 0.33.0, or 0.32.1** (flight-rules-04 is checking: twelve packages pin ^0.32.0, and a patch would spare them a move if the new grant kind and field don't break their switches) is cut from the v0.32.0 tag, with the new grant kind. Main's held 0.33.0 becomes 0.34.0 and r5's becomes 0.35.0. That needs your go. The rules format stays at v5 plus the new kind (v6 is r5's post shapes); infra and you to confirm.
- **An r4.1 window on syd.** Old strict readers refuse the new keys, so everything that reads them is redeployed together: agent_loop, the flight director and the web request driver (proposals with the new fields); the **deck chief** (it reads every rules version, `RulesTable.fromJson` in packages/service/lib/src/run.dart:336) and the **docking station** (its write-rules-version command parses the table), both because flight_rules 0.32.0 refuses a table with the new grant kind or `savesToFile`; the rules tables; and the new reader. Tool action inputs inside a makeup are opaque expressions to `TrajectoryMakeup.fromJson`, so the new web request fields don't touch the deck chief or the docking station. For these programs the abort point becomes r4.0; r3's abort stays as it is.

## Work, owners and order

1. **is_document_vocabulary 0.1.0**, a new repo intersyntactic/document_vocabulary, depending only on checked_json (docx-module-65). Document is at least one block: Heading (level 1–6), Paragraph, ItemList (ordered or bulleted, with nesting as a tree up to 9 deep) and Table (equal row widths). Text is a single line. It also exports the JSON Schema that write_docx offers the model, kept in step with fromJson by a test. **Gap:** is_tool_definition_vocabulary 0.13.1's `Schema<T>` has no pattern, no union of object shapes and no recursion, so a tool can't declare this input with it; share_point's write_docx needs a raw-JSON-Schema input in the tool definition. That's another r4-line change, to be settled with the coordinator. The write request carries the document, so it can't live in is_docx_module.
2. is_docx_module 0.3.0: the writer takes that document; archive ^4.7.1; caps on total size, entry count and depth (docx-module-65).
3. is_web_request_vocabulary: **0.13.1** is keepTo only (being built, cleared by task 155); **0.13.2** adds builtAs, after (1) and your go on writing. In both, only a dedicated grant can grant the new field. **Trust boundary.**
4. The docx reader program, a bin of is_docx_module (docx-module-65), released and tagged, then its units on syd (infra-57).
5. is_flight_rules 0.33.0 (flight-rules-04): the new create-only write grant, and **an explicit per-row opt-in for saving to file**: a fetch grant row holds `SavesBodyToFile? savesToFile` (the vocabulary's type, `upTo(mostBytes)`, at most 16 MiB). Null means the row never saves, and the flight director can call `GrantedRequest.savingToFile` only with a row's rule. **Never on any-address fetch rows** in r4: a row that could download any URL to disk would be a staging area for whatever the model is talked into fetching (your ruling to widen it later). The format stays v5: a 0.32.0 reader refuses the new fields, so it fails closed. **Trust boundary.**
6. The web request driver: reader client, builder and outcome fields (web-request-driver). **Trust boundary.**
7. The flight director: deciding the new grant kind (flight_director). **Trust boundary.**
8. is_share_point_reading 0.7.0: list_folder, read_docx and write_docx as data tools and their grants. It drops tool_call_handler and docx_module (share_point_connector).
9. agent_loop 0.26.x from the r4 tag: runnableTools accepts make-web-requests tools and shows their kept fields; dependency moves (agent-loop-4c).
10. infra: two accounts (ens-cam-docx-reader, ens-cam-docx-writer), rules rows (read, write, redirect), the makeup giving the three tools, and the r4.1 window (infra-57).

Steps 1–3 go in order first, then 4–9 in parallel, then 10. The four trust-boundary PRs each open with the two lines and the label, and run `/code-review high` and `/security-review`.

## You, in Entra

Two app registrations on ENSCAM, each with `Files.SelectedOperations.Selected` (application) and a per-item permission on the one ENSCAM test folder. The reader gets role read; the writer gets role write (and read, if the PUT needs it to resolve the folder). Neither gets `Sites.*` or `Files.ReadWrite.All`. infra can script the per-item grants if you hand it a short-lived admin token. You paste the secrets yourself.

## Checks before trusting it

- Against ENSCAM: whether Graph treats `%2F` in `{name}` as a path separator, and whether `{name}` can be `..` (WebPath) (share_point, flight-rules-04).
- Whether an upload's answer carries downloadUrl (keep it out either way).
- That Word opens each shape cleanly, checked by hand.
