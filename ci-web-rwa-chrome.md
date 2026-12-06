# Real World App, Chrome, on Speedrun's CI

<!-- Written by results.py from history.jsonl: edits here are overwritten. -->

Each flow's time, the last 8 pushes, newest first (GitHub Actions ubuntu-24.04 runner (4 vCPUs), headless). ▲/▼: at least 15% slower/faster than the push before.

| Flow | d24064f<br>12-06 00:18 | 6c5469b<br>12-04 11:37 | 0738edc<br>12-04 11:22 | b2d2051<br>11-28 03:52 | d761c69<br>11-28 03:17 | 84bf362<br>11-27 19:08 | 38da57c<br>11-27 16:36 | 19bcdb7<br>11-12 22:37 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Add a bank account | 0.83 s ▲ +32% | 0.63 s | 0.60 s | 0.55 s | 0.58 s | 0.52 s | 0.65 s | 0.73 s |
| Edit user settings | 1.25 s ▲ +70% | 0.73 s ▼ −33% | 1.09 s ▲ +36% | 0.80 s ▼ −33% | 1.19 s ▲ +35% | 0.88 s | 0.83 s | 0.90 s |
| Like and comment on a transaction | 0.72 s | 0.63 s | 0.65 s | 0.58 s | 0.72 s | 0.57 s | 0.58 s | 0.78 s |
| Request money | 0.85 s ▲ +34% | 0.64 s | 0.79 s | 0.62 s | 0.61 s | 0.55 s | 0.64 s ▼ −28% | 0.88 s |
| Send a payment | 1.31 s ▲ +59% | 0.83 s ▼ −54% | 1.79 s ▲ +53% | 1.17 s | 0.98 s | 0.96 s | 1.15 s | 1.04 s |
| Sign in and out | 0.44 s | 0.45 s | 0.42 s | 0.33 s | 0.40 s | 0.32 s | 0.41 s | 0.48 s |
| Sign up, sign in, onboarding | 1.62 s ▲ +18% | 1.38 s | 1.37 s ▲ +18% | 1.16 s ▼ −18% | 1.42 s ▲ +36% | 1.04 s | 1.24 s ▼ −30% | 1.76 s |
| **All flows** | 7.03 s ▲ +33% | 5.29 s ▼ −21% | 6.70 s ▲ +29% | 5.21 s | 5.89 s ▲ +22% | 4.84 s | 5.50 s ▼ −16% | 6.57 s |
| **Wall clock** | – | – | – | – | – | – | – | – |
