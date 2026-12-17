# Releases

Web deploys to nerdster.org, newest first. Build numbers come from the git commit count
(`bin/deploy_web.sh`).

## Smoke test

Run against the deployed site after a deploy:

- Sign in by scanning the QR with the ONE-OF-US phone app
- Content loads

## 1.1.31+1565 — 2026-12-16 — deployed to nerdster.org

- Home page: the link to Marge's statements shows her home statement
- Automated: `bin/run_all_tests.sh` passed (7/7, incl. Android integration), on a copy of production's data
- Smoke test: not recorded

## 1.1.31+1562 — 2026-12-16 — deployed to nerdster.org

- Reads identity streams that start with a home statement; new Simpsons demo keys
- Automated: `bin/run_all_tests.sh` passed (7/7, incl. Android integration)
- Smoke test: passed, by Yotam with his own identity (signed in by phone app; content loaded,
  About shows 1.1.31+1562)

## 1.1.31+1558 — 2026-12-03 — deployed to nerdster.org

- Toolchain: Flutter 3.50.1
- Automated: `bin/run_all_tests.sh` passed (7/7, incl. Android integration)
- Smoke test: passed (incognito Chrome; signed in by phone app 2.0.49+431; content loaded,
  About shows 1.1.31+1558)

## 1.1.31+1557 — 2026-10-12 — deployed to nerdster.org

- Toolchain: Flutter 3.44.6
- Automated / smoke test: not recorded (deployed before this log existed)
