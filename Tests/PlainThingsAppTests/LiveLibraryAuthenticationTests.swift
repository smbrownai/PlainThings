import XCTest
import AppKit
import CryptoKit
import LocalAuthentication
import PlainThingsCore
@testable import PlainThings

/// User-assisted native prompts, only synthetic files and library-specific temporary keys.
@MainActor final class LiveLibraryAuthenticationTests: XCTestCase {
    func testNativeAuthenticationProtectedOperationRecoveryAndCancellation() async throws {
        guard ProcessInfo.processInfo.environment["PLAINTHINGS_NATIVE_LIBRARY_AUTH"] == "user-approved" else {
            throw XCTSkip("Requires user participation: approve four native prompts, then cancel the fifth. Uses only a temporary synthetic library.")
        }
        _ = NSApplication.shared
        let keys = SystemLibraryKeys()
        guard keys.authenticationAvailable else { throw PlainError("Secure Enclave/native owner authentication is unavailable on this Mac.") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsNativeProtection-\(UUID())")
        let suite = "PlainThingsNativeProtection.\(UUID())", defaults = UserDefaults(suiteName:suite)!
        let model = AppModel(root:root,defaults:defaults,libraryKeys:keys)
        var keyRecords:[LibraryProtection]=[]
        let directory = ProcessInfo.processInfo.environment["PLAINTHINGS_VERIFICATION_OUTPUT"].map { URL(fileURLWithPath:$0) }
        var report:[String:Any] = ["scope":"temporary synthetic library", "production_library_changed":false,"inference_requests":0,"status":"in progress"]
        func saveReport() throws {
            if let directory { try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true);try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:directory.appendingPathComponent("native-library-auth.json"),options:.atomic) }
        }
        defer { keys.cancel();keyRecords.forEach{try? keys.remove($0)};Task{await model.store.closeProtectedLibrary()};try? FileManager.default.removeItem(at:root);defaults.removePersistentDomain(forName:suite) }
        func require(_ condition:Bool,_ message:String)throws{guard condition else{throw PlainError(message)}}
        do {
            await model.load();let id=try XCTUnwrap(model.selectedID);model.textChanged(id,text:"synthetic encrypted source")
            await model.prepareEncryption();let setup=try XCTUnwrap(model.encryptionSetup);let recovery=setup.recoveryText;keyRecords.append(setup.protection)
            await model.enableEncryption();try require(model.protection != nil,"Temporary library encryption did not complete.")
            print("Native protection prompt 1/5: approve protecting the encryption key.")
            await model.changeAuthentication(true)
            guard let protected=model.protection,protected.requiresAuthentication else{throw PlainError("Native policy change did not complete. \(model.securityStatus)")}
            keyRecords.append(protected);report["native_policy_change_and_enclave_roundtrip"]="passed";try saveReport()
            // A fresh, noninteractive context must not be able to unwrap the key.
            let noInteraction=LAContext();noInteraction.interactionNotAllowed=true;noInteraction.touchIDAuthenticationAllowableReuseDuration=0
            defer{noInteraction.invalidate()}
            let stored=try Keychain.read(account:protected.keychainAccount)
            guard let blob=Data(base64Encoded:stored),let publicBytes=protected.keyWrappingPublicKey else{throw PlainError("No protected test-key blob exists.")}
            var denied=false
            do{
                let privateKey=try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation:blob,authenticationContext:noInteraction)
                _=try privateKey.sharedSecretFromKeyAgreement(with:P256.KeyAgreement.PublicKey(x963Representation:publicBytes))
            }catch{denied=true}
            try require(denied,"Secure Enclave private-key access was not blocked without authenticated user presence.")
            report["unauthenticated_private_key_operation"]="blocked";try saveReport()
            await model.lockBuffers();try require(model.isLocked && model.buffers.isEmpty,"Manual lock did not clear the temporary buffers.")
            print("Native protection prompt 2/5: approve unlocking the temporary buffers.")
            await model.unlockLibrary();try require(!model.isLocked && model.current?.text=="synthetic encrypted source","Native manual unlock did not restore the temporary source.")
            report["native_manual_unlock"]="passed";try saveReport()
            _ = await model.flush();await model.store.closeProtectedLibrary()
            let relaunched=AppModel(root:root,defaults:defaults,libraryKeys:keys)
            print("Native protection prompt 3/5: approve authentication at launch.")
            await relaunched.load();try require(!relaunched.isLocked && relaunched.current?.text=="synthetic encrypted source","Authentication at launch did not restore the original test data.")
            report["native_launch_authentication"]="passed";try saveReport()
            await relaunched.lockBuffers();try keys.remove(protected)
            print("Native protection prompt 4/5: approve recovery into a new local key protector.")
            await relaunched.recoverLibrary(text:recovery,requireAuthentication:true)
            guard let replacement=relaunched.protection,replacement.requiresAuthentication,replacement.keyID != protected.keyID,!relaunched.isLocked else{throw PlainError("Native recovery did not create a replacement protector. \(relaunched.securityStatus)")}
            keyRecords.append(replacement)
            try require(relaunched.current?.text=="synthetic encrypted source","Recovery did not retain the synthetic source.")
            report["native_recovery_after_local_key_removed"]="passed";try saveReport()
            await relaunched.lockBuffers()
            print("Native protection prompt 5/5: CANCEL this unlock prompt.")
            await relaunched.unlockLibrary()
            try require(relaunched.isLocked && relaunched.buffers.isEmpty,"The final unlock must be cancelled to verify native cancellation stays locked.")
            report["native_cancel_stays_locked"]="passed";report["status"]="passed";try saveReport()
            await relaunched.store.closeProtectedLibrary()
        }catch{
            report["status"]="failed";report["failure"]=(error as? PlainError)?.localizedDescription ?? "Native cryptographic, authentication or Keychain operation failed; secrets omitted."
            try? saveReport();throw PlainError(report["failure"] as? String ?? "Native protection verification failed.")
        }
    }
    func testNativeOffPolicyStartupManualAndSystemResumeUseOnlyTemporaryKeychainKey() async throws {
        guard ProcessInfo.processInfo.environment["PLAINTHINGS_NATIVE_NOAUTH"] == "1" else {
            throw XCTSkip("Opt-in native Keychain test using only a temporary off-policy library; no owner-authentication prompts expected.")
        }
        _ = NSApplication.shared
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsNativeNoAuth-\(UUID())"), suite="PlainThingsNativeNoAuth.\(UUID())"
        let defaults=UserDefaults(suiteName:suite)!,keys=SystemLibraryKeys()
        let model=AppModel(root:root,defaults:defaults,libraryKeys:keys)
        var records:[LibraryProtection]=[]
        defer {keys.cancel();records.forEach{try? keys.remove($0)};try? FileManager.default.removeItem(at:root);defaults.removePersistentDomain(forName:suite)}
        await model.load();let id=try XCTUnwrap(model.selectedID);model.textChanged(id,text:"synthetic no-auth source")
        await model.prepareEncryption();let setup=try XCTUnwrap(model.encryptionSetup);records.append(setup.protection)
        await model.enableEncryption();XCTAssertEqual(model.protection?.requiresAuthentication,false)
        await model.configureVersions(enabled:true)
        XCTAssertEqual(model.protection?.version,2);XCTAssertTrue(model.versionState.settings.enabled)
        await model.lockBuffers();await model.unlockLibrary()
        XCTAssertFalse(model.isLocked);XCTAssertEqual(model.current?.text,"synthetic no-auth source")
        await model.lockBuffers();await model.store.closeProtectedLibrary()
        let reopened=AppModel(root:root,defaults:defaults,libraryKeys:keys);await reopened.load()
        XCTAssertFalse(reopened.isLocked);XCTAssertEqual(reopened.current?.text,"synthetic no-auth source")
        let savedVersions = try await reopened.store.versions(id)
        XCTAssertEqual(savedVersions.count,1)
        if let saved = savedVersions.first { let value = try await reopened.store.versionContent(saved);XCTAssertEqual(value.text,"synthetic no-auth source") }
        let workspace=NotificationCenter(),screen=NotificationCenter()
        let observer=LibraryLockObserver(workspace:workspace,distributed:screen,resume:{await reopened.resumeLibraryAfterSystemEvent()}) {await reopened.lockBuffers()}
        for (sleep,wake) in [(NSWorkspace.willSleepNotification,NSWorkspace.didWakeNotification),(NSWorkspace.screensDidSleepNotification,NSWorkspace.screensDidWakeNotification),(NSWorkspace.sessionDidResignActiveNotification,NSWorkspace.sessionDidBecomeActiveNotification)] {
            workspace.post(name:sleep,object:nil);await observer.waitForTransitions();XCTAssertTrue(reopened.isLocked)
            workspace.post(name:wake,object:nil);await observer.waitForTransitions();XCTAssertFalse(reopened.isLocked)
        }
        screen.post(name:.init("com.apple.screenIsLocked"),object:nil);await observer.waitForTransitions();XCTAssertTrue(reopened.isLocked)
        screen.post(name:.init("com.apple.screenIsUnlocked"),object:nil);await observer.waitForTransitions();XCTAssertFalse(reopened.isLocked)
        await reopened.removeAllVersions()
        await reopened.disableEncryption();XCTAssertNil(reopened.protection);XCTAssertEqual(reopened.current?.text,"synthetic no-auth source")
        await reopened.store.closeProtectedLibrary()
        for value in records {try keys.remove(value);XCTAssertEqual(try Keychain.read(account:value.keychainAccount),"")}
        if let output=ProcessInfo.processInfo.environment["PLAINTHINGS_VERIFICATION_OUTPUT"] {
            let report:[String:Any]=["status":"passed","scope":"synthetic temporary library and Keychain account; private notification centers","startup":"passed","manual_unlock":"passed","sleep_display_screen_session_resume":"passed","off_policy_decryption":"passed","temporary_key_cleanup":"passed","production_library_changed":false,"owner_authentication_expected":false,"history_header_v2_reopen":"passed","encrypted_history_read":"passed","archive_deletion":"passed","actual_sleep_or_user_switch_performed":false]
            try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:URL(fileURLWithPath:output).appendingPathComponent("native-no-auth.json"))
        }
    }

}
