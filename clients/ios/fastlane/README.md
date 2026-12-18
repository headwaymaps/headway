fastlane documentation
----

# Installation

Make sure you have the latest version of the Xcode command line tools installed:

```sh
xcode-select --install
```

For _fastlane_ installation instructions, see [Installing _fastlane_](https://docs.fastlane.tools/#installing-fastlane)

# Available Actions

## iOS

### ios build

```sh
[bundle exec] fastlane ios build
```

Compile for the simulator, a faster check than a full archive

### ios archive

```sh
[bundle exec] fastlane ios archive
```

Archive the app, without touching versions or git

### ios cut_alpha

```sh
[bundle exec] fastlane ios cut_alpha
```

Bump build (or minor version with bump_version:true), archive, tag an alpha, and upload it

to TestFlight. With upload:false, stop before the upload

### ios tag_alpha

```sh
[bundle exec] fastlane ios tag_alpha
```

Tag current version as alpha (e.g. ios-v1.14.alpha2)

### ios tag_beta

```sh
[bundle exec] fastlane ios tag_beta
```

Tag current version as beta (e.g. ios-v1.14.beta2)

### ios app_store_screenshots

```sh
[bundle exec] fastlane ios app_store_screenshots
```

Capture the App Store screenshots into fastlane/screenshots

### ios upload_screenshots

```sh
[bundle exec] fastlane ios upload_screenshots
```

Replace this version's App Store screenshots with fastlane/screenshots

### ios upload_metadata

```sh
[bundle exec] fastlane ios upload_metadata
```

Upload this version's description, promotional text, and release notes from fastlane/metadata

### ios public_beta

```sh
[bundle exec] fastlane ios public_beta
```

Send this build to the Public Beta group. What to Test is fastlane/beta_changes.txt,

then this version's release notes from fastlane/metadata/en-US/release_notes.txt (just those when they match)

### ios upload

```sh
[bundle exec] fastlane ios upload
```

Upload most recent build to TestFlight

### ios feedback

```sh
[bundle exec] fastlane ios feedback
```

Download TestFlight feedback, its comments, screenshots and crash logs, into build/feedback

----

This README.md is auto-generated and will be re-generated every time [_fastlane_](https://fastlane.tools) is run.

More information about _fastlane_ can be found on [fastlane.tools](https://fastlane.tools).

The documentation of _fastlane_ can be found on [docs.fastlane.tools](https://docs.fastlane.tools).
