# Security

Room Analyzer runs on the FOH Mac, on the same network as Backstage. This page says what the
app exposes, how changes are checked before they ship, and how to tell us about a problem.

## Reporting a problem

Please don't open a public issue for a security problem. Use **Report a vulnerability** on this
repository's **Security** tab, which reaches the maintainers privately. Tell us what you found,
how to reproduce it, and which version you were running.

## What the app exposes

- **Nothing to the network.** The app opens no ports and listens for nothing.
- **One outbound connection.** It connects out to Backstage's `/ws/analyzer` WebSocket at the
  address in its settings, and only sends: the sound level, the spectrum, the input's name and
  when it was calibrated. It never sends audio.
- **The Backstage key is in the Keychain**, never in the setup file. Backstage refuses
  connections with the wrong key. The connection is plain `ws://` on the local network, like
  the rest of Backstage: keep Backstage on the production network or a VLAN guests can't join.
- **The microphone.** macOS asks once for permission to use audio inputs. The app reads only the
  device and channel chosen in its Input panel.

## How changes are checked

Every pull request into `main` must pass these checks before it can merge:

| Check | What it does |
| --- | --- |
| **Code** | Builds the app and runs the tests on macOS. |
| **Security** | Scans the PR's commits for passwords and keys (gitleaks); fails if anything starts listening on the network; fails if any outside Swift package is added. |
| **Security section** | The PR description's Security checklist is filled in, every line ticked or marked n/a with a reason. |

Some of this code is written with AI assistance. AI-written code gets the same checks and a
person reads the whole diff before it merges.
