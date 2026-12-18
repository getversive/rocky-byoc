# Run one live sandbox check

## Run the sandbox check <!-- test -->

**Billable.** Saving an enabled cloud can start the first build. Watch **Runners** and the image status in Setup. Click **Set up now** if needed. Allow up to an hour for the first build. Wait for a ready image, an idle workspace and the correct provider and repository before continuing.

**In the browser** choose **Check the sandbox** once, follow the run link and refresh until it finishes. The check starts the app and requests the configured URL. It does not ask a model to review the code.

**Optional automated check** instead of the button. From the root of your `rocky-byoc` clone, run the command below after the optional npm install. Sign in as an owner or admin in the temporary Chrome window. Open the correct workspace’s Setup page within five minutes. The script clicks the button and monitors the new run. Do not start a second run.

```bash
node scripts/check.mjs sandbox --run
```

**Pass** means a fresh run ID, successful `stack_up`, a passing app URL check and unchanged Rocky credits. Open the printed run link, check the app returned HTTP 200 and confirm the outbound filter actually ran in Runners. The read-only access check alone cannot prove these results.

**Fail** exits with 1 for a failed check or 2 for missing setup. `SKIP` means a check still needs separate verification. On a timeout, inspect the printed run before retrying. It may still be running. If the app failed, check the branch and root file, the stack script and port 3001. If the workspace check failed, compare the profile, cloud, workspace ID, URL and exact repository with the exported values.

Use the next provider commands during the build or run and again after it finishes. To observe a short run, open another Bash terminal signed in to the same account and repeat the relevant variable exports there. Record resource IDs and check that temporary machines and cloned disks disappear. A saved base image or volume can remain until teardown.

**Optional review test before cleanup.** With a model connected, create a disposable branch on the test repository. Change `* 10` to `+ 10` in `index.html`, open a pull request and ask Rocky to test three seats in a browser. Choose **Review** in Rocky. Expect evidence of $13 instead of $30 on the new commit, the intended cloud and model, and no remaining temporary VM or disk. Check the provider’s usage and Rocky ledger. Close the test PR without merging. This extra test can incur model and VM charges and post review feedback.
