import SwiftUI

/// Telegram sign-in, v2 prototype: one big step per screen — phone number, the code in boxes, then the 2FA password
/// or email if Telegram asks — with the action at the bottom. API keys first when the build has none.
struct LoginView: View {
    var onReady: (() -> Void)? = nil

    @EnvironmentObject private var telegram: TelegramService
    @State private var apiId = ""
    @State private var apiHash = ""
    @State private var phone = LoginView.dialCode
    @State private var code = ""
    @State private var password = ""
    @State private var email = ""
    @State private var localError: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch telegram.step {
            case .needsKeys: keysStep
            case .connecting: connectingStep
            case .phone: phoneStep
            case .code(let info): codeStep(info)
            case .password(let hint): passwordStep(hint)
            case .email: emailStep
            case .emailCode(let pattern): emailCodeStep(pattern)
            case .unsupported(let text): messageStep(text)
            case .storageBlocked: blockedStep
            case .ready: readyStep
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 30)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.bg.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .disabled(telegram.busy)
        .animation(.default, value: telegram.step)
        .onChange(of: telegram.step) { _ in
            code = ""
            localError = nil
        }
    }

    /// "+7" for a Russian phone, "+380" for a Ukrainian one…: the start of the number, from the phone's region.
    private static var dialCode: String {
        let codes = ["RU": "7", "KZ": "7", "UA": "380", "BY": "375", "US": "1", "CA": "1", "GB": "44", "DE": "49", "IQ": "964",
                     "TR": "90", "GE": "995", "AM": "374", "AZ": "994", "UZ": "998", "KG": "996", "IL": "972", "PL": "48", "RS": "381"]
        return "+" + (codes[Locale.current.region?.identifier ?? ""] ?? "")
    }

    // MARK: Pieces

    private func title(_ text: LocalizedStringKey, _ detail: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text).font(.system(size: 30, weight: .bold)).foregroundColor(.fg)
            if let detail { Text(detail).font(.system(size: 16)).foregroundColor(.fg2).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private func field<Field: View>(@ViewBuilder _ content: () -> Field) -> some View {
        content()
            .font(.system(size: 17))
            .foregroundColor(.fg)
            .padding(.horizontal, 16)
            .frame(height: 48)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.bg2))
    }

    private func mainButton(_ text: LocalizedStringKey, enabled: Bool = true, action: @escaping () async -> Void) -> some View {
        Button {
            localError = nil
            Task { await action() }
        } label: {
            ZStack {
                if telegram.busy { ProgressView().tint(.accentInk) } else { Text(text) }
            }
            .font(.system(size: 17, weight: .semibold))
            .foregroundColor(enabled ? .accentInk : .fg3)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(enabled ? Color.accent : Color.fill))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private func secondary(_ text: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(text, action: action)
            .font(.system(size: 14))
            .foregroundColor(.fg2)
            .frame(maxWidth: .infinity)
            .padding(.top, 14)
    }

    @ViewBuilder
    private var errorLine: some View {
        if let error = localError ?? telegram.lastError {
            Text(error).font(.system(size: 14)).foregroundColor(.red).padding(.top, 12)
        }
    }

    // MARK: Steps

    private var phoneStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image("Logo")
                .resizable()
                .frame(width: 76, height: 76)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .shadow(color: Color.accent.opacity(0.25), radius: 12, y: 8)
                .padding(.top, 20)
            Text("OpenTGPlayer").font(.system(size: 32, weight: .bold)).foregroundColor(.fg).padding(.top, 22)
            Text("Your music is kept in your own Telegram. Sign in with your number — no subscriptions, no one else's servers.")
                .font(.system(size: 16)).foregroundColor(.fg2).padding(.top, 8).fixedSize(horizontal: false, vertical: true)
            field {
                TextField("+7 900 000-00-00", text: $phone)
                    .keyboardType(.phonePad)
                    .textContentType(.telephoneNumber)
                    .focused($focused)
            }
            .padding(.top, 34)
            Text("The code comes in the Telegram app.").font(.system(size: 13)).foregroundColor(.fg2).padding(.top, 8).padding(.leading, 16)
            errorLine
            Spacer()
            mainButton("Next", enabled: phone.filter(\.isNumber).count >= 10) { await telegram.submitPhone(phone) }
            if !telegram.keysBuiltIn { secondary("Use Different API Keys") { telegram.changeKeys() } }
        }
        .onAppear { focused = true }
    }

    private func codeStep(_ info: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            backButton("Number")
            title("Code from Telegram", info).padding(.top, 18)
            ZStack {
                HStack(spacing: 10) {
                    ForEach(0..<5, id: \.self) { index in
                        let digits = Array(code)
                        Text(index < digits.count ? String(digits[index]) : "")
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundColor(.fg)
                            .frame(maxWidth: .infinity)
                            .frame(height: 62)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.bg2))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Color.accent, lineWidth: index == min(code.count, 4) && focused ? 2 : 0))
                    }
                }
                TextField("", text: $code)
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
                    .focused($focused)
                    .foregroundColor(.clear)
                    .tint(.clear)
                    .onChange(of: code) { value in
                        let digits = String(value.filter(\.isNumber).prefix(6))
                        if digits != value { code = digits }
                        if digits.count == 5 { Task { await telegram.submitCode(digits) } }
                    }
            }
            .padding(.top, 34)
            errorLine
            Button("Send the Code Again") { Task { await telegram.resendCode() } }
                .font(.system(size: 14)).foregroundColor(.accent).padding(.top, 16)
            Spacer()
        }
        .onAppear { focused = true }
    }

    private func passwordStep(_ hint: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            backButton("Number")
            title("Cloud Password", hint.isEmpty ? String(localized: "Your account has two-step verification.") : String(localized: "Hint: \(hint)"))
                .padding(.top, 18)
            field { SecureField("Password", text: $password).textContentType(.password).focused($focused) }.padding(.top, 34)
            errorLine
            Spacer()
            mainButton("Sign In", enabled: !password.isEmpty) { await telegram.submitPassword(password) }
        }
        .onAppear { focused = true }
    }

    private var emailStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            backButton("Number")
            title("Login Email", String(localized: "Telegram asks for an email address to send login codes to.")).padding(.top, 18)
            field {
                TextField("Email", text: $email).keyboardType(.emailAddress).textInputAutocapitalization(.never).focused($focused)
            }
            .padding(.top, 34)
            errorLine
            Spacer()
            mainButton("Next", enabled: email.contains("@")) { await telegram.submitEmail(email) }
        }
    }

    private func emailCodeStep(_ pattern: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            backButton("Number")
            title("Email Code", pattern.isEmpty ? String(localized: "Enter the code sent to your email.")
                                                : String(localized: "Enter the code sent to \(pattern).")).padding(.top, 18)
            field { TextField("Code", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode).focused($focused) }.padding(.top, 34)
            errorLine
            Spacer()
            mainButton("Sign In", enabled: !code.isEmpty) { await telegram.submitEmailCode(code) }
        }
    }

    private var keysStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            title("Telegram API", String(localized: "Get your own API ID and hash for free at my.telegram.org → API Development Tools. They identify this app, not your account; you'll still sign in with your phone number next. They're stored on this phone only."))
            field { TextField("API ID", text: $apiId).keyboardType(.numberPad) }.padding(.top, 28)
            field {
                TextField("API Hash", text: $apiHash).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .font(.system(.body, design: .monospaced))
            }
            .padding(.top, 10)
            errorLine
            Spacer()
            mainButton("Continue", enabled: !apiId.isEmpty && !apiHash.isEmpty) {
                guard let id = Int(apiId.trimmingCharacters(in: .whitespaces)), id > 0 else {
                    localError = String(localized: "Enter a valid API ID (numbers only).")
                    return
                }
                telegram.saveKeys(apiId: id, apiHash: apiHash.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }

    private var connectingStep: some View {
        VStack(spacing: 14) {
            Spacer()
            ProgressView()
            Text(telegram.connection.isEmpty ? String(localized: "Connecting to Telegram…") : telegram.connection)
                .foregroundColor(.fg2)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var blockedStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            title("Telegram didn't open", String(localized: "Its storage on this phone couldn't be opened."))
            errorLine
            Spacer()
            mainButton("Retry") { telegram.startIfPossible() }
            if !telegram.keysBuiltIn { secondary("Use Different API Keys") { telegram.changeKeys() } }
        }
    }

    private func messageStep(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(text).font(.system(size: 16)).foregroundColor(.fg)
            Spacer()
            mainButton("Start Over") { telegram.logOut() }
        }
    }

    private var readyStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                AccountBadge(size: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Signed in").font(.system(size: 22, weight: .bold)).foregroundColor(.fg)
                    if !telegram.accountName.isEmpty { Text(telegram.accountName).foregroundColor(.fg2) }
                }
            }
            Spacer()
            if let onReady { mainButton("Continue") { onReady() } }
        }
    }

    private func backButton(_ text: LocalizedStringKey) -> some View {
        Button { telegram.logOut() } label: {
            HStack(spacing: 2) {
                Image(systemName: "chevron.left").font(.system(size: 19, weight: .semibold))
                Text(text).font(.system(size: 17))
            }
            .foregroundColor(.accent)
            .frame(height: 44)
        }
        .buttonStyle(.plain)
        .padding(.leading, -8)
    }
}

/// First launch: sign in (the phone screen is the welcome), then pick the group the music lives in.
struct WelcomeFlow: View {
    var onDone: () -> Void

    @EnvironmentObject private var telegram: TelegramService

    var body: some View {
        NavigationStack {
            Group {
                if telegram.isReady {
                    StoragePickerView(onDone: onDone)
                } else {
                    LoginView()
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Not Now", action: onDone).foregroundColor(.fg2)
                            }
                        }
                }
            }
        }
        .onAppear { telegram.startIfPossible() }
    }
}
