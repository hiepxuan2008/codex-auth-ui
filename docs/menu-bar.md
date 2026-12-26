# macOS Menu Bar App

`macos/` contains a native menu bar app built on the installed `codex-auth`
command and its [JSON API](./json-api.md). It requires macOS 14 or later, and
Xcode to build.

```shell
macos/scripts/build-app.sh            # build macos/build/Codex Accounts.app
macos/scripts/build-app.sh --install  # also copy it to /Applications
swift test --package-path macos       # run the tests
```

## Behavior

- Opening the menu shows stored accounts first, then refreshes usage through the
  API. Reopening it shortly afterwards reuses the previous result.
- Each account shows the share left of its 5-hour and weekly limits and the time
  until each resets. Limits with other window lengths are not shown. The Skydive
  column appears only while at least one account has a trial allowance.
- The next bill is `plan_expires_at` from the JSON API: the end of the paid period in
  the stored login. It does not say whether the subscription renews or what it costs,
  and it only updates when the account's login is refreshed. A date in the past is
  not shown. For Business accounts it is the workspace's billing date.
- Pointing at an account shows its details, including exact reset dates and times.
- An account whose usage could not be updated is marked and keeps its older numbers.
- Selecting an account asks for confirmation if ChatGPT or Skydive is running.
  Both must quit before the switch so old tokens cannot overwrite the new login.
  A successful switch opens ChatGPT first. If Skydive is installed, Codex
  Accounts waits up to one minute for the new ChatGPT process to log a successful
  authenticated account lookup, then restarts SkydiveHelper and verifies the
  replacement process before opening Skydive. If sign-in or the helper restart
  cannot be confirmed, the account stays switched and a warning explains why
  Skydive was skipped. This also applies to automatic switches.
- If either app does not quit, the user can keep waiting, force quit that app,
  or cancel. Cancelling leaves the account unchanged. On cancellation or switch
  failure, Codex Accounts tries to reopen only apps that were running beforehand.
- Login runs `codex-auth login` and can be cancelled. The new account becomes
  active, so the app then offers to restart both apps.
- Deleting an account always asks for confirmation. Deleting the active account
  makes another one active, so the app then offers to restart both apps.
- Account actions are unavailable while another operation is running, because
  `codex-auth` commands must not overlap.

## Automatic switching

Off by default. When on, the app watches the Codex session logs for desktop tasks
whose last turn failed with `usage_limit_exceeded`, then:

1. Refreshes usage. Nothing happens if the active account still has room, for
   example because the user already switched.
2. Picks the other account with the most left in its tighter limit. Accounts below
   10% in either limit, or whose usage could not be updated, are skipped.
3. Shows a 10-second countdown that can be cancelled, then switches as usual.
4. Reopens each stopped task with `codex://threads/<id>?prompt=continue` and presses
   Return.

Return is pressed only while ChatGPT is in front and its focused field contains
exactly that message. Otherwise the user is asked to continue the task. This step
needs the Accessibility permission. Other running tasks are stopped by the restart
and are not continued.

Automatic switching turns itself off after three switches within 10 minutes. Tasks
that stopped before it was turned on, and tasks from the Codex CLI, are ignored.

macOS ties the Accessibility permission to the app's signature, so it must be granted
again after each rebuild unless `CODEX_AUTH_BAR_IDENTITY` names a valid signing
certificate for `build-app.sh`. Do not use a revoked certificate: macOS removes apps
signed with one as malware.

## Skydive allowance

`codex-auth` does not report the weekly Skydive trial, so the app requests it
directly during a usage refresh, once per ChatGPT account:

- `GET https://chatgpt.com/backend-api/wham/usage?source=skydive`, with the access
  token and account ID from the stored account snapshot. This endpoint parameter is
  undocumented and may change.
- The request is read-only. Tokens are never refreshed or stored by the app.
- The seven-day period starts on first use, so no reset time is shown before then.
- Nothing is shown when the request fails or the account has no trial. Plans that
  include Skydive share its usage with the Codex limits.

## Finding `codex-auth`

Apps opened from Finder do not inherit the terminal's `PATH`, so the app reads it
from the user's login shell. If no `codex` is installed there, login uses the copy
bundled with ChatGPT.

## Testing without real accounts

Set `HOME` and `CODEX_HOME` to an isolated directory, and use these variables:

| Variable | Purpose |
|----------|---------|
| `CODEX_AUTH_BAR_PATH` | Replaces the login shell `PATH`, for example to put a fake `curl` or `codex` first |
| `CODEX_AUTH_BAR_TARGET_BUNDLE_ID` | Quits and reopens this app instead of ChatGPT |
| `CODEX_AUTH_BAR_SKYDIVE_URL` | Replaces the Skydive usage URL, so fake accounts send nothing to OpenAI. Debug builds only (`swift run --package-path macos CodexAuthBar`), and only `localhost` or `127.0.0.1` |
