import AuthenticationServices
import SwiftUI

/// Oriv's AutoFill extension: the system calls it when the person picks an Oriv login above the
/// keyboard or in a login field's passwords menu, or chooses Oriv from that menu, in Safari and
/// other apps on iPhone and Mac.
final class CredentialProviderViewController: ASCredentialProviderViewController {
    private let model = AutoFillModel()

    /// The person chose Oriv from the key menu: show the list for these websites.
    override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        model.open(for: serviceIdentifiers)
        show(AutoFillListView(model: model, fill: complete, cancel: cancel))
    }

    /// The person chose Oriv from a verification code field's menu: the logins with codes.
    override func prepareOneTimeCodeCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        model.open(for: serviceIdentifiers, mode: .codes)
        show(AutoFillListView(model: model, fill: complete, cancel: cancel))
    }

    /// The person picked an Oriv suggestion. Oriv always asks for Face ID or Touch ID first, so
    /// the system has to show this extension's interface.
    override func provideCredentialWithoutUserInteraction(for credentialRequest: any ASCredentialRequest) {
        extensionContext.cancelRequest(withError: Self.error(.userInteractionRequired))
    }

    override func prepareInterfaceToProvideCredential(for credentialRequest: any ASCredentialRequest) {
        show(AutoFillProgressView())
        let identity = credentialRequest.credentialIdentity
        guard identity is ASPasswordCredentialIdentity || identity is ASOneTimeCodeCredentialIdentity else {
            extensionContext.cancelRequest(withError: Self.error(.credentialIdentityNotFound))
            return
        }
        Task {
            if let credential = await model.credential(for: identity) { complete(credential) }
            else { extensionContext.cancelRequest(withError: Self.error(.userCanceled)) }
        }
    }

    /// Shown once, right after the person turns Oriv on in Settings.
    override func prepareInterfaceForExtensionConfiguration() {
        show(AutoFillConfigurationView(isOnInOriv: model.isOnInOriv, presence: AutoFillModel.presence()) { [weak self] in self?.extensionContext.completeExtensionConfigurationRequest() })
    }

    private func complete(_ credential: AutoFillModel.Credential) {
        switch credential {
        case .password(let login): extensionContext.completeRequest(withSelectedCredential: login, completionHandler: nil)
        case .code(let code): extensionContext.completeOneTimeCodeRequest(using: code, completionHandler: nil)
        }
    }

    private func cancel() {
        extensionContext.cancelRequest(withError: Self.error(.userCanceled))
    }

    #if os(iOS)
    private func show(_ view: some View) {
        children.forEach { $0.willMove(toParent: nil); $0.view.removeFromSuperview(); $0.removeFromParent() }
        let host = UIHostingController(rootView: view)
        addChild(host)
        host.view.frame = self.view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        self.view.addSubview(host.view)
        host.didMove(toParent: self)
    }
    #else
    private func show(_ view: some View) {
        children.forEach { $0.view.removeFromSuperview(); $0.removeFromParent() }
        let host = NSHostingController(rootView: view)
        host.sizingOptions = [.preferredContentSize]
        addChild(host)
        host.view.frame = self.view.bounds
        host.view.autoresizingMask = [.width, .height]
        self.view.addSubview(host.view)
        preferredContentSize = host.view.fittingSize
    }
    #endif

    private static func error(_ code: ASExtensionError.Code) -> NSError {
        NSError(domain: ASExtensionErrorDomain, code: code.rawValue)
    }
}
