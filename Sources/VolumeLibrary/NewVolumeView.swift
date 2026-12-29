import SwiftUI
import VolumeCore

struct NewVolumeView: View {
    @Bindable var model: AppModel
    let controller: AppController
    private enum Unit: Int, CaseIterable, Identifiable {
        case mebibytes = 1, gibibytes = 1024
        var id: Int { rawValue }
        var label: String { self == .mebibytes ? "MiB" : "GiB" }
    }

    @State private var size = "256"
    @State private var unit = Unit.mebibytes
    @State private var password = ""
    @State private var confirmation = ""
    @State private var message: String?
    @State private var creating = false

    private var sizeMiB: Int? {
        guard let value = Int(size.trimmingCharacters(in: .whitespaces)) else { return nil }
        let (total, overflow) = value.multipliedReportingOverflow(by: unit.rawValue)
        return overflow ? nil : total
    }
    private var mismatch: Bool { !confirmation.isEmpty && password != confirmation }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Create an encrypted container").font(.title3.bold())
                Text("Standard VeraCrypt volume · AES · FAT")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    Text("Capacity")
                    HStack {
                        TextField("256", text: $size).frame(width: 85).accessibilityLabel("Capacity")
                        Picker("Unit", selection: $unit) {
                            ForEach(Unit.allCases) { Text($0.label).tag($0) }
                        }.labelsHidden().fixedSize()
                    }
                }
                GridRow {
                    Text("Password")
                    SecureField("New password", text: $password)
                }
                GridRow {
                    Text("Confirm")
                    SecureField("Repeat password", text: $confirmation)
                }
            }.disabled(creating)
            Text("Keep this password somewhere safe. Nobody can recover the files without it.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let feedback {
                Label(feedback, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if creating {
                    ProgressView().controlSize(.small)
                    Text("Creating volume…").font(.callout)
                }
                Spacer()
                Button("Cancel", action: controller.closeCreation).keyboardShortcut(.cancelAction).disabled(creating)
                Button("Choose Location…", action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canCreate || creating || password.isEmpty || password != confirmation ||
                              (sizeMiB ?? 0) < 5 || password.utf8.count > 128)
            }
        }.padding(24).frame(width: 450).fixedSize(horizontal: false, vertical: true)
    }

    private var feedback: String? {
        if (sizeMiB ?? 0) < 5 { return "Enter a whole number, at least 5 MiB." }
        if password.utf8.count > 128 { return "The password exceeds VeraCrypt’s 128-byte limit." }
        if mismatch { return "The passwords don’t match." }
        return message
    }

    private func submit() {
        guard !creating, let sizeMiB, let url = controller.destinationForNewVolume() else { return }
        // The save panel offers to replace files, but creation never does. Keep the password for another try.
        guard !FileManager.default.fileExists(atPath: url.path) else {
            message = "“\(url.lastPathComponent)” already exists and won’t be replaced. Choose another name."
            return
        }
        let credential = password
        password = ""
        confirmation = ""
        creating = true
        message = nil
        Task {
            defer { creating = false }
            do {
                try await model.create(at: url, sizeMiB: sizeMiB, password: credential)
                controller.closeCreation()
                controller.showLibrary()
            } catch BackendError.invalidPassword {
                message = "Use a password without line breaks or NUL characters."
            } catch BackendError.invalidPath {
                message = "Choose a name and folder without line breaks."
            } catch BackendError.timedOut {
                message = "VeraCrypt took too long, so the volume wasn’t created. Try again or choose another location."
            } catch is BackendError {
                message = "Couldn’t communicate with VeraCrypt. Check its installation in Settings, then try again."
            } catch {
                message = error.localizedDescription
            }
        }
    }
}
