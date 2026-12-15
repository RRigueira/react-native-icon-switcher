# iOS icon switching

This library switches the home-screen icon at runtime with `UIApplication.setAlternateIconName`. Only icons compiled into the binary can be selected. `default` is the primary icon (`alternateIconName == nil`); every other configured name is the asset-catalog set `AppIcon-<name>`.

## How switching works

1. **Support and names** — `set` rejects with `unsupported` when `supportsAlternateIcons` is false, and with `unknown_icon` when the name is not in the `IconSwitcherIcons` plist array.

2. **Queue and active state** — Changes run one at a time, in call order, on the main queue. A change starts only while the app is `active`. UIKit cancels `setAlternateIconName:` (`[NSCocoaErrorDomain:3072]`) in any other state, and the app is `inactive` when the completion of the previous change runs (the system alert is still going away). A `set` made while the app is in the background is rejected immediately with `os_rejected` and a message starting `[com.iconswitcher.IconSwitcher:not_active]`; the queue then continues. A `set` made while the app is `inactive` (cold start, the system alert going away, or Control Center) waits for `UIApplicationDidBecomeActiveNotification` for up to 15 seconds. If the app is still not active then, that change is rejected with the same `[com.iconswitcher.IconSwitcher:not_active]` message and the queue continues. A pending JS call does not block other work.

3. **Already current** — When the change starts, if the requested name is already the one this module is tracking, it resolves `{ status: 'applied' }` without calling UIKit. This is checked at that point, not when `set` was called, so earlier queued changes count.

4. **Apply** — Otherwise it calls `setAlternateIconName:completionHandler:`. Apple shows a system alert. `IconSwitcher.set()` settles when UIKit calls the completion, which is after the user dismisses the alert. There is no supported way to hide the alert.

5. **Success is trusted** — On a nil error the module stores the alternate name it just requested and resolves `{ status: 'applied' }`. It does not read `alternateIconName` again. That getter does synchronous LaunchServices I/O on the main thread and can block long enough for the OS watchdog to kill the app.

6. **Failure leaves the icon** — On a non-nil error the module does not change its remembered name (the icon did not change) and rejects with `os_rejected`. `applyPending()` does nothing on iOS and resolves `{ status: 'none' }`.

## Current icon

`alternateIconName` is read once per process, lazily, on the main thread, the first time this module needs the current icon. After that, `getCurrent()` and the already-current check use the in-memory value. A successful `set` updates that memory to the name just applied; a failed `set` leaves it.

Changes made by something other than this module in the same process are not seen. A new process reads the system value again.

## `os_rejected` message format

The JS `IconSwitcherError` for an iOS refusal has `code === 'os_rejected'`. Its `message` is always:

```text
[<domain>:<code>] <localizedDescription>
```

`<domain>` and `<code>` are the underlying `NSError`'s domain and code when UIKit refused the change. The text after that prefix is the system localized description, which changes with the device language. The `[domain:code]` prefix does not. Match the prefix, not the sentence. Prefixes this module generates itself are listed below; the sentence after those is fixed.

Since the module does not call UIKit unless the app is active, a background change and an inactive wait that hits 15 seconds are rejected here with `[com.iconswitcher.IconSwitcher:not_active]` instead of by a system cancel. iOS can still cancel a change that did start. Those refusals are harmless (the icon stays as it was). Retry `not_active` once the app is active. Match these prefixes:

| Prefix                                       | Meaning                                                                            |
| -------------------------------------------- | ---------------------------------------------------------------------------------- |
| `[NSCocoaErrorDomain:3072]`                  | `NSUserCancelledError` — "The operation was cancelled."                            |
| `[NSPOSIXErrorDomain:89]`                    | POSIX `ECANCELED` — the system dropped the change.                                 |
| `[com.iconswitcher.IconSwitcher:not_active]` | The app was in the background, or stayed inactive for 15 s. Harmless; retry later. |

```ts
import IconSwitcher, { IconSwitcherError } from 'react-native-icon-switcher';

try {
  await IconSwitcher.set('halloween');
} catch (error) {
  if (!(error instanceof IconSwitcherError) || error.code !== 'os_rejected') {
    throw error;
  }

  const cancelled =
    error.message.startsWith('[NSCocoaErrorDomain:3072]') ||
    error.message.startsWith('[NSPOSIXErrorDomain:89]') ||
    error.message.startsWith('[com.iconswitcher.IconSwitcher:not_active]');

  if (cancelled) {
    // The icon is unchanged. Retry `not_active` once the app is active again.
    return;
  }

  // Some other OS failure. `error.message` still starts with `[domain:code]`.
  throw error;
}
```
