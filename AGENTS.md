# Local Hench development

- Preserve the user's macOS permissions: build and install using `bash Scripts/build.sh --install`.
- Never use ad-hoc (`codesign --sign -`) signing for the app the user runs. Do not delete or overwrite `.aero-signing-identity` (copied once from `.thirdhand-signing-identity`, which stays), change bundle ID (`com.getaero.app`, kept when the app was renamed from Aero to Hench; it was `com.aero.app` until another developer's claim on that ID moved it), or silently switch signing identity.
- The canonical runnable app is the repository-root `Hench.app`. Do not launch the `.build` app or old Desktop copies.
- The build script checks signing-identity continuity and preserves the prior app before installation. Do not bypass failed signing checks or modify TCC databases.
- After an update, verify launch and report actual permission status. Do not claim live app control was tested based only on unit tests.
