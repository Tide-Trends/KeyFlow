import SwiftUI
import ContactsUI
import KeyFlowEngine

struct AutoFillSettingsView: View {
    @EnvironmentObject private var settingsStore: KeyFlowSettingsStore
    @EnvironmentObject private var autofill: AutoFillProfileStore
    @EnvironmentObject private var emails: HideMyEmailStore
    @State private var newPersonalEmail = ""
    @State private var newAliasLabel = ""
    @State private var newAliasAddress = ""
    @State private var showContactPicker = false
    private var s: Binding<KeyFlowSettings> { $settingsStore.settings }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SettingToggle(title: "Suggest My Info", systemImage: "person.text.rectangle", color: .green, isOn: s.contactAutoFillEnabled)
                    Button {
                        showContactPicker = true
                    } label: {
                        SettingLabel(title: "Fill From a Contact Card", systemImage: "person.crop.circle.badge.plus", color: .green)
                    }
                    TextField("First name", text: $autofill.profile.givenName).textContentType(.givenName)
                    TextField("Last name", text: $autofill.profile.familyName).textContentType(.familyName)
                    TextField("Phone", text: $autofill.profile.phone).keyboardType(.phonePad)
                    TextField("Company", text: $autofill.profile.organization)
                    TextField("Street", text: $autofill.profile.street1)
                    TextField("Apt, suite, etc.", text: $autofill.profile.street2)
                    TextField("City", text: $autofill.profile.city)
                    TextField("State", text: $autofill.profile.state)
                    TextField("ZIP", text: $autofill.profile.postalCode).keyboardType(.numbersAndPunctuation)
                    TextField("Country", text: $autofill.profile.country)
                } header: {
                    Text("My Info")
                } footer: {
                    Text("When an app marks a field as name, address, phone and so on, KeyFlow offers the matching value in the suggestion bar.")
                }

                Section {
                    ForEach(emails.personalEmails, id: \.self) { Text($0) }
                        .onDelete { offsets in offsets.map { emails.personalEmails[$0] }.forEach(emails.removePersonalEmail) }
                    HStack {
                        TextField("you@example.com", text: $newPersonalEmail)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Add") {
                            emails.addPersonalEmail(newPersonalEmail)
                            newPersonalEmail = ""
                        }
                        .disabled(!newPersonalEmail.contains("@"))
                    }
                } header: {
                    Text("My Emails")
                } footer: {
                    Text("Shown first whenever you're in an email field.")
                }

                Section {
                    SettingToggle(title: "Hide My Email on Email Fields", systemImage: "envelope.badge.shield.half.filled", color: .blue, isOn: s.hideMyEmailEnabled)
                    ForEach(emails.aliases) { alias in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(alias.address)
                            Text(alias.label).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .onDelete { offsets in offsets.map { emails.aliases[$0].id }.forEach(emails.deleteAlias) }
                    TextField("Label (e.g. Ultimate Guitar)", text: $newAliasLabel)
                    TextField("alias@icloud.com", text: $newAliasAddress)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Save Alias") {
                        emails.addAlias(label: newAliasLabel, address: newAliasAddress)
                        newAliasLabel = ""
                        newAliasAddress = ""
                    }
                    .disabled(!newAliasAddress.contains("@"))
                } header: {
                    Text("Hide My Email")
                } footer: {
                    Text("iOS doesn't let third-party keyboards create Hide My Email addresses. Create them in Settings > [your name] > iCloud > Hide My Email, then save them here for one-tap use.")
                }

                Section {
                    SettingToggle(title: "Verification Code Suggestions", systemImage: "key", color: .orange, isOn: s.smartOTPAutofillPillEnabled)
                    SettingToggle(title: "Clear Code After Use", systemImage: "xmark.circle", color: .orange, isOn: s.autoClearOTPAfterPaste)
                    SettingToggle(title: "Number Pad in Code Fields", systemImage: "number.square", color: .orange, isOn: s.numPadInNumberFields)
                    Picker("Switch to Apple AutoFill", selection: s.appleAutoFillSwitch) {
                        ForEach(AppleAutoFillSwitch.allCases) { Text($0.rawValue).tag($0) }
                    }
                } header: {
                    Text("Codes")
                } footer: {
                    Text("Copy a text or email containing a code and KeyFlow suggests it in the bar. iOS only lets Apple's keyboard read codes from Messages and Mail, so in a code field with no code to offer KeyFlow switches to it once (tap the globe to come back). In login fields the bar shows an AutoFill button for saved passwords.")
                }

                Section {
                    Label("Open Shortcuts > Automation > New", systemImage: "1.circle")
                    Label("Choose Message (or Email), \"Message Contains\": code. Pick Run Immediately", systemImage: "2.circle")
                    Label("Add Match Text with pattern \\b\\d{4,8}\\b on Shortcut Input", systemImage: "3.circle")
                    Label("Add Copy to Clipboard", systemImage: "4.circle")
                } header: {
                    Text("Codes from Texts and Emails, Automatically")
                } footer: {
                    Text("Every code you receive is copied in the background, and KeyFlow shows it as a one-tap pill the next time you type. Press and hold the pill to clear it.")
                }

                Section {
                    Label("Passwords", systemImage: "lock")
                } footer: {
                    Text("iOS always switches to Apple's keyboard in password fields, so iCloud Keychain AutoFill keeps working there automatically. In username and email login fields, tap AutoFill in KeyFlow's bar to bring up Apple's keyboard with your saved logins.")
                }
            }
            .navigationTitle("AutoFill")
            .sheet(isPresented: $showContactPicker) {
                ContactPicker { contact in importContact(contact) }
                    .ignoresSafeArea()
            }
        }
    }

    private func importContact(_ c: CNContact) {
        var p = autofill.profile
        p.givenName = c.givenName
        p.familyName = c.familyName
        p.organization = c.organizationName
        if let phone = c.phoneNumbers.first?.value.stringValue { p.phone = phone }
        if let addr = c.postalAddresses.first?.value {
            let lines = addr.street.components(separatedBy: "\n")
            p.street1 = lines.first ?? ""
            p.street2 = lines.dropFirst().joined(separator: ", ")
            p.city = addr.city
            p.state = addr.state
            p.postalCode = addr.postalCode
            p.country = addr.country
        }
        autofill.profile = p
        for email in c.emailAddresses { emails.addPersonalEmail(email.value as String) }
    }
}

/// Contact picker that needs no Contacts permission (the user picks one card explicitly).
private struct ContactPicker: UIViewControllerRepresentable {
    let onPick: (CNContact) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> CNContactPickerViewController {
        let picker = CNContactPickerViewController()
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: CNContactPickerViewController, context: Context) {}

    final class Coordinator: NSObject, CNContactPickerDelegate {
        let onPick: (CNContact) -> Void
        init(onPick: @escaping (CNContact) -> Void) { self.onPick = onPick }
        func contactPicker(_ picker: CNContactPickerViewController, didSelect contact: CNContact) { onPick(contact) }
    }
}
