# GNSS on mainline Android

Index page for #227 (open GNSS HAL) and #231 (the GNSS fix is one of the
checks before SELinux becomes enforcing by default). States only repeat
what the linked docs and ticket comments say. Newest state:
ticket #227 (private tracker).

## Status

| Feature | State | Evidence |
|---|---|---|
| Design choice | Closed `gnss`/`loc_api` userspace needs the old IPC router; plan was a clean-room QMI LOC service plus an AIDL GNSS HAL, first ship without GNSS | ANDROID-USERSPACE.md "GNSS" |
| `gnss-hal-open` in the product (AIDL IGnss V7, `hal_gnss_open` domain, no stock GNSS HAL) | Built into image `g227a-adbkey` | #227 comment 10125 |
| Framework crash loop from `@nullable` extensions answering `Ok(None)` | Fixed (`UNSUPPORTED_OPERATION` for the five nullable getters); system_server stable for 5 minutes, `gps` provider listed | #227 comments 10173 and 10184, image `combo-1214b-adbkey`, run `combo-run4` |
| GPS session and first fix | Owner test: session started through the HAL, first SV status 22 satellites indoors, first fix 39.2 s after start at a window. No coordinates logged | #227 comment 10212, image `combo-1214d` |
| No mobile data, no SUPL/XTRA/AGnss | By design: the HAL has none, so GNSS never uses mobile data. Not separately measured on the phone | #227 comment 10125 |
| HAL starts while SELinux enforcing | Passed ("the GNSS HAL starting") | ANDROID-USERSPACE.md "Phone runs of p1221a" |
| Fix while SELinux enforcing, outdoors | Not tested; open. The one owner step: take the phone outside with SELinux enforcing and run `gnss-fix-check.sh run --app <gps-app-package>` (script is on master, written at the desk) | ANDROID-USERSPACE.md (same section, "Not tested"); `SM6125-STATUS.md` row "SELinux enforcing (#231)" |

## Where to read more

- ANDROID-USERSPACE.md: [GNSS](ANDROID-USERSPACE.md#gnss), [Phone runs of p1221a, enforcing](ANDROID-USERSPACE.md#phone-runs-of-p1221a-enforcing-2026-12-17), [24. SELinux policy for enforcing (#231)](ANDROID-USERSPACE.md#24-selinux-policy-for-enforcing-231)
- #227 comments 10125, 10173, 10184, 10188 (why no start/stop log lines, how to start a session with a GPS app), 10212.
- #231: the review comments that list the open runs (cable-out suspend, call wake lock, GNSS fix).

## Test scripts

- Fix test: see the next entry. The manual procedure is in #227 comment 10188 (`setprop ctl.restart vendor.gnss-hal-open`, a GPS test app, `dumpsys location`).
- `mainline/android/gnss-fix-check.sh` (on master): `run --app <gps-app-package>` (or `start`, walk outside, `collect`) enables location, launches the app, polls the HAL log and `dumpsys location`, counts GNSS-domain denials and prints PASS/FAIL (needs SELinux Enforcing). Prints accuracy and age only, never coordinates, and never touches mobile data. `selftest` checks the parsers. Details: ANDROID-USERSPACE.md section 24, "GNSS fix". Not yet run on the phone.
- Smoke runs that include the HAL: `mainline/android/check.sh`.
