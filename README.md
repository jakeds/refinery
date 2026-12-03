# Refinery for Mac

Refinery is a macOS menu bar app for on-device dictation and selected-text rewriting. Writing can use Apple's on-device model without a key, or your own OpenAI or Claude API key stored in this Mac's Keychain.

## Use

- Press **Fn** with text selected to prepare a rewrite, then press Fn again to use your Writing settings. Editable selections are replaced when still available; other selections are copied to the clipboard. Without a selection, Fn starts recording immediately. In Settings → Shortcuts, choose whether to hold and release Fn or press it again to finish. Fn combinations keep their usual behaviour.
- Click the menu bar icon for Start Recording, Settings, and other options. While recording, click it to stop; use a secondary click to open the menu and change Length for that recording. During processing, clicks do nothing until the result is ready. Escape discards a recording.
- Select text and choose **Rewrite selected text**, or press Fn. Refinery rewrites that selection using the selected writing style and default length, or the destination app's settings, then replaces it when the selection is still available or copies the result.
- In Settings → Model, choose Apple Intelligence for on-device writing without a key, or choose OpenAI or Claude, add an API key, set a monthly spend limit, and choose a model. Apple Intelligence must be available on that Mac; longer drafts may work better with a cloud model. In Settings → Writing, choose and edit a built-in style or create multiple named styles. The default length applies alongside any style. Apps can have their own style, length, and extra instructions.
- In Settings → General, optionally mute Mac output while recording. Refinery restores the previous level when recording ends.

Grant Microphone and Accessibility in System Settings when Refinery asks for them. Accessibility also enables Refinery's active keyboard shortcut listener. If a previous copy of Refinery is listed but the app still shows Accessibility as unavailable, remove that old entry, add the copy you opened, then quit and reopen Refinery.

## iCloud

Turn on **Sync writing settings with iCloud** in Settings → General. Writing styles, the selected provider and model, vocabulary, default length, and app rules sync through the private CloudKit database of the signed-in Apple Account. Recent text, microphone choice, shortcuts, and other Mac controls stay on this Mac. Each person uses their own Apple Account and, if they choose a cloud provider, their own API key.

API key sharing is a separate opt-in switch, **Sync API keys with iCloud Keychain**. The existing Mac key is device-only. Turning on this switch copies it to a synchronizable item in the shared Refinery Keychain group while retaining the local copy. iCloud Keychain must be enabled for the Apple Account. Turning key sync off stops reading or writing the shared item; it does not delete that item from iCloud Keychain.

API keys are read from Keychain at runtime. They are not part of this source repository or the downloadable app.

## Install on another Mac

Use the latest **notarized** ZIP from [Refinery releases](https://github.com/jakeds/refinery/releases/latest), unzip it, and drag `Refinery.app` to Applications. Open it once and grant the permissions above. This build is for Apple silicon Macs running macOS 26 or newer, including macOS 27. Sending a raw development build or an unnotarized copy will trigger Gatekeeper or signing problems.

## Build from source

Use an Apple silicon Mac with macOS 26 or later and the matching Xcode toolchain. Run `script/build_and_run.sh --build-only` to create a local development app in `dist/`. If `REFINERY_PROVISIONING_PROFILE` points to a matching Apple Development CloudKit profile, the development app includes iCloud sync; otherwise it builds without that entitlement. `script/package_release.sh --xcode-account` builds, Developer ID signs, uploads through the Apple account already signed in to Xcode, exports the notarized app, and creates the shareable ZIP. Set `REFINERY_DEVELOPER_ID` to the Developer ID Application certificate name and `REFINERY_PROVISIONING_PROFILE` to the production CloudKit profile path. Alternatively, `script/package_release.sh` uses a `notarytool` Keychain profile named by `REFINERY_NOTARY_PROFILE`.

### Updates

The release app includes Sparkle and checks the public feed at `https://raw.githubusercontent.com/jakeds/refinery-updates/main/appcast.xml`. Its EdDSA signing key is held in this Mac's Keychain under the account `app.refinery.macos`; only the public key is bundled in Refinery. Automatic checks are on by default; users can turn them off in General settings or choose **Check for Updates…** from the menu bar menu. Downloads and installation still ask the user.

Screen context is off by default. When enabled in Settings → Recording, Refinery captures the display under the pointer whenever recording starts and recognizes visible text locally with Vision. It also collects app and window names on that display, plus the focused input's app, window, and label when Accessibility makes them available. These text details are passed to the selected writing model as reference context; with Apple Intelligence they remain on the Mac, while a cloud provider receives the text. The image is not saved or uploaded. OCR can still mix interface labels, chat messages, and unrelated windows, so the writing model is instructed to use context cautiously. This needs macOS Screen Recording permission, which is shown in Settings → Permissions.

Once a nonempty transcript is ready, Refinery puts the raw words on the clipboard before it contacts the writing provider. If rewriting fails, it recopies the raw transcript and requests a macOS notification. If final transcription fails but live text exists, it copies that partial text instead. No transcript can be recovered when the on-device transcriber produced no words.

For a new release, increment `REFINERY_RELEASE_VERSION` and `REFINERY_RELEASE_BUILD` when running `script/package_release.sh`, and update the development bundle's version if needed. Verify the signed, notarized ZIP, then run `script/generate_update_feed.sh VERSION`. Create a GitHub release tagged `vVERSION` in `jakeds/refinery-updates` and upload the matching `Refinery-VERSION-macOS.zip`. Finally replace the repository root `appcast.xml` with the complete `dist/updates/appcast.xml` file. Run `script/verify_update_feed.sh VERSION` against the public URL after publishing; GitHub may serve an older cached copy for a few minutes, so retry until it confirms the live feed is valid. Publish the ZIP before the feed so the update is always downloadable. Keep API keys, signing profiles, and the private Sparkle key out of both repositories.
