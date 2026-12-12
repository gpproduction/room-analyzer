## What changed

<!-- One or two plain sentences anyone on staff would understand: what's different now and who notices. Details after. -->

## How it was checked

<!-- swift build, swift test; tried against Backstage (Tools/fake-analyzer.js's receiving side, or a real Backstage) and which mic/interface; what was NOT verified. -->

## Security

<!-- Required: the "Security section" check fails until every line is ticked. Tick a line that doesn't apply and add "n/a: why". See SECURITY.md. -->

- [ ] Nothing new listens on the network
- [ ] No passwords, keys or tokens in code, logs, config files or commits (the Backstage key goes in the Keychain)
- [ ] Anything read from files or the network (correction files, the setup file, Backstage) is checked before it's used, and can't crash the app
- [ ] No new outside packages, or each one is named here with why it's needed
- [ ] A person read the whole diff (AI-written code included) before merging
