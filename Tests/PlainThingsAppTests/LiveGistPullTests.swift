import XCTest
import CryptoKit
import PlainThingsCore
@testable import PlainThings

private struct PullLiveTransport: HTTPTransport {
    let session: URLSession
    func data(for request: URLRequest) async throws -> (Data,HTTPURLResponse) {
        var request=request
        request.cachePolicy = .reloadIgnoringLocalCacheData;request.setValue("no-cache",forHTTPHeaderField:"Cache-Control")
        let(data,response)=try await session.data(for:request)
        guard let http=response as? HTTPURLResponse else{throw PlainError("Invalid live response")};return(data,http)
    }
}
@MainActor final class LiveGistPullTests:XCTestCase {
    func testAuthorizedSyntheticPullConflictSafetyVersionAndCleanup()async throws {
        guard ProcessInfo.processInfo.environment["PLAINTHINGS_LIVE_GIST_PULL"] == "user-approved" else {throw XCTSkip("Requires authorization for temporary synthetic Gist create/change/pull/conflict/delete.")}
        let token=try Keychain.read(.githubGist)
        guard !token.isEmpty else{throw XCTSkip("A saved GitHub Gist token is required.")}
        let session=URLSession(configuration:.ephemeral);defer{session.invalidateAndCancel()}
        let client=GitHubClient(token:token,transport:PullLiveTransport(session:session))
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsLivePull-\(UUID())"),suite="PlainThingsLivePull.\(UUID())"
        let defaults=try XCTUnwrap(UserDefaults(suiteName:suite)),keys=GistPullTestKeys()
        let chat=ChatGPTSession(defaults:defaults,read:{""},write:{_ in},acquireLock:{NSObject()})
        let model=AppModel(root:root,defaults:defaults,chatGPT:chat,libraryKeys:keys,gistReader:{try await client.readGist(id:$0.gistID,filename:$0.path,fresh:true)})
        let output=ProcessInfo.processInfo.environment["PLAINTHINGS_VERIFICATION_OUTPUT"].map{URL(fileURLWithPath:$0)}
        let suffix=UUID().uuidString,base="Synthetic base \(UUID())",changed="Synthetic remote update \(UUID())",local="Synthetic local edits \(UUID())",third="Synthetic conflicting remote \(UUID())"
        var created:String?
        func delete(_ id:String)async throws {
            var request=URLRequest(url:URL(string:"https://api.github.com/gists/\(id)")!);request.httpMethod="DELETE";request.timeoutInterval=30
            request.setValue("Bearer \(token)",forHTTPHeaderField:"Authorization");request.setValue("application/vnd.github+json",forHTTPHeaderField:"Accept");request.setValue("2026-03-10",forHTTPHeaderField:"X-GitHub-Api-Version")
            let(_,response)=try await session.data(for:request)
            guard let response=response as? HTTPURLResponse,[204,404].contains(response.statusCode) else{throw PlainError("Temporary Gist cleanup needs retry: \(id)")}
        }
        do {
            let first=try await client.createGist(text:base,filename:"plain-things-pull-test.txt",description:"Plain Things 1.9.6 temporary pull verification \(suffix)",isPublic:false)
            created=first.gistID
            if let output{try JSONSerialization.data(withJSONObject:["gist_id":first.gistID,"phase":"created","synthetic":true]).write(to:output.appendingPathComponent("live-pull-progress.json"))}
            await model.load();let id=try XCTUnwrap(model.selectedID)
            model.textChanged(id,text:base);model.mutate(id){$0.remote=first;$0.title="Synthetic linked buffer"}
            await model.prepareEncryption();XCTAssertNotNil(model.encryptionSetup);await model.enableEncryption();await model.configureVersions(enabled:true)
            let second=try await client.updateGist(text:changed,binding:first)
            await model.prepareGistPull(id:first.gistID,path:first.path)
            let review=try XCTUnwrap(model.gistPullReview,model.gistPullStatus);XCTAssertEqual(review.disposition,.ready)
            await model.applyGistPull(review)
            guard model.current?.text==changed,model.current?.remote?.version==second.version else{throw PlainError("Live linked-buffer pull failed: \(model.gistPullStatus)")}
            let versions=try await model.store.versions(id),safety=try XCTUnwrap(versions.first{$0.label=="Before Gist Pull"})
            let old=try await model.store.versionContent(safety);guard old.text==base else{throw PlainError("Live safety version did not retain source text")}
            model.textChanged(id,text:local)
            _ = try await client.updateGist(text:third,binding:second)
            await model.prepareGistPull(id:first.gistID,path:first.path)
            let conflict=try XCTUnwrap(model.gistPullReview);guard conflict.disposition == .conflict else{throw PlainError("Live local-edit conflict was not detected")}
            await model.applyGistPull(conflict)
            guard model.current?.text==local,model.current?.remote?.version==second.version else{throw PlainError("Local edits/baseline changed during blocked pull")}
            let remote=try await client.readGist(id:first.gistID,filename:first.path,fresh:true);guard remote.text==third else{throw PlainError("Pull unexpectedly changed remote content")}
            model.importReviewedGist(conflict)
            guard model.current?.text==third,model.buffers.first(where:{$0.id==id})?.text==local else{throw PlainError("Conflict import did not preserve original")}
            try await delete(first.gistID)
            var gone=false
            for _ in 0..<6 {
                do{_ = try await client.gist(first.gistID,fresh:true)}catch let error as HTTPFailure{if error.status==404{gone=true;break};throw error}
                try await Task.sleep(for:.seconds(1))
            }
            guard gone else{throw PlainError("Deleted temporary Gist is still readable")}
            created=nil
            if let output {
                let report:[String:Any]=["status":"passed","version":"1.9.6","safe_pull":"passed","named_safety_version":"passed","baseline_update":"passed","local_conflict_blocked":"passed","conflict_import_preserves_local":"passed","remote_unchanged_by_pull":"passed","delete_and_404":"passed","gist_id":first.gistID,"production_buffer_uploaded":false,"credential_recorded":false]
                try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:output.appendingPathComponent("live-gist-pull.json"))
                try JSONSerialization.data(withJSONObject:["phase":"deleted-and-404-verified","synthetic":true]).write(to:output.appendingPathComponent("live-pull-progress.json"))
            }
        } catch {
            if let created{try await delete(created)}
            await model.lockBuffers();await model.store.closeProtectedLibrary();try? FileManager.default.removeItem(at:root);defaults.removePersistentDomain(forName:suite)
            throw error
        }
        await model.lockBuffers();await model.store.closeProtectedLibrary();try? FileManager.default.removeItem(at:root);defaults.removePersistentDomain(forName:suite)
    }
}
