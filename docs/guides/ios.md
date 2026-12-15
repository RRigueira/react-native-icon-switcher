# iOS icon switching

This library switches the home-screen icon at runtime with `UIApplication.setAlternateIconName`. Only icons compiled into the binary can be selected. `default` is the primary icon (`alternateIconName == nil`); every other configured name is the asset-catalog set `AppIcon-<name>`.

## How switching works

1. **Support and names** — `set` rejects with `unsupported` when `supportsAlternateIcons` is false, and with `unknown_icon` when the name is not in the `IconSwitcherIcons` plist array.

2. **Queue and active state** — Changes run one at a time, in call order, on the main queue. A change starts only while the app is `active`. UIKit cancels `setAlternateIconName:` (`[NSCocoaErrorDomain:3072]`) in any other state, and the app is `inactive` when the completion of the previous change runs (the system alert is still going away). So a `set` made at that moment, or while the app is inactive or in the background, waits for the next `UIApplicationDidBecomeActiveNotification` instead of being cancelled. Its promise stays pending until then. A pending JS call does not block other work.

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

`<domain>` and `<code>` are the underlying `NSError`'s domain and code. The text after the prefix is the system localized description, which changes with the device language. The `[domain:code]` prefix does not. Match the prefix, not the sentence.

Since the module no longer calls UIKit while the app is not active, the common cause of a cancel (a change made while the app was `inactive` or in the background) is gone. iOS can still cancel a change itself. Those refusals are harmless (the icon stays as it was). The two prefixes to treat as a cancel:

| Prefix                      | Meaning                                                 |
| --------------------------- | ------------------------------------------------------- |
| `[NSCocoaErrorDomain:3072]` | `NSUserCancelledError` — "The operation was cancelled." |
| `[NSPOSIXErrorDomain:89]`   | POSIX `ECANCELED` — the system dropped the change.      |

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
    error.message.startsWith('[NSPOSIXErrorDomain:89]');

  if (cancelled) {
    // The system cancelled the switch. The icon is unchanged.
    return;
  }

  // Some other OS failure. `error.message` still starts with `[domain:code]`.
  throw error;
}
```
