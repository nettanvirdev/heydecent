# Security

HeyDecent can see the screen, hold API keys and control the computer, so security reports matter.

## Report a problem

Please don't open a public issue. Use [private vulnerability reporting](https://github.com/nettanvirdev/heydecent/security/advisories/new) and include:

- what an attacker could do
- steps to reproduce it
- the platform and commit you tested

Only the latest code on `main` gets security fixes.

## Especially useful reports

- API keys or tool secrets leaking to disk, logs or the wrong host
- Text on screen, in a web page or from a tool making HeyDecent act without the approval it should ask for
- Ways around the risky-step checks or the password-field block
- Skills reading files outside their own folder

## Staying safe

- Use **Ask first** in Settings → Control if you want to approve what it does.
- Only add MCP servers, OpenAPI specs and skills you trust. A local MCP command runs as a program on your computer.
- If a key leaks, revoke it on the provider's site.
