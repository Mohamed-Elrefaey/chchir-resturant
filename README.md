# RestoPOS

[Download the Windows demo](https://github.com/Mohamed-Elrefaey/chchir-resturant/releases/download/v1.0-demo/RestoPOS-windows-demo.zip). It is a debug-signed sideload build with no printer support, and it needs no GitHub account.

Small cashier app for a local restaurant, rebuilt from scratch with a dark Arabic RTL interface for Windows. The whole app lives in one Dart file, which keeps it easy to read and to hand over.

![brand](assets/branding/resto.png)

## What it does

- Filter the menu by category and search by name
- Add items to the cart, change quantities, remove lines
- Takeaway, dine-in and delivery, with service or delivery charge
- Keeps the last 500 orders on the machine, no server and no internet
- Order history screen
- Arabic PDF invoice, printed or saved
- Excel export and import of the menu
- Restaurant name, logo and phone numbers editable from settings

## Tech stack

- Flutter for Windows with `window_manager`
- `shared_preferences` for local storage (menu, orders, settings)
- `pdf` and `printing` for invoices
- `excel` and `file_picker` for menu import and export
- `intl` with the Cairo font for Arabic
- `inno_bundle` and an Inno Setup script for the installer

## Run it

```powershell
flutter pub get
flutter run -d windows
```

## Build it

```powershell
flutter build windows --release
```

`installer/cashier_setup.iss` builds the setup exe with Inno Setup. Two built installers sit in `installer/` (`RestoPOS-x86_64-2.22.0+28-Installer.exe` and `RestoPOS-x86_64-2.22.1+29-Installer.exe`).

## Project structure

```
lib/main.dart        the app: state, storage, screens and printing
installer/           Inno Setup script and built installers
assets/              Cairo font and branding
test/                settings tests
```

## Notes

Everything is in `lib/main.dart` on purpose: it is a small, single-purpose tool with no state management package and no database. The app keeps a program clock offset so the cashier can correct the time on a machine with a wrong clock, and it stores the restaurant logo as base64 in preferences.

## Author

Built by [Mohamed Elrefaey](https://github.com/Mohamed-Elrefaey), Flutter developer.
[LinkedIn](https://www.linkedin.com/in/mohamed-elrefaey-flutter/) · [Portfolio](https://mohamedelrefaey.surge.sh)
