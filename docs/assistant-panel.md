# Ask about this page on Mac

The assistant is off until you turn it on in Settings → Assistant. Press ⌃⌘A or choose **Ask about This Page** in the View menu, the page menu (…) or the command bar. If it’s off, Oriv opens Settings.

## Choose who answers

Check the model and destination under the question before you send. Use that menu to change the model for this conversation. If the model becomes unavailable while you’re writing, Oriv keeps your draft and waits for you to choose another model or for the original one to return.

- **Apple Intelligence** answers on your Mac. Nothing leaves it and you don’t need a key. For a long page, it samples different sections for an overview or looks for passages that match a specific question. A note under the answer tells you when it read only parts of a page. It can miss exceptions or be misled by instructions on a page. Check important details in the original. Settings tells you if Apple Intelligence is off, still downloading or unavailable on your Mac.
- **Claude** sends your question, earlier questions and answers, and the title, address and readable text of each attached page directly to Anthropic.
- **GPT with an API key** sends the same information directly to OpenAI and uses API billing.
- **ChatGPT plan** sends the same information directly to OpenAI and uses your plan or credits. Oriv asks OpenAI to turn off response storage for both choices.

There’s no Oriv server in between. To use API billing with Claude or GPT, add your own API key in Settings → Assistant. Oriv saves it in this Mac’s Keychain without syncing it. The service bills you and keeps data under its own terms. For example, [Anthropic generally requires 30 days of retention for Claude Opus 5.6](https://platform.claude.com/docs/en/manage-claude/api-and-data-retention#model-specific-data-retention-requirements). Some organizations qualify for zero data retention.

## Use your ChatGPT plan

OpenAI offers this for eligible ChatGPT Plus and Pro accounts. In Settings → Assistant, turn on **Ask about this page** and choose **Continue with ChatGPT**. Check that you’re signing in at auth.openai.com. Choose your account and workspace and allow Oriv to use your plan. You can cancel or close the sign-in window. If you declined, use the same button to try again.

Choose a model marked **ChatGPT** as the default or under your question. Check the account shown there before sending. The list depends on your account. You can add another account or workspace in Settings. When two share an email, the later one has a number. Sign-in doesn’t change an existing default.

If you reach a limit, choose **Manage usage**. Check both your plan and Oriv’s limit in ChatGPT settings. Choose **Resume requests** when you’re ready, then send again. Oriv won’t charge an API key automatically.

Choose **Disconnect** in Assistant settings to sign out. If Oriv can’t confirm disconnection, disconnect Oriv in ChatGPT settings too. If access expires, select your saved account and choose **Continue with ChatGPT** again.

## Choose what to share

The current page is attached. Click × next to its title to remove it, or + to add another open tab. You can attach up to five pages from the same profile. Private tabs and windows are excluded.

Type a question and press Return, or click a suggested question to send it immediately. Only sending a question or trying again starts a read. Oriv skips hidden text and form fields. A signed-in page can still contain private information, as can its address. If a tab moves to another page during the read, Oriv stops before sending.

Each question shows the pages it used. Follow-ups reuse the text already read. If the page has changed, Oriv marks it **Updated** and reads it again when you send. Removing a page leaves it out of the next request. Earlier answers can still quote it. **Start a new conversation before changing services** if you don’t want to share the earlier conversation with the new service.

## Stop or start over

Press Esc to stop an answer, or use the pencil to edit and resend your last question. Closing the panel stops the answer and keeps the conversation in its tab. Oriv never saves conversations to disk. Choose **New Conversation**, close the tab or quit Oriv to clear it. Clearing a conversation can’t recall anything a service already received.
