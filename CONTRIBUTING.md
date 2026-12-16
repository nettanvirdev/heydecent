# Contributing

Thanks for helping. Small, focused changes are the easiest to review.

## Before you start

- **Bugs:** search the [issues](https://github.com/nettanvirdev/heydecent/issues) first, then open one with steps to reproduce.
- **Features and larger changes:** open an issue to discuss it before writing code.
- **Security problems:** don't open an issue. See [SECURITY.md](SECURITY.md).

## Set up

Follow the guide for your platform: [macOS](apps/heydecent-macos/README.md) or [Windows](apps/heydecent-windows/README.md). You don't need API keys, because `-mockAPI` runs the app on demo replies.

## Make the change

1. Fork the repo and create a branch from `main`.
2. Match the style of the code around your change.
3. Run the tests:
   - macOS: run the app with `-selftest all`
   - Windows: `cargo test` in `apps/heydecent-windows`
4. For interface changes, open the screen with `-scene <name>` and add before and after screenshots.
5. Open a pull request that says what changed and why.

The two apps are meant to behave the same. If your change affects both and you can only build one, say so in the pull request.

## Keep private things out

- Never commit API keys, tokens or signing files, including your own `DEVELOPMENT_TEAM`.
- Crop screenshots to the app. Remove location data from photos.

By contributing, you agree that your work is released under the [MIT license](LICENSE), and to follow the [code of conduct](CODE_OF_CONDUCT.md).
