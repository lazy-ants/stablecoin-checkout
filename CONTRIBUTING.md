# Contributing

Thanks for taking an interest. Bug reports and focused pull requests are welcome.

## Before you open a pull request

```sh
forge install foundry-rs/forge-std --no-git
forge fmt --check
forge build
forge test
```

All four must pass; CI runs the same steps.

## Guidelines

- Keep a change small and focused, and explain the problem it solves.
- Every behaviour change needs a test. A bug fix needs a test that fails without the fix.
- Money-moving logic needs a negative test for every revert path, and the invariant suites must
  keep passing.
- Update `SECURITY.md` if a change alters a trust assumption or adds a limitation.
- Use [Conventional Commits](https://www.conventionalcommits.org/) for commit messages.

## Security issues

Do not open a public issue; see [SECURITY.md](SECURITY.md).
