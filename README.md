# RemoteGuard

Server side protection for Roblox remotes. Rate limits per player, checks every argument the client sends, and keeps a strike score so you can actually tell who is abusing your remotes.

Works with `RemoteEvent`, `UnreliableRemoteEvent` and `RemoteFunction`.

```lua
local RemoteGuard = require(ServerStorage.Packages.RemoteGuard)
local S = RemoteGuard.Schema

local swing = RemoteGuard.new(remotes.Swing, {
	rate = 4,
	burst = 6,
	args = { S.unitVector3(), S.literal("drive", "lob", "smash") },
})

swing:Connect(function(player, aim, shot)
	-- aim is a real unit Vector3, shot is one of the three strings. Nothing else gets here.
end)
```

## Why

Every remote is an open door. Exploiters can fire anything, with any arguments, as fast as they want. The usual fix is a pile of `typeof` checks and a cooldown table copy pasted into every handler, which is easy to get slightly wrong:

- `typeof(x) == "number"` lets `NaN` and `inf` through, and those break math and positions in fun ways
- Vector3s can have NaN parts too
- Strings with no length cap are free server work for an exploiter
- Tables can have holes, extra keys, or thousands of entries
- An error inside `OnServerInvoke` sends your stack trace back to the client
- `InvokeClient` waits forever if the client just never answers

RemoteGuard handles all of that in one place, and every failure gets logged with a reason instead of silently dropped.

## Install

**Wally** (server dependency):

```toml
[server-dependencies]
RemoteGuard = "blixsmh/remoteguard@0.1.0"
```

**Manually:** copy the `src` folder into `ServerStorage` and rename it to `RemoteGuard`.

Keep it on the server (ServerStorage or ServerScriptService). Clients don't need it.

## Guards

```lua
local guard = RemoteGuard.new(remote, {
	args = { ... },     -- validators, one per argument. Extra arguments are rejected.
	rate = 5,           -- calls per second per player. Leave out for no rate limit.
	burst = 10,         -- how many calls can stack up. Defaults to rate.
	cost = 1,           -- tokens per call, if you want some calls to count more
	name = "Swing",     -- shows up in violations, defaults to the remote's name
	weights = {},       -- override strike weights for this remote
	ignoreTrust = false,
})
```

| Method | What it does |
| --- | --- |
| `guard:Connect(handler)` | For RemoteEvent / UnreliableRemoteEvent. `handler(player, ...)` only runs if every check passes. |
| `guard:OnInvoke(handler)` | For RemoteFunction. Returns `nil` to the client when a check fails or your handler errors. |
| `guard:Use(middleware)` | Adds a game specific check: `(player, ...) -> (ok, reason?)`. Runs after the schema. |
| `guard:Check(player, ...)` | Runs every check without a handler. Returns `ok, reason, detail`. Useful if you wire remotes yourself. |
| `guard:Destroy()` | Disconnects everything and clears state. |

Checks run in order: rate limit, argument count, schema, then middleware. Rate limiting goes first so a player spamming you never costs a validation pass.

## Schema

```lua
local S = RemoteGuard.Schema
```

| Validator | Notes |
| --- | --- |
| `S.number({ min, max, integer })` | Rejects NaN and infinity |
| `S.integer({ min, max })` | |
| `S.string({ min, max, pattern, allowInvalidUtf8 })` | Max defaults to 200 bytes. Invalid UTF-8 is rejected |
| `S.boolean()` | |
| `S.vector3({ maxMagnitude })` | Rejects NaN parts |
| `S.unitVector3(tolerance?)` | Good for aim and look directions |
| `S.vector2({ maxMagnitude })` | |
| `S.cframe({ maxPosition })` | |
| `S.instance(className?, { descendantOf, exact })` | Uses `IsA` unless `exact` is true |
| `S.enum(Enum.Something)` | |
| `S.buffer({ max })` | Max defaults to 1024 bytes |
| `S.literal(...)` | Value has to be one of these |
| `S.optional(validator)` | Allows nil |
| `S.union(...)` | Any one of these |
| `S.array(validator, { min, max })` | No holes, no extra keys. Max defaults to 64 |
| `S.map(keyValidator, valueValidator, { max })` | Max defaults to 64 |
| `S.struct({ field = validator }, { allowExtra })` | Unknown keys are rejected by default |
| `S.any()` | Accepts anything a client can send |
| `S.custom(fn, reason?)` | Your own check |

Validators are plain functions, `(value) -> (ok, reason?)`, so you can write your own and mix them in.

Failure reasons point at the problem:

```
arg 1: settings.volume: number above 1
arg 2: [3]: expected Vector3, got string
```

## Strikes and flagging

Every violation adds to a player's score, and the score slowly decays. Bad arguments count more than hitting a rate limit, because laggy players hit rate limits by accident but nobody sends a NaN Vector3 by accident.

```lua
RemoteGuard.configure({
	flagAt = 20,           -- fire Flagged when a score reaches this
	kickAt = nil,          -- set a number to kick automatically, off by default
	kickMessage = "...",
	decayPerSecond = 0.2,
	weights = { rate = 0.5, arity = 4, args = 4, middleware = 2 },
	debug = false,         -- warn() every violation, handy in Studio
})

RemoteGuard.Violated:Connect(function(violation)
	-- violation.player, .remote, .reason, .detail, .score
end)

RemoteGuard.Flagged:Connect(function(player, score)
	-- send it to your own logging or moderation tools
end)

RemoteGuard.score(player)
RemoteGuard.reset(player)
```

Rate limit violations only fire `Violated` once per second per player per remote, so a spammer doesn't flood your logs. The strike still counts every time.

Auto kick is off on purpose. Watch your `Flagged` logs for a while before deciding on a number, so you don't kick people for bad wifi.

## Device trust

Rate limits scale with `Player.DeviceTrustLevel`. By default, players whose device fails Roblox's check (`None`) get half the normal rate. Everyone else, including `Pending` and `Unknown`, gets the normal rate. You can change it:

```lua
RemoteGuard.configure({
	trustScale = { None = 0.25, Full = 1.5 },
})
```

`Unknown` doesn't mean untrusted, it just means Roblox can't check that platform yet, so it's left alone by default. In Studio every player is `Pending`. Pass `ignoreTrust = true` on a guard to skip this.

## Invoking clients safely

```lua
local ok, choice = RemoteGuard.invokeClient(remotes.PickSide, player, {
	timeout = 5,
	returns = { S.literal("left", "right") },
}, "pick a side")

if not ok then
	-- timed out, the player left, or they sent back something wrong. choice is the reason.
end
```

## Server Authority

Roblox's Server Authority takes care of physics and movement, but your game still has remotes for everything else: abilities, shops, UI actions, settings. RemoteGuard is for those.

## Testing

`test.project.json` builds a place with the library in ServerStorage and the tests in ServerScriptService:

```
rojo build test.project.json -o tests.rbxl
```

Open `tests.rbxl` and press Run. The output says how many tests passed.

## FAQ

### Does this replace checking game logic on the server?

No. RemoteGuard makes sure the data has the right shape and isn't being spammed. Whether the player is actually allowed to do the thing (in a match, owns the item, close enough to the ball) still belongs in your middleware or handler.

### Why doesn't device trust change anything in Studio?

Every player is Pending in Studio, and Pending uses the normal rate, so trust scaling only does something on live servers.

### Can I run it on the client?

No, it's server only. Client side checks can be bypassed, so there's nothing to gain from running it there.

## License

MIT

Made by @Blixsmh
