---
name: hyperkit-ship
description: Use when getting a Hyperkit app's iPhone, iPad or Mac builds to TestFlight with Xcode Cloud. Covers what only the account holder can do, the workflow setup, and the settings that make an uploaded build fail.
---

# Shipping to TestFlight with Xcode Cloud

Nothing here is Hyperkit-specific except that the project usually has two
platforms. Apple's Xcode Cloud documentation is the reference.

## The account holder's part

An agent cannot do these; ask the person who holds the developer account:

- Create the app record in App Store Connect (name, bundle identifier, one
  per platform or one universal record).
- Turn Xcode Cloud on for the app and grant it access to the repository.
- Add testers or groups in TestFlight.
- Anything that needs signing in, agreeing to terms, or paying.

## The project

- The scheme Xcode Cloud builds must be **shared** (checked into
  `xcshareddata`). An unshared scheme does not exist on the build machine.
- The project must be in the repository. With XcodeGen, commit the generated
  `.xcodeproj`, or generate it in `ci_scripts/ci_post_clone.sh`.
- Set `ITSAppUsesNonExemptEncryption` to `NO` in each target's Info.plist if
  the app only uses the system's https. Without it every build waits for an
  export-compliance answer.
- Set `CADisableMinimumFrameDurationOnPhone` to `true` in the iOS Info.plist.
  Without it iOS holds the app to 60 Hz on a ProMotion iPhone, where Apple's
  own apps scroll and present sheets at 120 Hz; the difference is felt.
- Carry `NSCameraUsageDescription` and `NSMicrophoneUsageDescription` in the
  iOS Info.plist if any page has a file input: WebKit's menu offers the
  camera, and without them iOS ends the app the moment it is chosen. A crash
  report with `__TCC_CRASHING_DUE_TO_PRIVACY_VIOLATION__` names the missing key.
- A sandboxed Mac target needs the outgoing network entitlement
  (`com.apple.security.network.client`), or every page fails to load.
- Build numbers: let them be Xcode Cloud's run number (`CI_BUILD_NUMBER`),
  set by a `ci_scripts/ci_post_clone.sh` or by the workflow, so every upload
  is unique and increasing. Pass the same number to `configuration.build`
  if the server uses `X-Shell-Minimum-Build`.

## The workflow

- One **Archive** action per platform (iOS, macOS), each with distribution
  set to App Store Connect / TestFlight. The default Build action uploads
  nothing; a green run with only a Build action ships no build.
- Start condition: changes to the release branch, or tags, as the team
  prefers.
- Keep tests in their own action so a test failure is visible on its own.

## Check

1. Run the workflow once by hand. Both archives succeed and both say they
   were distributed.
2. In App Store Connect the builds appear under TestFlight, processing then
   ready. If one waits on "Missing Compliance", the encryption key is missing.
3. Install from TestFlight on a device and walk `hyperkit-verify` there,
   including what a simulator could not show.

## Not for an agent

Do not put signing certificates, keys, account emails or team identifiers in
the repository or in a skill. Xcode Cloud manages signing for the account.
