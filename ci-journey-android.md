# Journey, Android, on Speedrun's CI

<!-- Written by results.py from history.jsonl: edits here are overwritten. -->

Each step's time, the last 8 pushes, newest first (GitHub Actions ubuntu-24.04 runner (4 vCPUs), API 35 emulator (pixel_7, 4 cores, 4 GB)). ▲/▼: at least 15% slower/faster than the push before.

| Step | abbed6a<br>12-14 23:48 | d9e560c<br>12-06 01:50 | 333b276<br>12-06 00:23 | d24064f<br>12-06 00:19 | 6c5469b<br>12-04 11:38 | 0738edc<br>12-04 11:23 | b2d2051<br>11-28 03:53 | d761c69<br>11-28 03:36 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 1. Launch app "dev.speedrun.bench" | 0.9 s | 0.6 s | 0.4 s | 0.5 s | 0.5 s | 0.8 s | 0.5 s | 1.1 s |
| 2. Tap on id: onboarding-skip | 3.8 s ▼ −49% | 7.4 s ▲ +37% | 5.4 s | 5.2 s ▲ +34% | 3.9 s | 3.6 s | 3.5 s ▼ −24% | 4.6 s |
| 3. Tap on id: phone-input | 0.2 s | 0.5 s | 1.0 s | 1.0 s | 0.8 s | 1.2 s | 0.4 s | 1.0 s |
| 4. Input text 5550101234 | 2.6 s | 3.1 s | 2.7 s | 3.0 s | 2.4 s | 1.9 s | 2.8 s | 2.3 s |
| 5. Tap on id: next | 0.9 s | 0.5 s | 0.5 s | 0.8 s | 0.7 s | 1.6 s | 0.9 s ▼ −65% | 2.5 s |
| 6. Tap on id: code-input | 1.6 s ▼ −45% | 2.9 s | 2.9 s | 2.5 s | 1.5 s | 2.5 s | 2.8 s ▲ +212% | 0.9 s |
| 7. Input text 123456 | 2.1 s | 1.3 s | 1.2 s | 1.8 s | 1.3 s | 1.0 s | 0.8 s | 1.6 s |
| 8. Tap on id: notify-later | 3.0 s ▼ −41% | 5.2 s ▲ +25% | 4.1 s | 3.7 s | 3.0 s | 2.9 s | 2.8 s | 3.3 s |
| 9. Assert that "Hi, Alex" is visible | 0.0 s | 0.0 s | 0.0 s | 0.0 s | 0.0 s | 0.0 s | 0.0 s | 0.0 s |
| 10. Tap on id: tab-shop | 1.1 s | 1.3 s | 1.1 s | 1.1 s | 0.8 s | 0.8 s | 0.9 s | 0.8 s |
| 11. Tap on id: search-input | 0.1 s | 0.1 s | 0.2 s | 0.4 s | 0.9 s | 0.2 s | 0.1 s | 0.4 s |
| 12. Input text sneaker | 2.6 s | 3.5 s | 2.8 s ▼ −29% | 3.9 s ▲ +137% | 1.6 s | 2.2 s | 2.0 s | 2.2 s |
| 13. Press Enter key | 0.6 s | 1.2 s | 1.6 s | 0.6 s | 0.5 s | 0.5 s | 0.6 s | 1.0 s |
| 14. Assert that "6 products" is visible | 0.5 s | 0.0 s | 0.1 s | 0.6 s | 0.8 s | 0.5 s | 0.4 s | 0.0 s |
| 15. Tap on "City Sneaker" | 1.7 s | 1.4 s | 1.5 s | 1.8 s | 1.2 s ▲ +831% | 0.1 s ▼ −90% | 1.4 s ▲ +712% | 0.2 s |
| 16. Tap on id: size-M | 1.0 s | 1.2 s | 1.1 s | 0.8 s | 0.3 s ▼ −85% | 2.3 s ▲ +1445% | 0.1 s ▼ −90% | 1.4 s |
| 17. Tap on id: color-Blue | 1.2 s | 0.6 s | 0.6 s | 0.9 s | 1.7 s ▲ +155% | 0.7 s | 1.0 s | 0.7 s |
| 18. Tap on id: qty-plus | 0.3 s | 0.4 s | 0.3 s | 0.4 s | 0.4 s | 0.2 s | 0.5 s | 0.7 s |
| 19. Assert that "Qty 2" is visible | 0.0 s | 0.0 s | 0.0 s | 0.0 s | 0.0 s | 0.0 s | 0.0 s | 0.0 s |
| 20. Tap on id: qty-plus | 0.5 s | 0.2 s | 0.3 s | 0.4 s | 0.2 s | 0.2 s | 0.1 s | 0.1 s |
| 21. Assert that "Qty 3" is visible | 0.0 s | 0.0 s | 0.0 s | 0.0 s | 0.0 s | 0.0 s | 0.0 s | 0.0 s |
| 22. Tap on id: add-to-cart | 0.8 s | 0.4 s | 0.7 s | 0.6 s | 0.8 s | 0.4 s | 0.3 s | 0.5 s |
| 23. Assert that "Cart \(3\)" is visible | 0.0 s | 0.0 s | 0.0 s | 0.0 s | 0.0 s | 0.0 s | 0.0 s | 0.0 s |
| 24. Tap on id: go-to-cart | 0.9 s | 1.0 s ▼ −57% | 2.3 s ▲ +101% | 1.2 s | 1.3 s | 1.0 s | 0.9 s | 1.0 s |
| 25. Assert that "Size M · Blue" is visible | 0.0 s | 0.0 s | 0.0 s | 0.0 s | 0.0 s | 0.0 s | 0.0 s | 0.0 s |
| 26. Tap on id: header-back | 1.2 s | 1.2 s | 1.5 s | 1.5 s | 1.3 s | 1.5 s | 1.1 s | 1.1 s |
| 27. Tap on id: header-back | 1.1 s | 1.0 s | 1.4 s | 1.1 s | 1.2 s | 0.9 s | 1.0 s | 0.8 s |
| 28. Tap on id: tab-profile | 0.5 s | 0.3 s | 0.7 s | 0.7 s | 0.4 s | 0.3 s | 0.4 s | 0.3 s |
| 29. Tap on id: security | 1.2 s | 1.1 s | 1.3 s | 1.2 s | 1.2 s | 1.0 s | 1.0 s | 1.1 s |
| 30. Tap on id: key-1 | 1.6 s | 1.7 s | 1.7 s | 1.7 s | 1.4 s | 1.5 s | 1.6 s | 1.3 s |
| 31. Tap on id: key-2 | 0.1 s | 0.6 s | 0.2 s | 0.3 s | 0.5 s | 0.2 s | 0.3 s | 0.1 s |
| 32. Tap on id: key-3 | 0.3 s | 0.2 s | 0.4 s | 0.3 s | 0.1 s | 0.3 s | 0.4 s | 0.1 s |
| 33. Tap on id: key-4 | 0.1 s | 0.3 s | 0.3 s | 0.2 s | 0.7 s | 0.4 s | 0.5 s | 0.2 s |
| 34. Assert that "Confirm your PIN" is visible | 0.3 s | 0.4 s | 0.3 s | 0.6 s | 0.0 s | 0.0 s | 0.0 s | 0.4 s |
| 35. Tap on id: key-1 | 0.3 s | 0.4 s | 0.3 s | 0.2 s | 0.1 s | 0.1 s | 0.3 s | 0.1 s |
| 36. Tap on id: key-2 | 0.1 s | 0.3 s | 0.3 s | 0.3 s | 0.3 s | 0.2 s | 0.1 s | 0.1 s |
| 37. Tap on id: key-3 | 0.2 s | 0.2 s | 0.3 s | 0.3 s | 0.9 s | 0.2 s | 0.3 s | 0.2 s |
| 38. Tap on id: key-4 | 0.1 s | 0.3 s | 0.1 s ▼ −91% | 1.4 s ▲ +596% | 0.2 s | 0.2 s | 0.1 s | 0.2 s |
| 39. Assert that "PIN set" is visible | 1.1 s | 1.1 s | 1.2 s | 0.0 s ▼ −100% | 1.0 s | 1.3 s | 1.2 s | 1.1 s |
| 40. Tap on id: tab-lab | 0.3 s | 0.8 s | 1.3 s | 0.5 s | 0.2 s | 0.4 s | 0.3 s | 0.4 s |
| 41. Tap on id: lab-drag | 0.9 s | 1.3 s | 1.0 s | 1.1 s | 1.1 s | 1.1 s | 1.0 s | 1.1 s |
| 42. Tap on id: open-long-list | 2.4 s ▼ −42% | 4.1 s | 3.6 s | 3.4 s ▲ +50% | 2.3 s | 2.7 s | 2.7 s | 2.7 s |
| 43. Scrolling DOWN until "Row 60" is visible with speed 40, visibility percentage 100%, timeout 60000 ms, with centering disabled | 3.1 s ▼ −71% | 10.7 s | 10.2 s | 9.1 s ▲ +187% | 3.2 s ▼ −28% | 4.4 s | 5.1 s ▼ −45% | 9.4 s |
| 44. Tap on "Row 60" | 0.2 s | 0.3 s | 0.3 s | 0.2 s | 0.2 s | 0.2 s | 0.2 s | 0.2 s |
| 45. Assert that "Picked row 60" is visible | 0.0 s | 0.0 s | 0.0 s | 0.0 s | 0.0 s | 0.0 s | 0.0 s | 0.0 s |
| **Total** | 41.4 s ▼ −30% | 59.1 s | 57.3 s | 55.3 s ▲ +35% | 40.8 s | 41.4 s | 40.5 s | 47.2 s |
