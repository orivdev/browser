import AuthenticationServices
import SwiftUI

/// Oriv's AutoFill extension: the system calls it when the person picks an Oriv login above the
/// keyboard, or chooses Oriv from the key menu, in Safari and other apps.
final class CredentialProviderViewController: ASCredentialProviderViewController {
    private let model = AutoFillModel()

    /// The person tapped the key menu and chose Oriv: show the list for these websites.
    override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        model.open(for: serviceIdentifiers)
        show(AutoFillListView(model: model, fill: complete, cancel: cancel))
    }

    /// The person picked an Oriv suggestion above the keyboard. Oriv always asks for Face ID
    /// first, so the system has to show this extension's interface.
    override func provideCredentialWithoutUserInteraction(for credentialRequest: any ASCredentialRequest) {
        extensionContext.cancelRequest(withError: Self.error(.userInteractionRequired))
    }

    override func prepareInterfaceToProvideCredential(for credentialRequest: any ASCredentialRequest) {
        show(AutoFillProgressView())
        guard let identity = credentialRequest.credentialIdentity as? ASPasswordCredentialIdentity else {
            extensionContext.cancelRequest(withError: Self.error(.credentialIdentityNotFound))
            return
        }
        Task {
            if let login = await model.credential(for: identity) { complete(login) }
            else { extensionContext.cancelRequest(withError: Self.error(.userCanceled)) }
        }
    }

    /// Shown once, right after the person turns Oriv on in Settings.
    override func prepareInterfaceForExtensionConfiguration() {
        show(AutoFillConfigurationView(isOnInOriv: model.isOnInOriv, presence: AutoFillModel.presence()) { [weak self] in self?.extensionContext.completeExtensionConfigurationRequest() })
    }

    private func complete(_ login: ASPasswordCredential) {
        extensionContext.completeRequest(withSelectedCredential: login, completionHandler: nil)
    }

    private func cancel() {
        extensionContext.cancelRequest(withError: Self.error(.userCanceled))
    }

    private func show(_ view: some View) {
        children.forEach { $0.willMove(toParent: nil); $0.view.removeFromSuperview(); $0.removeFromParent() }
        let host = UIHostingController(rootView: view)
        addChild(host)
        host.view.frame = self.view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        self.view.addSubview(host.view)
        host.didMove(toParent: self)
    }

    private static func error(_ code: ASExtensionError.Code) -> NSError {
        NSError(domain: ASExtensionErrorDomain, code: code.rawValue)
    }
}
