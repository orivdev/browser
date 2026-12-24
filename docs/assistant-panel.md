# Mac assistant panel

The View menu and command bar share ⌃⌘A. With the assistant off, the command opens its Settings pane. The browser creates services lazily through `AssistantServices.make()`. The disconnected implementation can neither save keys nor answer. Debug captures use `ORIV_BATCH_VISUALS=assistant scripts/capture-mac-visuals.sh build/assistant-pictures`.

- Each regular tab owns one in-memory conversation. Closing the panel stops requests. Clearing a conversation, closing its tab or shutting down the controller drops its history. Private sessions and other profiles supply no attachments.
- Only Send, Try Again or a suggested question can start a read. Freeze up to five tabs, check their document revisions and URLs, validate WebKit’s origin, then recheck the whole set before dispatch. Reuse unchanged snapshots. Send the conversation with only the current attachments, once. Earlier chips keep the original page records.
- The reader skips form controls and editable regions. It never wakes a discarded tab or grants agent access. Model text is inert. Only literal HTTP(S) addresses from the person or attached pages can become links. Activation opens a new tab.
- The panel docks inside the browser frame and overlays the page when the toolbar or two minimum-width panes would no longer fit. A web page in full screen keeps the whole viewport.
