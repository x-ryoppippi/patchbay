---
name: verify-on-testbox
description: Run a change on a Blacksmith Testbox and record a video of it for the pull request body. Use when a change needs to be seen running on a real Mac.
---

# Verify on Testbox

1. Make the E2E scenario in `Sources/PatchbayApp/NativePickerSuite.swift` exercise the change, so that the recording shows it. Don't add a unit test for what E2E already shows.
2. Commit and push the branch.
3. From the worktree root, in the development shell, warm up a box. `origin` must name `x-ryoppippi/patchbay`.

   ```sh
   blacksmith --org x-ryoppippi testbox warmup .github/workflows/testbox-dev.yml \
     --ref <pushed-branch> --job dev --idle-timeout 30
   ```

4. Build and record. Run everything through the job's tmux server, which has Nix and the grants:

   ```sh
   tmux='~/.nix-profile/bin/tmux -S /tmp/testbox.sock run-shell -c $PWD'
   blacksmith --org x-ryoppippi testbox run --id <id> --wait-timeout 40m \
     "$tmux 'nix develop --command just build'"
   blacksmith --org x-ryoppippi testbox run --id <id> \
     "$tmux 'nix run --inputs-from . nixpkgs#just -- e2e result --record'"
   blacksmith --org x-ryoppippi testbox download --id <id> target/e2e/picker-flow.mp4
   ```

5. Stop the box: `blacksmith --org x-ryoppippi testbox stop --id <id>`.
6. Watch the video. It must show the change working and nothing private.
7. Attach it with `gh pr create --attach`, and say in the body where it was recorded and what it shows.

If a fix is needed, push it and record again.

## Boundaries

- Run screen recordings and live-device scenarios only on a disposable Mac. Use the offscreen fixture picker (`just e2e result` or `just docs-images`) for local checks.
- Check which files the first run will sync; untracked files are sent too.
