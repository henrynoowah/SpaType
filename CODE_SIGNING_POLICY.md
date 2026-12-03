# Code signing policy

Windows builds of SpaType (`SpaTypeWin.exe`) are code signed.

Free code signing provided by [SignPath.io](https://about.signpath.io/), certificate by [SignPath Foundation](https://signpath.org/).

## What gets signed

Only `SpaTypeWin.exe` built from this repository by GitHub Actions ([`.github/workflows/windows.yml`](.github/workflows/windows.yml)) for a `windows-v<version>` tag, and published as a GitHub release. Nothing built on a personal machine is signed. Third-party runtime files shipped next to it (the Swift runtime DLLs, and the Microsoft Visual C++ runtime, which keeps Microsoft's own signature) are not built or signed by this project.

## Team roles

- Committers and reviewers: [henrynoowah](https://github.com/henrynoowah)
- Approvers: [henrynoowah](https://github.com/henrynoowah)

Every signing request is approved by hand. All team members use multi-factor authentication on GitHub and SignPath.

## Privacy

This program will not transfer any information to other networked systems unless specifically requested by the user or the person installing or operating it. See the [privacy policy](https://henrynoowah.github.io/SpaType/privacy.html).
