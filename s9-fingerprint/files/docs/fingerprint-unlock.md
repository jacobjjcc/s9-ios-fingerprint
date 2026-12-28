# The Galaxy S9's fingerprint at the lock screen

Rest the saved finger on the reader while the screen is on, and the phone opens to where it was, as an iPhone 8 does with "Rest
Finger to Open". The passcode stays the way in for everything else.

## Who does what

- `drivers/soc/exynos/hakios.exynos_tee.c` (`unlock_thread()`, `fp_unlock()`): while the phone is locked and a finger may unlock it,
  the reader is powered and prepared when the panel begins to wake, with the calibration kept from an earlier test, and asks Samsung's
  own application in the secure OS about each touch. Whose finger it is, is that application's answer alone. The reader stays prepared
  for 20 s after the screen went dark and is then switched off. A touch in the dark opens nothing.
- `iokit/Kernel/MiniAppleKeyStore.cpp` (XNU, `xnu/s9-patches/0039-xnu-finger-unlock.patch`): the rules, and the unlock. Only the
  driver above can call it: there is no selector and no sysctl that unlocks.
- `userland/src/inject_sb.c` (`finger_opens()`, `finger_refused()`): SpringBoard hears of it from `kern.hakios.finger_event` when the
  phone is already unlocked, and is asked for what it does itself after Touch ID. Another finger shakes the lock; from the third
  in a row it also vibrates and brings the keypad (the numbers of `-[CSLockScreenMesaSettings setDefaultValues]`).
- What the lock screen says (`finger_bottom_text()`, `finger_keypad_title()`), as on an iPhone 8: "Rest finger to open" at the bottom, which
  stays there; "Touch ID or Enter Passcode" over the keypad; "Try Again" for two seconds after another finger; "Your passcode is required
  to enable Touch ID" when only the passcode opens it (after a restart iOS's own text stands). iOS's words and views, except the first.
  They follow `may` in `kern.hakios.finger_event`; when no finger may unlock, iOS's own text and its animation are back.
- Settings' Touch ID page has the switch (`unlock` in `com.hakios.touchid`, on when absent; `kern.hakios.finger_unlock`).

## When only the passcode opens it

- after a restart, until it was entered once
- with no passcode set there is nothing to unlock: the reader is not used
- after five other fingers in a row, or while a wrong passcode's delay runs
- after 48 hours locked; and when the passcode was not entered for 156 hours and no finger unlocked in the last 4
- after a new finger was saved, unless the passcode was entered in the five minutes before
- when the switch was turned on, or the finger saved, while the phone was locked

## What it costs

Without it, a lock wipes the keys of classes A, B and P (docs/keystore.md) from memory, and only the passcode brings them back. For a
finger to open the phone they have to stay somewhere, and this port has no Secure Enclave to keep them in: a copy stays in the kernel's
memory while a finger may unlock, and is wiped the moment it may not. So a phone locked with this on protects those classes against
someone who can read the kernel's memory no better than an unlocked one. After a restart, or with the switch off, it is as before.

It is a convenience of this port, not Apple's Touch ID. Applications can ask for the finger through iOS's own pop-up
(`userland/src/inject_coreauthd.m`); they get a yes or a no, and no keychain item is opened by it.

## Checked

- the rules: `qemu/run-passcode-test.sh real`, the lines "finger:"
- iOS 16.5 in QEMU with a made-up reader: from the lock screen to the Home Screen, back into an open application, other fingers, five of
  them, the passcode after that, the switch off and on
- on a Galaxy S9: the saved finger has opened the lock screen. The test application's log ends with "LOCK SCREEN:" lines that say how
  often it did, and how fast the reader was ready
