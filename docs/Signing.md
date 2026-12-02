# Installing Build 01

A simulator build runs directly in Xcode. The Actions device artifact contains an unsigned arm64 app in Payload/Workbench.app. Download and unzip the GitHub artifact to obtain kipd0-unsigned.ipa.

For a personal device, open ios/Workbench.xcodeproj in Xcode, select the Workbench target, choose your development team under Signing & Capabilities, and assign an available bundle identifier. Enable automatic signing, select the paired device, enable Developer Mode if prompted, then Run. Xcode installs a build signed for that device. Development provisioning is time-limited.

To sideload the CI IPA, use a trusted iOS signing tool with your own Apple development certificate and a provisioning profile matching the bundle identifier, entitlements and device UDID. Install the re-signed IPA through a supported device installation tool. An unsigned IPA alone cannot be installed on a stock device. For TestFlight, use an Apple Developer Program team, an App Store Connect app record and a distribution-signed archive uploaded via Organizer. Keep certificates and profiles outside the repository.
