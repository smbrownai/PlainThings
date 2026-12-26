# Keeping public source safe

This repository contains source, public documentation, artwork, licensed fonts and synthetic tests. Build outputs, beta archives, personal Xcode state and real signing inputs are excluded.

## Local checks

Enable the included hooks once in your clone:

```sh
git config core.hooksPath .githooks
```

Before a commit:

```sh
git add -- <reviewed-file-paths>
python3 -B scripts/test_public_tree.py
python3 -B scripts/check-public-tree.py
git diff --cached --stat
```

The pre-commit hook checks staged blobs. The pre-push hook checks every outgoing commit, so removing a sensitive value in a later commit does not hide it from the check. Neither checker prints matched credential values. The GitHub `Public source safety` workflow checks committed source and newly published history, and tests the safeguards with a read-only token and a pinned checkout action. These hooks require Python 3 and Git; enable them explicitly in each clone.

Checks cover generated archives and signing inputs, personal home paths, common credential formats, literal signing groups/settings, PNG metadata and the contents/metadata of synthetic DOCX fixtures. Pattern matching cannot recognize every secret format. Review new files and binaries, keep GitHub push protection enabled, and never bypass a rejection merely to complete a push.

## Private development workspace

The application's private workspace uses a separate local updater with an exact file allowlist, reviewed public templates and sealed candidate receipts. That updater prepares changes in an isolated directory, refuses new unreviewed files and signing-sensitive changes, and makes no network calls until an explicit publish command. Private workspace instructions and policy are deliberately kept outside this public repository.

Changing application inputs requires fresh Mac and iPad validation before that updater permits publication. Updates also stop when source files, policy, candidate content, the local publication branch or GitHub's branch change after preparation. There are no automatic force pushes or automatic conflict resolutions.

## Personal configuration

Use `iPad/Development.example.plist` as the starting point for an ignored local `Development.plist`. Keep real accounts, certificate exports, provisioning profiles, saved libraries, recovery keys, provider tokens, real test documents and build logs outside commits.

Enable GitHub secret scanning and push protection where available. See [GitHub secret scanning](https://docs.github.com/en/code-security/concepts/secret-security/secret-scanning) and [removing sensitive data](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/removing-sensitive-data-from-a-repository). If a secret has already reached GitHub, treat it as exposed; do not assume a later deletion removes it from history.
