# Publishing this source repository

This repository contains source, public documentation, artwork, licensed fonts and synthetic tests. Build products, beta archives, personal Xcode state, export settings and signing credentials are excluded by `.gitignore`.

Before publishing a change:

```sh
git add .
python3 -B scripts/test_public_tree.py
python3 -B scripts/check-public-tree.py
git diff --cached --stat
```

The checker reads staged blobs, including the contents of synthetic DOCX fixtures. It rejects generated archives, signing files, personal home paths, symlinks and configured credential patterns without printing matched values. It also requires tracked working files to match the staged index. Pattern matching cannot recognize every possible secret format, so review new files and binaries before committing.

Keep real account details and signing inputs local. Use `iPad/Development.example.plist` as the starting point for an ignored device-export configuration. Do not add real test documents, saved libraries, recovery keys, access tokens or build logs.

Commit using your chosen Git identity, configure the intended GitHub remote, and push only after reviewing the staged source. Enable GitHub secret scanning and push protection where available. See [GitHub secret scanning](https://docs.github.com/en/code-security/concepts/secret-security/secret-scanning) and [removing sensitive data](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/removing-sensitive-data-from-a-repository).
