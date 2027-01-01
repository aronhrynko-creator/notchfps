# Changelog

## 1.0.1 - 2027-01-01

Fixes from a code review with ChatGPT.

- Switching from a busy app to a game that is still loading no longer shows a false freeze.
- Freezes in games that run below 20 FPS are no longer missed.
- Moving the mouse after a rest no longer counts the rest as a freeze.
- A memory leak after every sleep and display change is fixed.
- With several external displays, a game is measured on the display that shows its frames.
- If the frame counters do not answer, the app tries again every 10 seconds instead of staying at `? FPS`.
- A rare data race in the TCP ping is fixed, and a refused connection no longer waits for the timeout.

## 1.0.0 - 2027-01-01

First public release.

- Screen FPS from the display controller's own counters, with `idle` and `freeze` states.
- Ping to 1.1.1.1 with a TCP fallback when ICMP is blocked.
- Charger power in watts while charging.
- Time to 80% charge on MacBook Pro 16" M1 Pro; hidden on models without a measured charging curve.
- English and Russian interface.
- Menu with Open at Login and Quit, in the menu bar and when the app is opened again.
- MacBooks without a notch: the built-in display is measured and the pill is centred.
- Several external displays: the busiest one is shown instead of adding their frames together.
