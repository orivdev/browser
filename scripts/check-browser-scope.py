#!/usr/bin/env python3
"""Static build-scope guard; not a substitute for a network privacy audit."""
from pathlib import Path
import plistlib
import re

root = Path(__file__).resolve().parents[1]
failures = []
for relative in ('Apps', 'Packages/BrowserKit/Sources'):
    for path in (root / relative).rglob('*.swift'):
        text = path.read_text()
        if relative == 'Apps' and path.name not in {'Theme.swift', 'Theme+macOS.swift'}:
            if re.search(r'\b(?:hex\(0x|Color\(red:|design:\s*\.serif)', text):
                failures.append(f'{path.relative_to(root)} uses a raw theme color or decorative serif')
        transport = path.relative_to(root).as_posix() == 'Packages/BrowserKit/Sources/BrowserEngine/ContinuityCloudTransport.swift'
        timing_probe = (path.relative_to(root).as_posix() == 'Apps/Shared/SyncTimingProbe.swift'
                        and text.startswith('#if DEBUG\n') and text.rstrip().endswith('#endif'))
        relative_path = path.relative_to(root).as_posix()
        # Oriv Passwords: the vault's own iCloud zones and this device's copy of its key.
        vault_cloud = relative_path == 'Packages/BrowserKit/Sources/OrivVault/VaultCloudKitTransport.swift'
        vault_keychain = relative_path == 'Packages/BrowserKit/Sources/OrivVault/VaultKeychain.swift'
        cloud_allowed = transport or timing_probe or vault_cloud
        if re.search(r'^(?:@preconcurrency )?import (ProductivityKit|AssistantKit|EventKit)\b', text, re.M) or (not cloud_allowed and re.search(r'^(?:@preconcurrency )?import CloudKit\b', text, re.M)):
            failures.append(f'{path.relative_to(root)} imports a retired service')
        # Page summaries and the assistant use Apple's model on the device, with no tools and no cloud model of Apple's.
        if (re.search(r'^(?:@preconcurrency )?import FoundationModels\b', text, re.M) and relative_path not in {
                    'Packages/BrowserKit/Sources/BrowserEngine/PageSummary.swift',
                    'Packages/BrowserKit/Sources/BrowserEngine/Assistant/AssistantDevice.swift'}
                or re.search(r'PrivateCloudCompute|LanguageModelSession\([^)]*tools:', text)):
            failures.append(f'{path.relative_to(root)} uses a language model outside page summaries and the on-device assistant')
        # Profile preferences go through SessionFactory's named defaults, never the app domain.
        for key in re.findall(r'@AppStorage\s*\(\s*([^,)]+)', text):
            if key.strip() != 'SidebarGlassOpacity.preferenceKey':
                failures.append(f'{path.relative_to(root)} uses @AppStorage for a key without app-wide scope')
        favicon = path.relative_to(root).as_posix() == 'Packages/BrowserKit/Sources/BrowserEngine/SiteIconStore.swift'
        if favicon and ('URLSessionConfiguration.ephemeral' not in text or 'configuration.urlCache = nil' not in text or 'URLSession.shared' in text):
            failures.append('Site icons must use an ephemeral, uncached page-derived transport')
        # Oriv Passwords' opt-in leak check: k-anonymity range requests, no cookies or cache.
        leak_check = relative_path == 'Apps/Shared/PasswordLeakService.swift'
        if leak_check and ('URLSession(configuration: .ephemeral)' not in text or 'URLSession.shared' in text
                           or 'api.pwnedpasswords.com' not in text or 'prefix.count == 5' not in text):
            failures.append('The password leak check must send only 5-character prefixes over an ephemeral session')
        # Listed extensions: anonymous downloads of exact files, checked before they're unpacked.
        extension_store = relative_path == 'Packages/BrowserKit/Sources/BrowserEngine/ListedExtension.swift'
        if extension_store and ('URLSessionConfiguration.ephemeral' not in text or 'configuration.httpCookieStorage = nil' not in text
                                or 'configuration.urlCache = nil' not in text or 'URLSession.shared' in text
                                or not re.search(r'SHA256\.hash\(data: archive\).*== item\.sha256', text)
                                or re.search(r'download: URL\(string: "(?!https://github\.com/[^"]+/releases/download/(?!latest/))', text)):
            failures.append('Listed extensions must be pinned files, downloaded anonymously and checked before use')
        # The opt-in assistant sends each key or plan credential only to its provider.
        assistant = 'Packages/BrowserKit/Sources/BrowserEngine/Assistant/'
        assistant_transport = relative_path == assistant + 'AssistantTransport.swift'
        if assistant_transport and ('URLSessionConfiguration.ephemeral' not in text or 'config.urlCache = nil' not in text
                                    or 'config.httpCookieStorage = nil' not in text or 'config.urlCredentialStorage = nil' not in text
                                    or 'request.url?.scheme == "https"' not in text or 'URLSession.shared' in text
                                    or not re.search(r'newRequest request: URLRequest\) async -> URLRequest\? \{ nil \}', text)):
            failures.append('The assistant must use an ephemeral https session without cookies, a cache or redirects')
        addresses = {'https://api.anthropic.com/v1/messages', 'https://api.openai.com/v1/responses'}
        if relative_path == assistant + 'ChatGPTAPI.swift':
            addresses.update({'https://auth.openai.com', 'https://auth.openai.com/api/accounts/authorize',
                              'https://auth.openai.com/api/accounts/oauth/token', 'https://api.openai.com/v1',
                              'https://auth.openai.com/.well-known/openid-configuration',
                              'https://auth.openai.com/.well-known/jwks.json', 'https://api.openai.com/v1/models'})
        if relative_path == assistant + 'ChatGPTLoopback.swift':
            addresses.add('http://127.0.0.1:')
            if 'inet_addr("127.0.0.1")' not in text or 'INADDR_ANY' in text:
                failures.append('ChatGPT sign-in must bind only to IPv4 loopback')
        if relative_path.startswith(assistant) and set(re.findall(r'https?://[^"\s]*', text)) - addresses:
            failures.append(f'{relative_path} names an unexpected assistant address')
        # The Mac app may accept local connections, so keep every listener in its reviewed place: the
        # one-time ChatGPT sign-in reply, and the agent socket, which is a private file.
        if relative_path not in {assistant + 'ChatGPTLoopback.swift', 'Apps/macOS/Agents/AgentSocket.swift'} and re.search(
                r'\bNWListener\b|\bMC(?:Session|NearbyServiceAdvertiser)\b|\bNetService\(|\bCFSocketCreate|\bsockaddr_in6?\b|\blisten\(\w+, *\w+\)', text):
            failures.append(f'{relative_path} listens for network connections')
        if relative_path == 'Apps/macOS/Agents/AgentSocket.swift' and re.search(r'\bAF_INET6?\b|\bsockaddr_in6?\b|\bNWListener\b', text):
            failures.append('The agent socket must stay a private file on this Mac')
        plan_keychain = relative_path == assistant + 'ChatGPTKeychain.swift'
        if plan_keychain and not all(term in text for term in (
                'kSecUseDataProtectionKeychain as String: true', 'kSecAttrAccessibleWhenUnlockedThisDeviceOnly',
                'kSecAttrSynchronizable as String: false', 'kSecAttrAccessGroup as String: group',
                'SecTaskCopyValueForEntitlement(task, "com.apple.application-identifier"')):
            failures.append('ChatGPT sessions require the browser’s device-only protected Keychain group')
        assistant_keychain = relative_path == assistant + 'AssistantKeychain.swift'
        if assistant_keychain and ('kSecAttrAccessibleWhenUnlockedThisDeviceOnly' not in text or 'kSecAttrSynchronizable as String: false' not in text
                                   or 'kSecAttrAccessGroup' in text):
            failures.append('Assistant keys must stay on this device, unsynced and unshared')
        # Extensions run in one place, from that list only.
        if re.search(r'WKWebExtension\((?:resourceBaseURL|appExtensionBundle)', text) and relative_path != 'Packages/BrowserKit/Sources/BrowserEngine/BrowserExtensions.swift':
            failures.append(f'{path.relative_to(root)} loads an extension outside the listed ones')
        if (not favicon and not leak_check and not extension_store and not assistant_transport and re.search(r'URLSession\.(shared|configuration)|URLSession\(configuration:', text)) or re.search(r'EKEventStore\(', text) or (not vault_keychain and not assistant_keychain and not plan_keychain and re.search(r'SecItem(Add|CopyMatching|Update|Delete)\(', text)) or (not cloud_allowed and re.search(r'CKContainer\(', text)):
            failures.append(f'{path.relative_to(root)} adds an app-owned service client or credential access requiring review')
for relative in ('project.yml', 'Packages/BrowserKit/Package.swift'):
    text = (root / relative).read_text()
    for retired in ('ProductivityKit', 'AssistantKit', 'OrivShareExtension', 'CloudDevelopment', 'ORIV_CLOUD', 'ORIV_WORKSPACE'):
        if retired in text:
            failures.append(f'{relative} references retired target/configuration {retired}')
continuity_environments = {
    f'Apps/{platform}/{filename}': environment
    for platform in ('macOS', 'iOS')
    for filename, environment in (('Continuity.entitlements', 'Development'), ('ContinuityRelease.entitlements', 'Production'))
}
for path in (root / 'Apps').rglob('*.entitlements'):
    values = plistlib.loads(path.read_bytes())
    relative_entitlements = path.relative_to(root).as_posix()
    environment = continuity_environments.get(relative_entitlements)
    if relative_entitlements.startswith('Apps/AutoFill/'):
        # Oriv's AutoFill extension: the AutoFill capability and Oriv Passwords' own groups, nothing else.
        group = '$(TeamIdentifierPrefix)dev.oriv.passwords' if 'macOS' in path.name else 'group.com.santhoshbalaji.oriv.passwords'
        expected = {'com.apple.developer.authentication-services.autofill-credential-provider': True,
                    'com.apple.security.application-groups': [group],
                    'keychain-access-groups': ['$(AppIdentifierPrefix)dev.oriv.passwords']}
        if 'macOS' in path.name: expected['com.apple.security.app-sandbox'] = True
        if values != expected: failures.append(f'{relative_entitlements} declares more than AutoFill and the Oriv Passwords groups')
        continue
    if environment:
        required = {'com.apple.developer.icloud-container-identifiers', 'com.apple.developer.icloud-container-environment', 'com.apple.developer.icloud-services'}
        if not required.issubset(values):
            failures.append(f'{path.relative_to(root)} is missing a required continuity capability')
        if environment == 'Production' and 'com.apple.developer.icloud-container-development-container-identifiers' in values:
            failures.append(f'{path.relative_to(root)} mixes development-only identifiers into production')
    for key in values:
        # Only the Mac browser receives the one-time ChatGPT loopback callback.
        if (key == 'com.apple.security.network.server' and values[key] is True
                and values.get('com.apple.security.app-sandbox') is True
                and relative_entitlements in {'Apps/macOS/PersonalBrowser.entitlements',
                                              'Apps/macOS/Continuity.entitlements',
                                              'Apps/macOS/ContinuityRelease.entitlements'}):
            continue
        if environment and key in ('com.apple.developer.icloud-container-identifiers', 'com.apple.developer.icloud-container-development-container-identifiers', 'com.apple.developer.icloud-container-environment', 'com.apple.developer.icloud-services'):
            expected = environment if key.endswith('environment') else ['CloudKit'] if key.endswith('services') else ['iCloud.com.santhoshbalaji.oriv.browser.dev']
            if values[key] != expected: failures.append(f'{path.relative_to(root)} has an unexpected continuity capability')
            continue
        if environment and key == 'com.apple.developer.authentication-services.autofill-credential-provider' and values[key] is True:
            continue
        if environment and key in ('com.apple.security.application-groups', 'keychain-access-groups'):
            # Oriv Passwords' storage, shared only with Oriv's own AutoFill extension.
            group = '$(TeamIdentifierPrefix)dev.oriv.passwords' if '/macOS/' in path.as_posix() else 'group.com.santhoshbalaji.oriv.passwords'
            expected = [group] if key == 'com.apple.security.application-groups' else ['$(AppIdentifierPrefix)dev.oriv.passwords']
            if values[key] != expected: failures.append(f'{path.relative_to(root)} has an unexpected Oriv Passwords group')
            continue
        if 'temporary-exception' in key:
            # Only Sparkle's installer services, and only in the Developer ID public beta.
            sparkle = ['$(PRODUCT_BUNDLE_IDENTIFIER)-spks', '$(PRODUCT_BUNDLE_IDENTIFIER)-spki']
            if (path.relative_to(root).as_posix() != 'Apps/macOS/ContinuityRelease.entitlements'
                    or key != 'com.apple.security.temporary-exception.mach-lookup.global-name' or values[key] != sparkle):
                failures.append(f'{path.relative_to(root)} declares an unreviewed sandbox exception {key}')
            continue
        if 'icloud' in key or 'application-groups' in key or key in ('com.apple.security.network.server', 'com.apple.security.personal-information.calendars'):
            failures.append(f'{path.relative_to(root)} declares retired capability {key}')
for platform in ('macOS', 'iOS'):
    path = root / 'Apps' / platform / 'Resources/Info.plist'
    values = plistlib.loads(path.read_bytes())
    if any('Calendar' in key or 'Reminder' in key or 'Cloud' in key or 'Workspace' in key for key in values):
        failures.append(f'{path.relative_to(root)} declares retired service metadata')
    schemes = [scheme for item in values.get('CFBundleURLTypes', []) for scheme in item.get('CFBundleURLSchemes', [])]
    # Web links, plus setup links and Google Authenticator's export for verification codes.
    if set(schemes) != {'http', 'https', 'otpauth', 'otpauth-migration'}:
        failures.append(f'{path.relative_to(root)} has unexpected URL registrations: {schemes}')
if failures:
    raise SystemExit('\n'.join(failures))
print('Browser scope: two shared packages; optional browser-only CloudKit transports (continuity, Oriv Passwords); Oriv Passwords device key in the keychain, shared only through its own app and keychain groups; page-derived ephemeral site icons; an opt-in k-anonymity password leak check; Sparkle updates only in the Developer ID beta; only the Oriv Passwords AutoFill extension; page summaries only by the on-device Apple model, without tools; an opt-in assistant that uses that model or a Claude or OpenAI key or ChatGPT plan the person adds, with a Mac-only loopback callback; no other AI or EventKit clients or retired entitlements.')
