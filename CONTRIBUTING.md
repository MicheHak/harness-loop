# Contributing

Thanks for looking. harness-loop is small, and it stays useful by keeping a few
rules that the tooling enforces.

## The four rules

1. **Genericity.** The engine never names a host project, its tools or its paths.
   Everything project-specific lives in that project's `project.sh` and campaign
   files. `lint.sh` checks it.
2. **Portability.** Everything must hold on Linux (GNU), macOS (bash 3.2, BSD
   tools) and Windows (Git Bash). No bash 4 construct, no GNU-only flag without a
   fallback. `lint.sh` checks it; CI also runs the bench under bash 3.2, Git Bash and
   macOS. macOS does not block a merge (GitHub often has no Mac free): read its
   result before a release.
3. **Single source.** The engine is fixed here, never in an installed copy. A copy
   carries an `ENGINE.manifest`, and `lint.sh` turns red in a copy whose engine
   files have drifted.
4. **Report first.** Any defect of the engine gets an issue before anyone fixes it.
   Issues here are public: describe the engine's behaviour, never your project's
   names, code or data.

## Before you open a pull request

```bash
./lint.sh && ./selftest.sh
```

Both must pass. The bench needs no network and no API key: it drives the engine
with `fake-agent.sh` in throwaway git repositories. It takes about 4 minutes on
Linux and much longer on Git Bash; `./selftest.sh <filter>` runs the sections
whose name contains `<filter>`.

- A fix comes with the bench case that fails without it.
- Bump `VERSION` and add a `CHANGELOG.md` entry when the engine's behaviour changes.
- If the bench goes red, fix the engine; never disable the case.
- Engine messages are a contract: the monitor and the bench parse some of them.
  Rewording one means updating `harness-monitor.html`, `monitor-selftest.cjs` and the
  bench in the same change.
