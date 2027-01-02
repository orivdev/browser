# Browser profiles

Profiles separate tabs, website cookies/storage, preferences, bookmarks, history and downloads. Personal retains its existing paths and default WebKit store; additional profiles use stable UUID directories and named WebKit stores. Existing saved data belonging to removed features remains at those paths without being opened as an active service.

On Mac, use Profiles → Manage Profiles to create, rename, color, switch, archive or restore. Switching uses the current window and preserves live page/form state. Page operations and open dialogs block switching until finished. An inactive profile cannot present website dialogs or new popups. Archive is recoverable and refuses unfinished downloads or edited forms; Personal and the active profile cannot be archived.

On iPhone, Settings → Choose profile creates/selects local browser profiles. The older mobile profile-name list is read for compatibility, retaining its UUID and website storage. Controllers for unselected profiles are created only when needed for browsing or enabled continuity. When you switch away, Oriv tries to keep only one live page in the previous iPhone profile while protecting edited forms, pinned tabs, private tabs and media. Archiving releases its controller and refuses unfinished downloads or edited forms. Switching works offline without an account. Optional [browser continuity](browser-continuity.md) syncs profile identity, name, color and icon, plus the profile’s regular browser records and preferences. Active selection and archive state remain device-local, as does the device-wide **Allow Web Inspector** setting ([developer tools](privacy.md#developer-tools)); a remote rename never switches the visible profile or joins website stores. Independently created names do not imply the same identity.

[Links from other apps](browser-continuity.md#links-from-other-apps) open by default in new private tabs in the current profile. Each starts signed out and has its own temporary website data. A link that may sign you in or work only once asks first: a profile, or a private tab.

On Mac, File → New Private Window opens a dedicated private session, separate from profile tabs and other private windows. File → New Private Tab puts a tab in the current window. New private windows copy the active profile’s blocker mode, search engine, privacy-layer switches and appearance at creation. Site exceptions, site rules, cookies and history stay in the originating profile.

One-shot **Open on [Device]** requests use the same profile UUID matching as remote tabs. Missing profiles wait for synced metadata; archived profiles stay archived until explicitly restored, and requests expire after seven days. Each delivered page opens as a new regular tab in its matching profile.

Website data follows the [private tab isolation setting](privacy.md#private-tab-isolation). Private permission exceptions belong to the private session and disappear after its last private tab closes. macOS/iOS permissions and system Password AutoFill remain OS-level services. Browser profiles do not create separate operating-system accounts.

Tests cover browser records and recovery, separate WebKit cookies/stores, private-store identity, preserved forms, bookmark persistence and archive/restore. Physical-device, VoiceOver and real-provider acceptance remain separate from local regression tests.

Use **Delete Profile…** from Manage Profiles on Mac or the profile’s touch-and-hold menu on iPhone. You can delete an inactive additional profile, including an archived one. The original Personal profile uses the legacy default website store and is retained. Deletion removes the profile’s tabs, history, bookmarks, preferences, favicons, paused downloads, and named WebKit data store. Files you saved to Downloads or Files remain yours. Deletion follows the profile to other devices through [Browser continuity](browser-continuity.md#what-moves-between-devices).

## Moving private tabs

Right-click a private tab in the Mac sidebar or open its tab menu on iPhone. Choose **Move to Profile**, then a profile, including the current one. Oriv opens the web address in a new regular tab using that profile’s sign-ins. Only visits from then on go into History. To open another private tab instead, use **Keep Private in…** on iPhone and choose a different profile.

Only the address moves. Cookies, browsing history and form text stay behind. Oriv asks before closing a tab that would lose unsent text or stop a private download. Cancel to keep the original tab. Moving the last tab out of a standalone private window closes the window.
