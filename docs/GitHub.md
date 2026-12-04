# GitHub on iPad

Open **Projects → GitHub…**, or open the magnifying-glass menu in an existing workspace and choose **GitHub**. This optional dashboard connects directly to GitHub.com. Connect using a personal access token. Enable **Remember on this device** to save it in the device-only Keychain. Reopen the dashboard and tap **Use Saved Token** to reconnect. **Sign Out and Remove Saved Token** clears the local dashboard credential. Revoke it in GitHub's settings to invalidate it with GitHub. Other Git and SSH credentials are managed in their own panels.

Use a short-lived fine-grained token restricted to a disposable repository. Repository **Metadata: read** gives repository access information. Add **Contents: read** for cloning and reading releases, **Actions: read** for runs/jobs/logs/artifacts, **Issues: read** for issues and **Pull requests: read** for PRs. For tests that change the repository, set **Actions: read and write** for dispatch/cancel/rerun, **Issues: read and write** for issue actions, **Pull requests: read and write** for PR actions, and **Contents: read and write** for draft release creation. GitHub can also require organization approval or SSO. The token stays out of clone URLs, project metadata, API errors and preview content.

Repositories can be listed or opened by exact `owner/name`. Cloning uses the existing HTTPS Git transport and creates a regular project with a `.git` directory. Use the local Git panel for subsequent pull and push operations and supply that panel's own scoped credential when required. The dashboard does not copy its token into the Git panel.

Actions dispatch uses the branch or tag as it exists on GitHub. The workflow needs `workflow_dispatch` on the default branch. The dispatch form accepts a JSON object with named string, boolean or numeric inputs, or a blank field for defaults. Use the SSH Remote Builds screen to sync and build local edits. Refresh runs, run status, jobs and artifacts manually. Logs are per completed job. The app bounds each log download at 4 MiB and displays its latest 256 KiB after credential redaction. Artifacts are run-level ZIPs, including for reruns, and export through Files up to 64 MiB. The app does not extract or execute the archive. GitHub retention, permissions, rate limits and runner availability apply.

The discussion screens display text and comments, with authorized create/comment/close/reopen. Release screens display notes and asset metadata and can create drafts. Use GitHub for PR reviews and merging, release publication, asset uploads and large downloads.

## Physical iPad acceptance

1. Download the successful **independent unsigned IPA** for the exact final commit, extract and install it using your usual signing process. Record commit, artifact digest, iPad model, iPadOS version and installation method. Before connecting GitHub, enable airplane mode. Create a disposable local project, save a file, relaunch and check the text. Initialize Git and commit locally. Open the local HTML preview and check its console. Confirm that no account is required.
2. On GitHub, create a disposable **private** repository with Issues and Actions enabled. Add an initial commit. On its default branch, save the fixture below as `.github/workflows/ipad-test.yml`. Make a second branch with a committed change for PR testing. Create the scoped token above and keep it out of any repository files or screenshots. If needed, use a different organization/repository for the SSO error case.
3. In the app, try a revoked or deliberately wrong token. Expect a token error. Connect with the valid token and enable **Remember on this device**. Close and relaunch, choose **Use Saved Token**, and confirm the same username. Browse repositories and open the private test repo by exact name. Try a repo outside the selected scope and check the access error.
4. Clone to a fresh local project. Verify its committed files and Git history. With a duplicate destination name, verify the existing project is preserved. For a disconnected clone, verify the project list contains no partial clone. Inspect `.git/config` on a trusted device and confirm the remote is a credential-free HTTPS URL. Turn airplane mode on and open the cloned project and its saved files.
5. Reconnect online. Make a local edit and leave it uncommitted. From the dashboard choose **Actions → Workflows → iPad GitHub integration**. Check the default ref, enter `{"label":"ipad-m08"}`, review the target and dispatch once. Check **Workflow Runs** and refresh until the new run appears. Verify the run uses the expected remote commit and the uncommitted iPad edit never reaches GitHub. Try a bad ref or input name and verify the dispatch error.
6. Refresh the run from queued/in-progress through completion. Open **Jobs and Logs**, then the test job. Compare the status, steps and downloaded job log with GitHub. The label should be visible and the login token should never appear in the UI or output. In **Artifacts**, select `ipad-check`, choose **Download ZIP and Save to Files**, then open the exported ZIP from Files. Compare `result.txt` with the expected label. Repeat with Files export canceled and with a disconnected download. Verify no partial ZIP is published. If an expired artifact is available, check the expired state.
7. Dispatch with `{"hold":true}` and cancel the run while queued or running. Refresh until GitHub reports cancellation. Rerun a completed test run and verify the attempt increments. To check **Rerun failed jobs**, run with `{"fail":true}` and retry the failed jobs. With an Actions read-only token, confirm browsing works and dispatch/cancel/rerun report permission errors. Check the run list before retrying any request whose outcome was uncertain.
8. Create a test issue, add a comment, close and reopen it. Create a PR from the prepared remote branch, open it, add a comment, close and reopen it. Compare the changes with GitHub's website. Check that PRs are absent from the issue list. Create a draft release and verify its draft flag, tag and notes on GitHub. Check that a read-only token reports permission errors for these actions.
9. While connected, open a disposable local HTML page with `fetch('https://api.github.com/user')` and log whether the request fails. Check that the preview's bridge supplies no GitHub account data or token and its existing offline policy blocks the request. Return to the dashboard, sign out, relaunch and verify **Use Saved Token** is gone. Revoke the test token on GitHub. Repeat offline save/reopen, a local Git commit and the usual SSH connection or remote build checks.
10. Record each outcome as PASS, FAIL or NOT TESTED. Include the run URL, artifact content or hash, token permission categories, and any error text with secrets removed. Check portrait, landscape, Split View and compact layout where available.

### Disposable workflow fixture

```yaml
name: iPad GitHub integration
on:
  workflow_dispatch:
    inputs:
      label:
        type: string
        default: ipad-m08
      fail:
        type: boolean
        default: false
      hold:
        type: boolean
        default: false
permissions: {}
jobs:
  sample:
    runs-on: ubuntu-latest
    steps:
      - name: Wait for cancellation test
        if: inputs.hold
        run: sleep 90
      - name: Write test artifact
        env:
          LABEL: ${{ inputs.label }}
        run: printf '%s\n' "$LABEL" | tee result.txt
      - uses: actions/upload-artifact@v4
        with:
          name: ipad-check
          path: result.txt
      - name: Optional failure
        if: inputs.fail
        run: exit 1
```

## Host tests

From the repository root, compile the Foundation-only client and run it against the disposable HTTP receiver. This tests request construction, model decoding, JSON input validation, authorization, redirection without the token, download limits and error redaction. Live GitHub permissions, dispatch and Files behavior require the physical procedure above.

```sh
ios/GitHubTests/test.sh
```
