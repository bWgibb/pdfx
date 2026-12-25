# pdfx

A PDF reader and markup editor for macOS in Swift, AppKit and PDFKit. `README.md` covers the features, build and tests.

If `Local/AGENTS.md` exists, read it before you build or install. It describes this machine's setup.

```bash
scripts/build.sh unit       # unit tests, no window
scripts/build.sh test       # app tests; opens a window
scripts/verify_v1.sh        # the full check before a release
scripts/build.sh install    # install to ~/Applications
```

## Rules

- Personal settings, server addresses, account names and signing details go in `Local/`, which Git ignores. Never commit them here.
- Test fixtures are made up. Never commit someone's real PDFs or signing files.
- Raise the version and build number in `scripts/Info.plist` for each released change. `project.yml` holds the sandboxed Xcode build's version.
- Change `project.yml` and regenerate `pdfx.xcodeproj` with XcodeGen when you add or remove source files.
- Keep `README.md` and `Store/Resources/Help.html` in step with what the app does.
