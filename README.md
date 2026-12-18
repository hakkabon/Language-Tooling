# Language Tooling

Transport-neutral editor and tooling foundations shared by language kits.

The package owns UTF-16 coordinate mapping, portable completion/navigation/
semantic-index values, deterministic semantic-token encoding, formatting
mechanics, and reusable conformance validation. It does not own a grammar,
parser, AST, name-binding policy, type system, compiler, editor, or LSP
transport.

Dependency direction is one way:

```text
language kits and hosts
          |
          v
  Language-Tooling
          |
          v
 Incremental-Parsing
```

PL/0 and Pascal supply language policy through projections into these values.

## Products

- `LanguageTooling` defines provider sessions, UTF-16 source mapping, editor
  values, semantic graphs and navigation queries, semantic-token encoding, and
  `LanguageToolingDocument`, a revision-validating consumer lifecycle actor.
- `LanguageToolingFormatting` provides deterministic indentation and whitespace
  mechanics. A language kit still decides where indentation and line breaks
  belong.
- `LanguageToolingTesting` validates semantic graphs and semantic-token streams
  without importing a particular language kit.
- `LanguageExperimentProtocol` owns transport-neutral experiment bundles,
  artifact identities, recovery/reuse evidence, and deterministic fingerprints.
  It was extracted from PL0-LanguageKit in Phase 32 and has no language or
  parser dependency.

## Ownership boundary

Language kits own grammar artifacts, lexical and syntactic projections,
binding and type rules, formatter policy, and compiler semantics. Hosts own
transport, UI, document lifetime, and visualization. Shared tooling contains
only mechanisms that are meaningful for more than one language and does not
depend on PL/0, Pascal, ModEdit, or a parser implementation.

PL/0 is the first semantic/navigation adopter: it projects its native scopes,
symbols, and references into `ToolingSemanticIndex`. Pascal is the independent
lightweight adopter: its provider exposes grammar-derived keyword completion
and encoded lexical semantic tokens through `LanguageToolingSession` without
adding a semantic model prematurely.

ModEdit, Grammar-REPL, and Grammar-Workbench now build their consumer adapters
on `LanguageToolingDocument`. The actor owns a provider session and the current
snapshot; it deliberately does not own provider selection, transport, UI, or
document persistence.

## Project-scale services

`LanguageToolingProject` extends that lifecycle to a revisioned collection of
URI-addressed documents. It aggregates diagnostics, reports rebuilt, reused,
and removed documents, and offers one definition, references, and workspace
rename surface to editors, REPLs, workbenches, and language-server transports.

Cross-file policy remains language-owned. A `LanguageToolingProjectResolver`
receives deterministic project snapshots and implements imports, visibility,
overload selection, and project symbol identity. Providers may override the
URI-aware session factory so every location refers to the actual document.

### Definition queries through embedded-language hosts

`EmbeddedLanguageProvider` forwards host definition queries using whole-document
coordinates and preserves the URI passed to `makeToolingSession(documentURI:)`.
Queries before successful analysis, during an update, or superseded while awaiting
a host response are rejected. A failed update invalidates host-query state.
Positions inside active embedded regions are not sent to the host; child
query routing requires its own coordinate and URI mapping and remains separate.

### Provider-driven LSP transport

The optional `LanguageToolingLSP` product contains `LSPFrameDecoder`,
`LanguageServerStdio` and `ProviderLanguageServer`. It is independent of AppKit
and individual languages. The frame decoder and driver are shared with the
LaTeX server; the provider endpoint is used by the Markdown and PL/0 servers.

Configure supported definition queries explicitly and supply a recovery-spelling
closure to enable quick-fix code actions. Terminal categories are never assumed
to be editable text. Actions use client-versioned document edits. Message dispatch
is ordered through `LSPRequestScheduler`; its independent reader can receive
`$/cancelRequest` while provider work is suspended or running. Cancelled queued
queries are skipped, active query tasks receive cooperative cancellation, and
the scheduler returns one `RequestCancelled` (-32800) response. Later document
work waits for the cancelled provider to unwind; cancellation never skips an edit
or forcibly interrupts a synchronous parser. Unknown/completed IDs are ignored. Intake applies backpressure at 256 pending
messages or more than 8 MiB, bounding both tiny-message queues and large buffers.
Single changes retain provider incremental state, while validated sequential
batches use a conservative full replacement. The server reads/writes protocol
pipes only, never source files. See Markdown-LanguageKit/Docs/LanguageServer.md
for the end-to-end trial and client configuration.

### Shared LSP binding and recovery endpoints

LanguageToolingSession now has defaulted Prepare Rename/Rename services and an
explicit declaration-inclusion reference query. LanguageToolingDocument forwards
these after validating its document lifecycle. Existing providers remain source
compatible and unsupported operations stay opt-in.

ProviderLanguageServer can expose these services with `supportsReferences` and
`supportsRename`. The provider owns identifier validation and binding safety;
the wire layer checks UTF-16 positions, rejects overlapping/out-of-source edits,
and returns current-version document changes. Rename is advertised only for
clients supporting versioned edits. LSPCodeActions shares the same negotiation
and diagnostic-linked quick-fix encoding with the LaTeX project server.

### Completion, hover and semantic tokens

Opt in with `features: .init(completion: true, hover: true, semanticTokens: true)`
only when the provider implements those methods. `LSPLanguageFeatures` shares
wire conversion with project servers. Completion uses plain text, optional
provider-owned replacement ranges, standard item kinds and `isIncomplete: false`;
resolve/snippets are not advertised. Hover contents are plaintext, never executed
or treated as trusted HTML. Semantic tokens expose full-document results with
an explicit standard legend and declaration/readonly modifiers; range and delta requests are not
advertised. Streams are checked for UTF-16 boundaries, positive lengths, valid
legend indices, single-line bounds and non-overlap before publication.

`SemanticTokenEncoder.encode(_:source:resultID:)` splits absolute provider tokens
at CR/LF boundaries. Embedded providers merge host and child classifications;
completion/hover currently delegate to the host only, excluding child regions.
Use `LanguageServerStdio.run` for cancellable stdio, or retain a
`LSPRequestScheduler` for an in-process framed client. Calling a server's
`process` serially by itself cannot deliver a cancellation while it is busy.
Mutating analysis remains ordered; cancellation does not claim parser preemption.

For a deterministic active-cancellation pipe test (including exit without closing
stdin), build the test-only probe and run its client:

```sh
swift build -c release --package-path Tests/TransportProbe --jobs 2
python3 Scripts/lsp-cancellation-smoke.py Tests/TransportProbe/.build/release/Probe
```

The probe is not part of the shipping products. Its suspended query provides a
readiness barrier, so the test cannot pass by racing cancellation against an
already-completed fast request.

### Semantic query ownership

`ToolingSemanticIndex.reference(at:)` returns a reference occurrence only;
`symbol(at:)` additionally recognizes declarations. Both use the same inclusive
caret-boundary convention and reference precedence. The index is an immutable
value. Language kits can retain one final index per analysis rather than rebuild
its arrays and lookup dictionaries on every navigation request.

PL/0 and Pascal retain their final index in their semantic model. PL/0's typed
symbol table preserves compiler-only facts; scope traversal and shadowing queries
belong to this shared index. No serialized index fields or binding rules change.
