# Retrobian

**A Nokia 6600 running its original Symbian OS on your computer, with the SDK to write C++ apps for it.**

![Two Nokia 6600 phones: the Symbian menu, and a contact stored on the emulated SIM card](docs/phones.png)

This is the phone's real firmware running in QEMU, not a remake. Retrobian builds the emulator, the 1999 compiler and
the Symbian SDK for you, and puts it all behind one command.

- **A phone you can use.** Click the keys or type. Contacts, settings and apps are still there the next time.
- **Easy apps.** Drop a `.sis` file on the phone, or run `retrobian app install`.
- **An SDK that works today.** Four versions of S60 2nd Edition, with no Windows and no Wine.
- **A SIM card.** `retrobian sim` runs Nokia's own modem software with an emulated card.
- **One folder.** Everything lives in `~/.retrobian`. Delete it and it is gone.

| | Phone | SDK |
|---|---|---|
| macOS, Apple Silicon | works | works, through Rosetta |
| macOS, Intel | not tested | not tested |
| Linux, x86-64 | not tested | not tested |
| Linux, ARM | not tested | not supported |

## Install

You need [Zig 0.17](https://ziglang.org/download/) and the firmware of a **Nokia 6600, version 5.53**. The firmware is
Nokia's: it does not come with Retrobian, and Retrobian does not download it.

On macOS:

```sh
brew install zig python ninja meson pkgconf glib pixman unshield mtools
```

On Linux, `setup` prints the command for apt, dnf or pacman if something is missing.

```sh
git clone https://github.com/ry-diffusion/retrobian
cd retrobian
zig build -Doptimize=safe
cp zig-out/bin/retrobian ~/.local/bin/     # or any folder in your PATH

retrobian setup "FIRMWARE FOLDER"
retrobian
```

`setup` takes a while: it builds QEMU (about 7 minutes) and GCC (about 3), and downloads about 100 MB of SDK. The
firmware is recognized by its content, so file names do not matter. You can also drop the folder on the window.

The first start formats the phone's memory and takes about 3 minutes. After that it takes less than one.

## The phone

Drag the shell to move the window.

| Phone | Keyboard |
|---|---|
| Soft keys | F1, F2 |
| Call, end | F3, F4 |
| Menu | F5 or Tab |
| Joystick | arrows and Enter |
| C, pencil | Backspace, Shift |
| 0-9 | 0-9 |
| \* and # | F9, F10 |
| Turn off and close | the button on top, Cmd+Q or Ctrl+Q |

**Always turn it off this way.** The phone's memory is only saved when it turns off.

If Symbian crashes, the window tells you, and the joystick restarts it.

### With a SIM card

```sh
retrobian sim
```

By default Retrobian answers for the modem with scripted replies. This mode runs the modem software from the firmware
instead, with an emulated SIM card. The SIM directory works, and what you save on the card stays there.

Start the phone once without it first. The phone asks for the time and date at every start in this mode. There is no
network, so calls and messages go nowhere.

## Apps

```sh
retrobian app install Game.sis     # a package
retrobian app install myapp        # an app you built with the SDK
retrobian app list
retrobian app remove Game
```

Apps go to a virtual memory card and show up in the phone's menu. Packages must be for Symbian 6 to 8. Those that ask
questions during the installation are not supported.

## Writing apps

```sh
retrobian new hello
cd hello
retrobian build
```

`new` creates the smallest program there is: an `E32Main` that returns 0. It has no window, so it does not show up in
the phone's menu. For an app with an interface, start from the examples in
`~/.retrobian/sdks/current/series60ex`.

| SDK | Phones |
|---|---|
| 2.0 | Nokia 6600 |
| 2.1 | 3230, 6260, 6670, 7610 |
| 2.6 | 6630, 6680 |
| 2.8 | N70, N72, N90 |

```sh
retrobian sdk list
retrobian sdk install 2.6
retrobian sdk use 2.6
```

`setup` installs 2.0, the one for the 6600. New projects come with a `.clangd` file, so editors understand Symbian's
C++.

## How it works

| File | Job |
|---|---|
| `src/phone.zig` | the window |
| `src/vm.zig` | QEMU: keys, screen and crash detection |
| `src/sdl.zig` | the part of SDL3 in use, as a Zig API |
| `src/keypad.zig`, `src/model.zig` | what is specific to the 6600 |
| `src/setup.sh` | downloads and builds everything |
| `src/apps.py` | `.sis` files and the memory card |

Tests:

```sh
zig build test
python3 src/apps_test.py
```

After editing the shell art: `rsvg-convert -w 1350 src/nokia6600.svg -o src/nokia6600.png`.

Set `RETROBIAN_HOME` to use another folder instead of `~/.retrobian`.

## License

GPL-3.0-or-later. See [LICENSE](LICENSE).

## Credits

- [qembian](https://github.com/emgfc/qembian) made the Nokia 6600 board for QEMU, including the modem and the SIM card.
  Retrobian would not exist without it.
- [GnuPoc](https://www.martin.st/symbian/) made the Symbian tools work outside Windows.
- [castholm/SDL](https://github.com/castholm/SDL) builds SDL3 with Zig.

Retrobian is not affiliated with Nokia or Symbian. Their names and trademarks belong to their owners.
