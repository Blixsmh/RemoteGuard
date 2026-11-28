# Changelog

## 0.1.0

First release.

- Per player token bucket rate limits on RemoteEvent, UnreliableRemoteEvent and RemoteFunction
- Argument schemas: numbers, integers, strings, vectors, CFrames, instances, enums, buffers, arrays, maps, structs, unions, literals
- Extra arguments are rejected
- Middleware for game specific checks
- Decaying strike score with `Violated` and `Flagged` signals, optional auto kick
- Rate limits scale with `Player.DeviceTrustLevel`
- `RemoteGuard.invokeClient` with a timeout and return value checks
- RemoteFunction handler errors are caught so stack traces don't leak to clients
