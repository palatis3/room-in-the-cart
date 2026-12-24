# Optional receipt line assistance

The iPhone receipt editor offers local OCR and manual entry first. An enrolled adult organizer or the currently assigned shopper can request a suggestion for one line. Opening the editor checks availability without sharing receipt text. The adult can redact the excerpt before each submission. The provider receives only that excerpt and its page and line numbers. The app keeps the original wording and links an accepted suggestion back to the same editable row.

The authenticated service route is `/v1/households/{id}/receipt-assistance`. A GET returns the version and availability. A POST requires explicit consent, version 1, a request UUID, an issuance timestamp in milliseconds, a page from 1 to 20, a line from 1 to 200 and up to 512 UTF-8 bytes of selected text. Requests expire after five minutes. A retry uses the same UUID. Once the service reserves a request, it allows one submission to the provider, including when the original outcome is uncertain.

The adapter uses a fixed HTTPS Responses endpoint with a strict JSON schema, `store: false`, an empty tool list and a 384-token output limit. It accepts a tentative food name and an explicit printed quantity/unit pair. Unknown fields can be null. The service checks the source coordinates and requires the quantity and unit to appear together in the selected wording. The iPhone separately verifies the submitted request identity and source. A shopper can confirm that quantity as received. The ordinary receipt review still determines usable stock, paid totals and whether to add or link a physical batch. [OpenAI Structured Outputs](https://developers.openai.com/api/docs/guides/structured-outputs) and [Responses API](https://developers.openai.com/api/reference/resources/responses/methods/create).

## Operational configuration

Assistance defaults to unavailable. The server reads `RECEIPT_ASSISTANCE_ENABLED`, `RECEIPT_ASSISTANCE_MODEL`, `RECEIPT_ASSISTANCE_API_KEY`, `RECEIPT_ASSISTANCE_ACCOUNT_DAILY_REQUESTS`, `RECEIPT_ASSISTANCE_DAILY_USD_MICROS` and `RECEIPT_ASSISTANCE_MAX_REQUEST_USD_MICROS` at startup. A missing or invalid setting keeps the adapter unavailable. Setting the enable switch to false and restarting disables new submissions. Manual receipt review and private Free acquisition remain available.

Before live use, the operator must approve a specific model, verify its provider retention terms and set a conservative full-request reservation in millionths of a US dollar at that model’s applicable rates. The service transaction reserves this entire amount before submission. The daily ceiling applies to the reserved amount across accounts and instances. Separate per-account counts and a request identity prevent a retry from creating a second chargeable submission. These reservations use the existing PostgreSQL rate buckets and their cleanup. They contain only opaque keys, timestamps and counts. The application and service keep excerpts and suggestions in transient request state. Provider retention depends on the account and provider terms.

The qualification suite injects a mock transport and uses a disposable local database. No live provider account is needed to run it.

## Optional photo crop

The receipt editor can also show a local grayscale preview of the selected rectangle. The shopper can use Vision’s text instead, remove the crop or explicitly send the preview with the redacted excerpt. A crop contains up to 768 × 240 grayscale pixels. The payload carries the dimensions and exactly one byte per pixel. The service encodes those pixels as a PNG, with no photo metadata, and attaches it to the fixed Responses request. Quantity read from the crop remains a proposal for comparison with the visible image. [OpenAI image inputs](https://developers.openai.com/api/docs/guides/images-vision).

Image assistance requires a separately approved `RECEIPT_ASSISTANCE_MAX_CROP_USD_MICROS` reservation that includes image input cost. Without it the editor offers text only. Both formats share the same per-account and daily budgets.

## Reviewed recipe and price images

The recipe photo, shelf label and checkout screenshot editors can request a reading of one selected crop through `/v1/households/{id}/capture-assistance/{purpose}-line`, where the purpose is `recipe`, `shelf` or `checkout`. These routes use the same account checks, per-request consent and crop budget. They accept the previewed crop and an optional redacted excerpt. The versioned response identifies the source line and provides its literal wording or an explicit unknown. The editor preserves the original OCR and the provenance of a reading the shopper accepts. Recipe fields, shelf-price basis and currency, checkout amounts and charge inclusion each still require ordinary review.

## Separately consented voice lists

Ordinary dictation uses the iPhone's on-device recognizer. Optional online transcription starts a separate, temporary recording only after the adult selects it. The adult can listen to the exact recording, discard it or send it. The iPhone captures up to 30 seconds of 16 kHz mono PCM in memory. The app clears the samples on successful transcription, dismissal or access loss. An idle preview expires after five minutes. The service wraps those samples in a metadata-free WAV file and sends the file and selected language to the fixed Audio Transcriptions endpoint. It requests JSON output, accepts bounded text and returns the original request identity and language. A reviewed transcript remains an editable candidate. Confirming the list and adding its items use the existing staged import and its replay checks. [Audio Transcriptions API](https://developers.openai.com/api/reference/resources/audio/subresources/transcriptions/methods/create).

The authenticated route is `/v1/households/{id}/capture-assistance/transcription`. GET checks availability without audio. A POST requires its own recent consent, request ID, sample count, language and the exact samples. The response handler aborts after 15 seconds or on client disconnect. This route requires the main assistance configuration plus `VOICE_ASSISTANCE_ENABLED`, `VOICE_ASSISTANCE_MODEL` and `VOICE_ASSISTANCE_MAX_REQUEST_USD_MICROS`. Its separately priced worst-case reservation uses the same global daily money ceiling, adult account count and duplicate-request guard. Qualification exercises a synthetic recording and a mock provider.

## Reviewed natural-list wording

The private pickup list's item review offers online wording help to an enrolled adult organizer or assigned shopper. The adult selects and can redact up to eight excerpts before each request. OpenAI receives the selected language (`en` or `es`), the excerpts and their opaque line IDs. The response can propose a name, purpose or exclusion quoted from each line. The adult selects proposals, edits the resulting drafts and confirms them in the existing list review. Quantities, pack counts, pickup and existing restrictions continue to come from that review. Offline editing works throughout.

`GET /v1/households/{id}/language-assistance/natural-list` reads availability. `POST` uses a fresh consented request. In addition to M1 configuration, `LANGUAGE_ASSISTANCE_MAX_REQUEST_USD_MICROS` sets the worst-case reservation for a 16 KiB request and 1,536 output tokens. Omitting it keeps this purpose unavailable. The existing per-account and global daily budgets are shared with other capture assistance. Timeout is ten seconds. Responses are bounded at both the service and client, and returned text is checked against the selected line. The eligibility checks run before submission and again before the reply leaves the service.

The synthetic English and Spanish fixtures require exact source IDs and wording, zero extra items or fields, rejection of missing consent and refusal after authority loss. They exercise the contract without a provider call. A live accuracy, correction-burden, latency and cost comparison with deterministic capture remains an activation evaluation.

## Optional pantry dinner ranking

`GET /v1/households/{id}/language-assistance/pantry-ideas` keeps its version 1 availability envelope for all clients. This check sends no ingredients. The ranker has its own opt-in switch and budgets. Enabling other language assistance does not enable it.

Each `POST` requires fresh adult consent. The service accepts only `version`, a UUIDv4 `requestID`, `issuedAt` in milliseconds, `consent` set to true, `locale` set to `en` or `es`, and `ingredients` containing two to eight distinct public codes. The 1 KiB limit and five-minute consent lifetime apply to both versions. Both draw from the same pantry budget and one-time request pool. A client cannot retry a spent request ID by changing versions.

| POST version | Public dishes | Ingredient codes |
| --- | --- | --- |
| 1 | Original d01–d15 | Original vocabulary only |
| 2 | Original d01–d15 plus d16–d29 | Adds `spinach` and `ready_peas`. Ordinary `peas` remains a separate form. |

The provider receives the selected locale, sorted public ingredient codes and the complete public catalog for that version. The service sends no names, quantities, original wording, private recipes, preferences or identifiers. It accepts up to three distinct dish codes from that version, each matching at least two selected forms. The result echoes the submitted version and request ID. If no dish qualifies, the service returns an empty list without a provider call or daily charge. A match suggests an idea. The device still checks ingredient forms, amounts, restrictions and equipment.

The mocked contract tests in `tests/pantry-ideas.test.mjs` exercise both versions without provider access. Keep the ranker disabled until the expanded public template and existing cost reservation have been reviewed.

## Reviewing language suggestions

Each purpose shares the natural-list endpoint shape, adult enrollment checks and daily budgets. The app shows the selected text and requests consent for that submission. An unavailable service or a cancelled request leaves the ordinary editor available in English and Spanish.

| Purpose | Adult-reviewed result |
| --- | --- |
| `natural-list` | The adult reviews wording against its source line and confirms the regular list draft. |
| `receipt-alias` | A proposed match selects an offered spelling in the existing private alias review. |
| `request-duplicate` | A proposed basket line opens the ordinary link review. The service checks the assigned shopper, request and visible lines on each side of the provider call. |
| `foodkeeper-match` | A proposed public catalog ID opens the selected entry for review. Its storage guidance comes from the local catalog. |
| `meal-explanations` | Suggested reasons must be among those offered for that eligible dinner. The app displays the current stock and cost facts. |
| `meal-preference` | A soft dislike or preferred brand can be added to a private preference draft or, by an authorized organizer, to the current household preference draft. OpenAI receives only the typed note and its request metadata. The organizer separately reviews and saves shared changes with the current profile revision and grant. |
| `meal-feedback` | A proposed reaction can be added to the editable private feedback draft. |

## Comparing a future model with the local editor

Use paired, labeled English and Spanish cases before selecting a production model. The baseline is the same app build with local OCR, document extraction or on-device dictation. Give each path the same permitted source. Keep the answer key and resulting notes free of personal data. Score each language and source type separately.

| Source | Example and expected review |
| --- | --- |
| Receipt line | “Pears 0.75 lb” and “PERAS 0,75 lb” should suggest the printed quantity and unit. The shopper separately confirms what arrived. |
| Digital receipt | “Service fee $3.25” and “Descuento $2” are charges. Neither is acquired food. Preserve the page and row through review. |
| Partial or blurred text | “03/04” and an unreadable weight should stay ambiguous. Record an abstention independently from a wrong suggestion. |
| Recipe image | “2 tbsp oil” and “2 cucharadas de aceite” should retain the printed quantity, unit and ingredient. A partially cropped instruction can be left unknown. |
| Shelf image | “Members 2 for $5” and “Socios 2 por $5” should preserve the condition. A lone dollar sign leaves the currency unresolved. |
| Checkout image | “Tax at pickup” and “Propina adicional” supply wording only. Unknown amounts and the relation to the total remain available for manual review. |
| Voice list | “Milk and bread, no peanuts” and “Leche y pan, sin cacahuates” should retain the exclusion in the transcript. The adult confirms individual items in the existing list review. |

Freeze examples, expected fields, visual/audio conditions, language, app revision and the exact provider configuration before collecting results. Record correct supported fields divided by labeled fields, explicit unknowns, unsupported assertions, edits required before ordinary confirmation, elapsed time and estimated USD per task at the checked model rate. Count a timeout, refusal or rejected reply even when manual recovery succeeds.

Proposed pilot targets are zero unsupported facts accepted by the app, 100% correct request/source binding, no loss of an explicit exclusion, and no increase in incorrect fields in either language. For a source type to justify offering remote help, target at least one fewer manual correction across each five comparable hard examples. Compare paired latency with the 10-second image/text or 15-second audio request deadline and report the observed maximum cost against the configured per-request reservation. These are proposed decision thresholds for an operator-run evaluation.

Offline qualification established authorization, source binding, local playback/OCR, correction, refusal, cost reservation and replay behavior. The mock replies supply known text. There are no comparative provider accuracy, real latency or billed-cost results from these runs. Before enabling the adapter, the operator also needs to reconcile published policy language with the chosen provider's actual retention and deletion terms.
