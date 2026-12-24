# Assistant engine

The panel supplies an ordered conversation to `AssistantEngine.answer(_:model:)`. Keep the same message and attachment values for earlier turns. The last message must be from the person. The engine has no browser access, tools, or history store. The caller owns page extraction, consent, display and clearing the conversation.

The stream yields `.thinking`, incremental `.text` and, for a truncated answer, `.cutShort`. Cancel the task iterating the stream to stop the request. A thrown `AssistantProblem` means the answer failed. In particular, discard any provisional text on `.declined`. A provider can refuse after streaming has started. Never render remote images or run markup from an answer.

## Data flow

- **Apple Intelligence** uses Foundation Models on the device and the same availability check as Page Summary. No network request or API key is involved. Earlier questions and answers become native transcript entries. Each time, the engine reads the supplied attachments against the latest question. It sends the selected material to the local model first, then the question and a short instruction in a separate paragraph.
- **Anthropic** receives a Messages request at `https://api.anthropic.com/v1/messages`. Opus and Sonnet opt into [server-side fallback](https://platform.claude.com/docs/en/build-with-claude/refusals-and-fallback/server-side-fallback). Another Anthropic model can continue the answer. The interface carries visible text only, so the next turn replays that text without thinking, signatures or [fallback blocks](https://platform.claude.com/docs/en/build-with-claude/refusals-and-fallback/server-side-fallback/responses).
- **OpenAI** receives a Responses request at `https://api.openai.com/v1/responses` with `store: false` and truncation disabled. The engine uses the person’s API key. It has no ChatGPT sign-in or server-side conversation ID.

Both remote services receive the system instructions and the entire supplied history, including earlier answers, questions and attached pages. Switching services with the same conversation sends that history to the new service. A page includes its title, address (without URL user information), supplied text and any excerpt warning. Query strings, fragments and the page itself can contain private information. Each request goes directly to the selected provider, which sees the network address and applies its own billing and data policies. Disabling response storage does not disable provider prompt caching or guarantee zero retention.

Cloud requests mark each page using its random attachment UUID and escape the page fields. Reusing the UUID, a fixed system prompt and page-first ordering keeps the prefix stable. Anthropic gets [ephemeral breakpoints](https://platform.claude.com/docs/en/build-with-claude/prompt-caching) on the first four turns containing pages. OpenAI uses [automatic prefix caching](https://developers.openai.com/api/docs/guides/prompt-caching). Cache hits depend on the provider and prompt length.

The local prompt encloses each reading in double brackets and replaces those characters in all page fields. Neither kind of boundary can guarantee that a model ignores malicious instructions.

`AssistantKeychain` saves a generic password per cloud service, outside the vault, without sync or a shared access group. Local Mac builds without an application identifier use the login keychain as in `DeviceVaultKeychain`. Saving validates the format locally. Only a request reads the credential for use in a header. Each attempt uses a new ephemeral session without cookies, response cache, credential storage or redirects. The engine never returns provider messages, reasoning or raw transport errors.

## Limits and changes

For Apple Intelligence, reserve space for the entire dialogue and page metadata. Share up to 2,600 bytes of reading across the attached pages. For an overview or a question with no matching passage, sample the opening, middle and end plus sections chosen with Page Summary’s splitter. For a specific question, rank sentences by shared words and numbers. Restore the selected sentences to reading order and mark excerpts. Selection can miss important details or exceptions.

The local model gets at most 160 response tokens. The panel shows a thinking state while the engine waits for a sentence. Repeated text, long copies or boundary marks stop generation. If nothing was shown, an unusable answer or a full context permits one new attempt with a tighter instruction and a smaller reading. The engine never switches to a cloud model.

Remote requests reserve 64,000 output tokens. The local check conservatively counts one input token per UTF-8 byte plus framing, so it can reject some requests a provider would accept. No turns or cloud page text are shortened. The service’s structured errors and termination events remain authoritative. A missing terminal event fails the answer. Only a busy response before visible text permits one automatic retry. Delays above one second go back to the panel.

To add a model, check [Claude’s catalogue](https://platform.claude.com/docs/en/models/overview) or [OpenAI’s catalogue](https://developers.openai.com/api/docs/models), then add its service, exact ID and display name in `AssistantEngine.models`. The first entry for each service is the default. Check the context and output sizes, low effort support and fallback eligibility in `AssistantRequest.make`. If the provider changes its protocol, update `AssistantStream` against the [Messages stream](https://platform.claude.com/docs/en/build-with-claude/streaming) or [Responses events](https://developers.openai.com/api/reference/resources/responses/streaming-events). Extend the package fixtures before enabling it.

Run `swift test --package-path Packages/BrowserKit --filter Assistant`. The tests use a fake local model, a disposable keychain service and URLProtocol replies. They need no provider account.
